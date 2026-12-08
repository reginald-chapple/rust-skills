---
name: rust-numerical-and-scientific-computing
description: Guides numerical, scientific, and CPU HPC engineering in Rust 2024: IEEE-754 strictness (no `-ffast-math`), multi-accumulator Instruction-Level Parallelism (ILP) + FMA (`mul_add`), Neumaier compensated summation, cancellation-minimized PDE stencils, UB-free branchless subnormal flushing (never mutating x86 `MXCSR` `FTZ`/`DAZ`), double-buffered `ndarray` (`s![]`, `azip!`, `multi_slice_mut`) vs. `nalgebra`/`faer` selection, L1d/L2 cache blocking, granularity-tuned `rayon` (`par_chunks` + sequential cutoff), and FAIR reproducible scientific library design (`pyo3`/`maturin`, seeded PRNGs, ULP/relative tolerances). Use when writing numerical solvers, physics/PDE simulations, scientific Rust+Python libraries, or CPU-bound array kernels.
---

# Rust Numerical, Scientific & CPU High-Performance Computing

Distilled from **Hadrien Grasland's *Numerical Computing with Rust on CPU* (pp. 81–231)**, **Kadie's *Nine Rules for Scientific Libraries in Rust* (2025)**, **Veytsman et al. *Rewrite it in Rust: A Computational Physics Case Study* (`arXiv:2410.19146`)**, **Droop's *FAIR Reproducible Research in Rust***, and **Rust Internals Numeric Design Notes**.

> **Scope Distinction:** For general-purpose `std::alloc::Allocator` arenas, AoS-to-SoA memory layouts, and `#[target_feature]` intrinsics, use `rust-performance-allocators-and-simd`.

## Core Engineering Rules

1. **Respect Rust's Strict IEEE-754 `as-if` Rule: Expose ILP Explicitly & Balance FMA Latency:**
   - Unlike C/C++ `-ffast-math`, `rustc`/LLVM will **never** silently reassociate `(a + b) + c` or fuse `a * b + c` into FMA behind your back—keeping numerical outputs deterministic across compiler versions!
   - A single linear FMA chain (`acc = x.mul_add(w, acc)`) stalls superscalar CPUs on 3–4 cycle FMA latency. Break reductions and stencil dot products into **$K$-way independent accumulators (`[acc0, acc1, acc2, acc3]`)** to saturate dual/triple FMA ports while using **Neumaier compensated summation** when summing ill-conditioned magnitudes.
2. **Never Mutate x86 `MXCSR` (`FTZ` / `DAZ`) in Rust—Flush Subnormals via Branchless Masking:**
   - Diffusion/decay PDEs produce IEEE-754 subnormals (`< f32::MIN_POSITIVE`) that suffer ~100× microcode penalties on Intel ALUs. Modifying `MXCSR` violates LLVM and OS C-ABI invariants (**instant Undefined Behavior**!). Flush tiny values portably at state writeback via branchless select (`if x.abs() < threshold { 0.0 } else { x }` / SIMD `.abs().simd_lt(...).select(..., x)`).
3. **Choose the Right Matrix/Tensor Vocabulary & Double-Buffer Simulation Steps:**
   - Use **`nalgebra`** (`SVector`/`SMatrix`) for fixed low-dimensional geometry ($D \le 4$), **`ndarray`** (`Array2`, `ArrayView2`, `s![]`, `multi_slice_mut`, `azip!`) for $N$-D grids and stencil windows, and **`faer`** for dense/sparse BLAS-grade factorizations.
   - Accept slices/views (`&[f64]`, `ArrayView2<f64>`, never `&Vec<f64>`) and pre-allocate ping-pong double buffers (`[Grid; 2]`) outside time-stepping loops for zero per-step heap allocations.
4. **Tune `rayon` Chunk Granularity & Verify Inner-Loop Inlining (`perf` / PGO):**
   - Naive `v.par_iter().sum()` splits down to 1 scalar element, drowning small/medium arrays in work-stealing overhead. Always gate parallelism behind a **sequential cutoff (`len < SEQ_CUTOFF`)** and **`par_chunks(CHUNK_LEN)`** where each chunk runs the ILP+SIMD sequential kernel!
   - Inspect hot loops with `perf stat -d` / `perf record` (or `cargo-show-asm`) to confirm custom stencil iterators inline (`#[inline]` / `#[inline(always)]`).
5. **Engineer FAIR, Reproducible, Python-Accessible Scientific Libraries:**
   - Gate `rayon`, `serde`, cloud `object_store`/`tokio`, and `pyo3` (`extension-module` built via `maturin`) behind additive Cargo features; expose blocking ergonomic wrappers to Python/Jupyter callers; pin `Cargo.lock` + explicit 64-bit PRNG seeds; and test floating-point invariants with combined **absolute + relative / ULP tolerances** (never bare `==` on floats!).

## Verification & Benchmarking Commands

```sh
CARGO_BUILD_WARNINGS=deny cargo test --workspace --release --all-features
cargo bench --bench solver_bench
```

## Reference Guides

- **[IEEE-754 Precision, Multi-Accumulator ILP + FMA, Subnormal Flushing & Stencils](./references/ieee754-ilp-fma-subnormals-and-stencils.md)** — 4-way ILP + `mul_add` dot/reduction kernels, Neumaier compensated sum, cancellation-free Laplacian stencil reformulation, and UB-free subnormal flushing.
- **[`ndarray` / `faer` / `nalgebra`, Double-Buffered Grids, `rayon` Granularity & `PyO3` FAIR Design](./references/ndarray-cache-blocking-rayon-and-fair-pyo3.md)** — Ping-pong double-buffer 2D stencil architecture, L1d/L2 spatial tiling, `rayon::par_chunks` + sequential fallback, ULP/relative float assertions, and `pyo3` + `maturin` scientific packaging.
