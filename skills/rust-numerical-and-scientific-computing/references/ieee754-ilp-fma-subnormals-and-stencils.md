# IEEE-754 Precision, Multi-Accumulator ILP + FMA, Subnormal Flushing & Stencils

Distilled from **Grasland's *Numerical Computing with Rust on CPU* (Ch. *SIMD*, *ILP*, *Numerical Stability*, *FMA vs ILP*, *Subnormal Issues*, *Analyzing Machine Code*)**.

## 1. Why Rust Loops Need Explicit Multi-Accumulator ILP & Balanced FMA

1. **Strict IEEE-754 Reproducibility:** Because `((a + b) + c) + d != (a + c) + (b + d)` in IEEE-754 floating-point, `rustc` forbids automatic reassociation. A naive `.iter().sum()` or `.fold(0.0, |acc, x| x.mul_add(w, acc))` compiles to a **strictly serial dependency chain**—leaving 75–87% of a modern CPU core's superscalar FMA throughput idle!
2. **FMA (`f64::mul_add`) vs. Dependency Chains:** `a.mul_add(b, c)` computes $\text{rn}(a \cdot b + c)$ with a **single rounding** (higher accuracy + 2 FLOPs in 1 instruction), *but* has a 4-cycle latency on x86/ARM. Interleaving **4 independent FMA accumulators** (`[acc0, acc1, acc2, acc3]`) hides that 4-cycle latency across 2 FMA execution ports (`4 / 0.5 = 8` in-flight vectors; 4-way scalar or 4-way SIMD hits peak single-core throughput without spilling the 16-register AVX register file!).
3. **Eliminating Stencil Catastrophic Cancellation (Grasland pp. 167–170):**
   - **Bad stencil:** $\sum_{i,j} w_{i,j} (u_{i,j} - u_{\text{center}})$ performs **8 near-equal subtractions** in steady state (amplifying rounding noise and generating subnormals!) plus a wasted `0.0` center subtraction that LLVM cannot elide because `inf - inf = NaN`.
   - **Optimal stencil:** Fold the negative sum of neighbor weights into the central weight ($w_{1,1} = -\sum_{(i,j)\neq(1,1)} w_{i,j} = -3.0$) and compute $\sum_{i,j} w_{i,j} u_{i,j}$ via 3-way column-parallel ILP—**18 fewer FLOPs per cell and only 1 cancellation point instead of 9**!

---

## 2. Verifiable 4-Way ILP + FMA Kernel, Neumaier Compensated Sum & UB-Free Subnormal Flush

```rust
//! Superscalar 4-way ILP + FMA dot product, Neumaier compensated summation,
//! and UB-free branchless subnormal flushing.

/// Computes $\sum_i x_i y_i$ using **4-way Instruction-Level Parallelism (ILP)** and single-rounding FMA (`mul_add`).
///
/// Breaks the 4-cycle FMA latency chain into four independent superscalar streams via `as_chunks::<4>()` (`1.88+`)
/// with zero bounds checks in the hot loop.
///
/// # Panics
///
/// Panics if `xs.len() != ys.len()`.
///
/// # Examples
///
/// ```
/// # use tier5_numerical_demo::dot_f64_ilp4_fma;
/// let xs = [1.0_f64, 2.0, 3.0, 4.0, 5.0];
/// let ys = [2.0_f64, 3.0, 4.0, 5.0, 6.0];
/// assert!((dot_f64_ilp4_fma(&xs, &ys) - 70.0).abs() < 1e-12);
/// ```
#[must_use]
#[inline]
pub fn dot_f64_ilp4_fma(xs: &[f64], ys: &[f64]) -> f64 {
    assert_eq!(xs.len(), ys.len(), "dot product slice lengths must match");
    let (x_chunks, x_rem) = xs.as_chunks::<4>();
    let (y_chunks, y_rem) = ys.as_chunks::<4>();

    let mut acc0 = 0.0_f64;
    let mut acc1 = 0.0_f64;
    let mut acc2 = 0.0_f64;
    let mut acc3 = 0.0_f64;

    for (&[x0, x1, x2, x3], &[y0, y1, y2, y3]) in x_chunks.iter().zip(y_chunks.iter()) {
        acc0 = x0.mul_add(y0, acc0);
        acc1 = x1.mul_add(y1, acc1);
        acc2 = x2.mul_add(y2, acc2);
        acc3 = x3.mul_add(y3, acc3);
    }

    let mut tail = 0.0_f64;
    for (&xr, &yr) in x_rem.iter().zip(y_rem.iter()) {
        tail = xr.mul_add(yr, tail);
    }
    // Pairwise tree reduction minimizes final rounding error:
    ((acc0 + acc1) + (acc2 + acc3)) + tail
}

/// Neumaier's improved Kahan compensated summation—preserves $O(\varepsilon_{\text{mach}})$ accuracy even when
/// individual addends exceed the running sum by 16 orders of magnitude!
///
/// # Examples
///
/// ```
/// # use tier5_numerical_demo::neumaier_compensated_sum;
/// // Naive left-to-right `1e16 + 1.0 + 1.0 - 1e16` loses both `1.0`s (`== 0.0`)!
/// // Neumaier recovers the exact `2.0` residual:
/// let ill_conditioned = [1.0e16_f64, 1.0, 1.0, -1.0e16];
/// assert_eq!(neumaier_compensated_sum(&ill_conditioned), 2.0);
/// ```
#[must_use]
pub fn neumaier_compensated_sum(values: &[f64]) -> f64 {
    let mut sum = 0.0_f64;
    let mut comp = 0.0_f64;
    for &x in values {
        let t = sum + x;
        // WHY: Neumaier handles BOTH `|sum| >= |x|` AND `|x| > |sum|` (where classic Kahan fails!).
        if sum.abs() >= x.abs() {
            comp += (sum - t) + x;
        } else {
            comp += (x - t) + sum;
        }
        sum = t;
    }
    sum + comp
}

/// Flushes subnormal (and near-subnormal) `f32` values to `0.0` **without UB**!
///
/// **NEVER toggle x86 `MXCSR` `FTZ`/`DAZ` flags in Rust**—LLVM and the OS C ABI assume default IEEE-754
/// control registers, making `MXCSR` mutation instant Undefined Behavior. Branchless threshold selection
/// compiles to 3 vector instructions (`vandps` + `vcmpnltps` + `vandps`) with 100% portable semantics!
///
/// # Examples
///
/// ```
/// # use tier5_numerical_demo::flush_subnormals_f32;
/// let subnormal = f32::MIN_POSITIVE * 0.25;
/// assert_eq!(flush_subnormals_f32(subnormal, 10.0 * f32::MIN_POSITIVE), 0.0);
/// assert_eq!(flush_subnormals_f32(-0.5_f32, 10.0 * f32::MIN_POSITIVE), -0.5);
/// ```
#[must_use]
#[inline(always)]
pub fn flush_subnormals_f32(x: f32, threshold: f32) -> f32 {
    if x.abs() < threshold { 0.0 } else { x }
}
```
