# `ndarray` / `faer` / `nalgebra`, Double-Buffered Grids, `rayon` Granularity & `PyO3` FAIR Design

Distilled from **Grasland's *Numerical Computing with Rust on CPU* (pp. 91–156, 209–231)**, **Kadie's *Nine Rules for Scientific Libraries in Rust***, **Veytsman et al. *CBET Physics Case Study***, and **Droop's *FAIR Reproducible Research***.

## 1. Scientific Crate Selection & FAIR + `PyO3` Library Architecture

| Domain Need | Recommended Rust Crate(s) | Key Idiom / Integration Rule |
| :--- | :--- | :--- |
| **2D/3D/4D Geometry & Robotics** | **`nalgebra`** (or **`glam`** for `f32` graphics) | Static `Const<N>` dimensions: zero heap allocations, stack-inlined transforms |
| **$N$-D Arrays, Stencils & Views** | **`ndarray`** (`ArrayD`, `Array2`, `ArrayViewMut2`) | Slice via `s![..]`; split disjoint mutable views via `multi_slice_mut`; fuse loops via `azip!` |
| **Dense & Sparse Linear Algebra** | **`faer`** (pure Rust SIMD BLAS/LAPACK speed) | Prefer `faer` over C/Fortran `openblas-src` build fragility whenever pure Rust suffices |
| **Data-Parallel Work-Stealing** | **`rayon`** (`par_chunks`, `par_bridge`) | Sequential I/O → parallel compute (`try_for_each` propagating `Result`); tune min chunk size! |
| **Microbenchmarking** | **`criterion`** or **`divan`** | Wrap inputs/outputs in `core::hint::black_box`; report `Throughput::Elements` across cache tiers |
| **Python / NumPy Bridge (`Rule 1`)** | **`pyo3` + `numpy` (`rust-numpy`) + `maturin`** | Gate under `extension-module = ["dep:pyo3"]`; release GIL (`py.allow_threads`) around Rayon/SIMD! |
| **Cloud Byte-Range Datasets (`Rule 3`)** | **`object_store`** (S3 / GCS / Azure / HTTP / local) | Expose `async` API to Rust callers, plus a thin blocking wrapper for Jupyter/Python scripts (`Rule 4`) |

---

## 2. Zero-Allocation Ping-Pong Double Buffering, Spatial Tiling & Float Tolerances

### Three Rules That Prevent Memory-Bandwidth Collapse on Large Grids

1. **Double-Buffer Ping-Pong (`[Grid; 2]`):** Never allocate a fresh `Vec<f64>` or `Array2<f64>` inside `for step in 0..num_steps`! Swap `&buffers[0]` and `&mut buffers[1]` via `split_at_mut(1)` (Veytsman et al. found eliminating intermediate ray/grid allocations drove up to 5.6× speedups over baseline).
2. **Spatial Cache Blocking (L1d / L2 Tiling):** A $4096 \times 2048$ `f32` grid occupies $32\text{ MiB}$, thrashing L2/L3 caches on every sweep! Partition columns/rows into cache-resident strips (e.g., `TILE_COLS = 256` fitting comfortably inside a 32 KiB L1d / 512 KiB L2 cache; query runtime cache sizes via `hwlocality` when auto-tuning).
3. **Combined Absolute + Relative Tolerance (`approx` Standard):** Exact `a == b` fails under different SIMD widths or FMA rounding, while pure relative error `|a - b| / max(|a|, |b|)` explodes near `0.0`! Always gate scientific tests with $|a - b| \le \text{atol} + \text{rtol} \cdot \max(|a|, |b|)$:

```rust
//! Allocation-free ping-pong double-buffered 2D stencil stepper, granularity-gated chunk reducer,
//! and combined absolute/relative IEEE-754 verification predicate.

/// Combined absolute + relative floating-point closeness check (rejects `NaN` and handles `0.0` neighborhoods!).
///
/// # Examples
///
/// ```
/// # use tier5_numerical_demo::approx_eq_f64;
/// assert!(approx_eq_f64(1.0 + 1e-13, 1.0, 1e-12, 1e-12));
/// assert!(approx_eq_f64(1e-15, 0.0, 1e-12, 1e-9)); // Near-zero handled cleanly by `atol`!
/// assert!(!approx_eq_f64(f64::NAN, f64::NAN, 1e-6, 1e-6));
/// ```
#[must_use]
pub fn approx_eq_f64(lhs: f64, rhs: f64, atol: f64, rtol: f64) -> bool {
    if lhs.is_nan() || rhs.is_nan() {
        return false;
    }
    #[expect(
        clippy::float_cmp,
        reason = "exact equality handles +inf == +inf before finite tolerance check"
    )]
    if lhs == rhs {
        return true; // Handles `+inf == +inf` cleanly
    }
    let diff = (lhs - rhs).abs();
    diff <= atol + rtol * lhs.abs().max(rhs.abs())
}

/// Zero-allocation ping-pong double buffer for iterative PDE / cellular-automata time stepping.
#[derive(Debug, Clone)]
pub struct DoubleBufferedGrid2D {
    rows: usize,
    cols: usize,
    buffers: [Vec<f64>; 2],
    active_idx: usize,
}

impl DoubleBufferedGrid2D {
    /// Allocates both ping-pong grids upfront (`rows >= 3`, `cols >= 3`), eliminating all per-step heap traffic.
    ///
    /// # Errors
    ///
    /// Returns `Err` if `rows < 3`, `cols < 3`, or `rows * cols` overflows.
    ///
    /// # Examples
    ///
    /// ```
    /// # use tier5_numerical_demo::{DoubleBufferedGrid2D, approx_eq_f64};
    /// let mut grid = DoubleBufferedGrid2D::new(5, 5, 0.0)?;
    /// grid.set(2, 2, 100.0);
    /// // Run one discrete 5-point heat-diffusion step (`alpha = 0.1`):
    /// grid.step_5pt_diffusion(0.1);
    /// assert!(approx_eq_f64(grid.get(2, 2).unwrap_or(0.0), 60.0, 1e-12, 1e-12));
    /// assert!(approx_eq_f64(grid.get(2, 3).unwrap_or(0.0), 10.0, 1e-12, 1e-12));
    /// # Ok::<(), &'static str>(())
    /// ```
    pub fn new(rows: usize, cols: usize, init_val: f64) -> Result<Self, &'static str> {
        if rows < 3 || cols < 3 {
            return Err("2D stencil grid requires at least 3x3 dimensions");
        }
        let len = rows.checked_mul(cols).ok_or("grid dimensions overflowed usize")?;
        Ok(Self {
            rows,
            cols,
            buffers: [vec![init_val; len], vec![init_val; len]],
            active_idx: 0,
        })
    }

    /// Reads `(r, c)` from the active grid.
    #[must_use]
    pub fn get(&self, r: usize, c: usize) -> Option<f64> {
        if r >= self.rows || c >= self.cols {
            return None;
        }
        let buf = self.buffers.get(self.active_idx)?;
        buf.get(r * self.cols + c).copied()
    }

    /// Writes `val` at `(r, c)` in the active grid.
    pub fn set(&mut self, r: usize, c: usize, val: f64) {
        if r < self.rows
            && c < self.cols
            && let Some(buf) = self.buffers.get_mut(self.active_idx)
            && let Some(cell) = buf.get_mut(r * self.cols + c)
        {
            *cell = val;
        }
    }

    /// Advances one 5-point discrete Laplacian step ($u' = (1 - 4\alpha)u + \alpha(u_N + u_S + u_W + u_E)$)
    /// using cancellation-safe center weighting and disjoint buffer slices (`split_at_mut`).
    pub fn step_5pt_diffusion(&mut self, alpha: f64) {
        let [buf_a, buf_b] = &mut self.buffers;
        let (src, dst) = if self.active_idx == 0 {
            (buf_a.as_slice(), buf_b.as_mut_slice())
        } else {
            (buf_b.as_slice(), buf_a.as_mut_slice())
        };

        let cols = self.cols;
        let center_weight = 4.0_f64.mul_add(-alpha, 1.0);

        for r in 1..(self.rows - 1) {
            let (Some(row_up), Some(row_mid), Some(row_dn), Some(out_row)) = (
                src.get((r - 1) * cols..r * cols),
                src.get(r * cols..(r + 1) * cols),
                src.get((r + 1) * cols..(r + 2) * cols),
                dst.get_mut(r * cols..(r + 1) * cols),
            ) else {
                continue;
            };

            for c in 1..(cols - 1) {
                if let (Some(&n), Some(&s), Some(&w), Some(&e), Some(&mid), Some(out)) = (
                    row_up.get(c),
                    row_dn.get(c),
                    row_mid.get(c - 1),
                    row_mid.get(c + 1),
                    row_mid.get(c),
                    out_row.get_mut(c),
                ) {
                    let neighbors = (n + s) + (w + e);
                    *out = alpha.mul_add(neighbors, center_weight * mid);
                }
            }
        }
        self.active_idx ^= 1;
    }
}
```

---

## 3. Granularity-Gated `rayon` Pattern (`par_chunks` + Sequential Cutoff)

Never call `.par_iter()` unconditionally on inputs that might only have 200 elements! Always combine a sequential fast-path cutoff with cache-line-aligned `par_chunks`:

```rust,ignore
use rayon::prelude::*;

const SEQ_CUTOFF: usize = 8_192;
const PAR_CHUNK_LEN: usize = 2_048;

pub fn adaptive_l2_norm_sq(xs: &[f64]) -> f64 {
    if xs.len() < SEQ_CUTOFF {
        return tier5_numerical_demo::dot_f64_ilp4_fma(xs, xs);
    }
    xs.par_chunks(PAR_CHUNK_LEN)
        .map(|chunk| tier5_numerical_demo::dot_f64_ilp4_fma(chunk, chunk))
        .sum()
}
```
