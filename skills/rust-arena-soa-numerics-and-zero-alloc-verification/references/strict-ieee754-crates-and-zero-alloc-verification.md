# Strict IEEE 754 `f64`, Crate Setup Boundaries & Zero-Alloc CI Verification

Distilled from the **Universal Mathematical Planning System Rust 2024 Specification (§§10, 10.5, 13–14)**.

## 1. Setup-Time vs. Zero-Allocation Hot-Path Crate Boundary

Allocating crates execute **strictly during `Plan` initialization or `EpochArena` setup**; numerical hot loops operate exclusively on pre-allocated `ScratchArena` and `faer::dyn_stack::MemStack` buffers.

| Capability | Crate(s) | Execution Phase | Zero-Alloc / Determinism Rule |
| :--- | :--- | :--- | :--- |
| Dense/sparse linear algebra & workspaces | `faer` (`0.24.4`), `nalgebra` (`0.35.0`) | Setup + Hot path | Pre-allocate `MemBuffer::new(StackReq)` once; pass `MemStack::new(&mut buf)` into `qr_in_place`, `cholesky_in_place`, `lblt` |
| Portable runtime SIMD | `pulp` | Hot path | Dispatch `Arch::new().dispatch(...)` over 64-byte aligned `MatrixSoAView::feature_row(j)` slices |
| POD casting & arenas | `bytemuck`, `bumpalo` (`3.20.3`) | Setup + Hot path | `bumpalo` for `PermArena`/`EpochArena` setup; `AlignedChunk` + `ScratchArena` for hot loops |
| Special functions & distributions | `errorfunctions` (`0.2.0`), `xsf`, `puruspe`, `libm` (`0.2.16`), `statrs` (`0.19.1`) | Hot path | Pure-Rust `erfcx`/`erfc`/`fma`/`log1p`; zero heap allocation per scalar call |
| Streaming moments | `average` (`0.16`) | Hot path | $O(1)$ stack Welford / Chan–Golub–LeVeque accumulators |
| Continuous / Conic / MILP / CP / Pareto | `basin` (`3.3.0`), `clarabel` (`0.11.1`), `oximo` (`0.7.0`), `good_lp`/`highs`/`microlp`, `pumpkin-solver`, `pare` | Setup + Solver | `oximo-clarabel` `persistent()` reuses symbolic KKT across MPC steps; `ScratchArena` L-BFGS-B/Brent for inner dual loops |
| Quadrature, DAGs, ODEs, DES | `gauss-quad` (`0.3.2`), `petgraph` (`0.8.3`), `kfilter`, `diffsol`, `nexosim` | Setup → Arena | Compute `gauss-quad` nodes and `petgraph::algo::toposort` once into `PermArena` CSR/slice tables |
| Verification & benchmarking | `nice-assert-no-alloc`, `dhat`, `proptest`, `approx`, `criterion` | Dev / CI | Custom `#[global_allocator]` traps assert **0 bytes allocated** on hot paths |

---

## 2. Strict IEEE 754 `f64` & `const fn` Float Rules (RFC 3514)

- **No fast-math flags:** Safe Rust preserves IEEE 754 binary64 rounding, signed zero, subnormals, and deterministic quiet `NaN`/`Inf` propagation. Invoke hardware FMA explicitly via `f64::mul_add` (or `libm::fma` in `no_std` software builds).
- **Stabilized `const fn` floats:** Arithmetic (`+`, `-`, `*`, `/`, `%`), bit/classification (`to_bits`, `is_finite`, `is_infinite`), and rounding/stepping (`floor`, `fract`, `next_up`, `next_down`) run deterministically in `const fn`; transcendentals (`sqrt`, `exp`, `ln`, `erfc`, `erfcx`) use runtime `std`/`libm`/`errorfunctions` or compile-time polynomial tables.
- **Input finiteness guard:** Every public numerical entry point validates `.iter().all(|x| x.is_finite())` and returns `Err(PlanError::new(PlanErrorCode::NonFiniteInput, ...))` rather than letting `NaN` silently poison a solver loop.

```toml
# Workspace Cargo.toml release profile for strict IEEE 754 determinism
[profile.release]
opt-level = 3
lto = "thin"
codegen-units = 1
panic = "abort"
```

---

## 3. Zero-Allocation Callback & CI Heap-Trap Pattern

```rust
//! Zero-allocation trait callback (`&mut dyn YieldGradEvaluator`, 16 bytes on 64-bit)
//! and deterministic finiteness guard.
#![forbid(unsafe_code)]

use crate::plan_core::{PlanError, PlanErrorCode, PlanResult, Real};

/// Zero-allocation callback trait (Rust equivalent of C++23 `std::function_ref`).
pub trait YieldGradEvaluator {
    fn eval_yield_and_grad(&mut self, x: &[Real], grad_out: &mut [Real]) -> PlanResult<Real>;
}

impl<F> YieldGradEvaluator for F
where
    F: FnMut(&[Real], &mut [Real]) -> PlanResult<Real>,
{
    #[inline]
    fn eval_yield_and_grad(&mut self, x: &[Real], grad_out: &mut [Real]) -> PlanResult<Real> {
        (self)(x, grad_out)
    }
}

/// 16-byte non-owning callback fat pointer—zero heap allocation, zero monomorphization bloat.
pub type YieldGradCallback<'a> = &'a mut dyn YieldGradEvaluator;

/// Rejects any `NaN` or `±Inf` input deterministically before entering a numerical kernel.
///
/// # Errors
/// Returns `PlanErrorCode::NonFiniteInput` with the offending value in `diagnostic_value`.
#[inline]
pub fn validate_finite_slice(slice: &[Real], context: &'static str) -> PlanResult<()> {
    for &v in slice {
        if !v.is_finite() {
            return Err(PlanError::new(PlanErrorCode::NonFiniteInput, context, v));
        }
    }
    Ok(())
}
```

### Mandatory 4-Dimension Acceptance Gate (CI)

1. **Mathematical Correctness:** Analytical/adjoint gradients match central finite differences (`approx` relative error `< 1e-6`); hard constraints verified independently of solver status codes.
2. **IEEE 754 Numerical Reliability:** Injected `f64::NAN` / `f64::INFINITY` return `Err(PlanErrorCode::NonFiniteInput)` with zero panics; rank-deficient `faer` QR and `LltError::NonPositivePivot` trapped cleanly.
3. **Zero-Allocation Hot Paths:** `nice_assert_no_alloc::assert_no_alloc(|| { ... })` and `dhat::assert_eq!(stats.total_blocks, 0)` pass across `plan::resource`, L-BFGS-B, dual Brent, `faer::MemStack` QR IRLS, and SoA kernels; `ScratchArena::reborrow` restores exact `remaining_bytes()`.
4. **Memory Safety & Throughput:** `cargo +nightly miri test` confirms zero UB; `criterion` benchmarks prediction and optimization stages separately.
