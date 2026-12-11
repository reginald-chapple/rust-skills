# 53-Bit RQMC Sobol, `rand_xoshiro` CRN, Jansen/Saltelli Sensitivity & EVPI/EVSI/ENGS

Distilled from the **Universal Mathematical Planning System Rust 2024 Specification (§§4.4, 6.5, Slice 10)**.

## 1. RQMC Sobol Precision & Jumpable CRN Substreams

- **Why `sobol_burley` (`0.5.0`) needs care:** `sobol_burley` provides fast 4-wide SIMD Owen-scrambled Sobol draws up to 256 dimensions, but outputs `f32` in $[0, 1)$. Extreme quantile inversions ($\Phi^{-1}(u)$ at $1 - 10^{-7}$ or tail $\text{CVaR}_{0.99}$) suffer `f32` quantization coarsening! For full 53-bit `f64` tail precision, store 64-bit Sobol direction numbers in `PermArena` with bitwise Owen scrambling (or use `scirs2-integrate` `f64` QMC during epoch setup).
- **Common Random Numbers (CRN):** Use `rand_xoshiro::Xoshiro256PlusPlus::seed_from_u64(seed)` and call `.jump()` (advancing $2^{128}$ steps) to assign independent, deterministic substreams per replication—then reuse the **exact same scenario matrix** across all $K$ candidate alternatives so pairwise differences $\Delta_{ab} = U(a, \xi) - U(b, \xi)$ have dramatically lower variance.

---

## 2. Preposterior Value of Information (`EVPI` Gate, `EVSI`, `ENGS`) & Jansen Total Sobol Index

- **EVPI Fast Upper Bound:** For $S$ posterior parameter draws $\theta_1, \dots, \theta_S$ and $K$ feasible alternatives $a_1, \dots, a_K$ with utility matrix $U_{k, s} = U(a_k, \theta_s)$:
  $$\widehat{\text{EVPI}} = \frac{1}{S} \sum_{s=1}^S \max_{k} U_{k, s} \;-\; \max_{k} \left( \frac{1}{S} \sum_{s=1}^S U_{k, s} \right) \ge 0$$
  Reject any sensor/experiment costing $C_{\text{info}} \ge \widehat{\text{EVPI}}$ immediately. Only when $C_{\text{info}} < \widehat{\text{EVPI}}$, run preposterior Bayesian updating for $\text{EVSI}$ and approve iff $\text{ENGS} = \text{EVSI} - C_{\text{info}} > 0$.
- **Jansen (1999) / Saltelli (2010) Total-Effect Sobol Index ($S_{T_i}$):** Given $N$-row evaluations $f(A)$ and $f(A_B^{(i)})$ (where column $i$ of $A$ is replaced by column $i$ of independent matrix $B$) and total output variance $\widehat{V}_Y$:
  $$\widehat{S}_{T_i} = \frac{\frac{1}{2N} \sum_{n=1}^N \left( f(A)_n - f(A_B^{(i)})_n \right)^2}{\widehat{V}_Y} \ge 0$$

```rust
//! EVPI fast upper-bound sensor gate and non-negative Jansen/Saltelli total-effect Sobol index.
#![forbid(unsafe_code)]

use crate::plan_core::{PlanError, PlanErrorCode, PlanResult, Real};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum InfoInvestmentGate {
    RejectExceedsEvpi,
    ProceedToEvsi,
}

/// Computes empirical EVPI from `K` alternatives across `S` synchronized posterior draws
/// (`utilities_by_alt[k][s]`), and gates whether a proposed sensor/experiment warrants EVSI.
///
/// # Errors
/// Returns `PlanErrorCode::DimensionMismatch` if `K == 0`, `S == 0`, or ragged rows,
/// or `PlanErrorCode::NonFiniteInput` on any non-finite utility or cost.
pub fn evaluate_evpi_gate(
    utilities_by_alt: &[&[Real]],
    proposed_info_cost: Real,
) -> PlanResult<(Real, InfoInvestmentGate)> {
    let k = utilities_by_alt.len();
    if k == 0 || utilities_by_alt[0].is_empty() {
        return Err(PlanError::new(
            PlanErrorCode::DimensionMismatch,
            "EVPI requires at least 1 alternative and 1 scenario",
            k as Real,
        ));
    }
    let s = utilities_by_alt[0].len();
    if !proposed_info_cost.is_finite() || proposed_info_cost < 0.0 {
        return Err(PlanError::new(
            PlanErrorCode::NonFiniteInput,
            "Proposed information cost must be finite and non-negative",
            proposed_info_cost,
        ));
    }

    // 1. max_k E_theta[U(a_k, theta)]
    let mut best_expected = Real::NEG_INFINITY;
    for row in utilities_by_alt {
        if row.len() != s {
            return Err(PlanError::new(
                PlanErrorCode::DimensionMismatch,
                "All alternatives must share identical scenario count S",
                row.len() as Real,
            ));
        }
        let mut sum = 0.0;
        for &u in *row {
            if !u.is_finite() {
                return Err(PlanError::new(PlanErrorCode::NonFiniteInput, "Non-finite utility", u));
            }
            sum += u;
        }
        best_expected = best_expected.max(sum / (s as Real));
    }

    // 2. E_theta[max_k U(a_k, theta)]
    let mut sum_clairvoyant = 0.0;
    for j in 0..s {
        let mut best_s = Real::NEG_INFINITY;
        for row in utilities_by_alt {
            best_s = best_s.max(row[j]);
        }
        sum_clairvoyant += best_s;
    }

    let evpi = ((sum_clairvoyant / (s as Real)) - best_expected).max(0.0);
    let gate = if proposed_info_cost >= evpi {
        InfoInvestmentGate::RejectExceedsEvpi
    } else {
        InfoInvestmentGate::ProceedToEvsi
    };
    Ok((evpi, gate))
}

/// Computes the guaranteed non-negative Jansen (1999) / Saltelli (2010) total-effect Sobol index.
///
/// # Errors
/// Returns `PlanErrorCode::DimensionMismatch` if slices differ or `total_variance <= 0`.
pub fn jansen_total_sobol_index(
    f_a: &[Real],
    f_ab_i: &[Real],
    total_variance: Real,
) -> PlanResult<Real> {
    let n = f_a.len();
    if n == 0 || f_ab_i.len() != n {
        return Err(PlanError::new(
            PlanErrorCode::DimensionMismatch,
            "Jansen Sobol slices must be non-empty and equal length",
            n as Real,
        ));
    }
    if !total_variance.is_finite() || total_variance <= 0.0 {
        return Err(PlanError::new(
            PlanErrorCode::NonFiniteInput,
            "Total output variance must be finite and strictly positive",
            total_variance,
        ));
    }
    let mut sq_diff = 0.0;
    for i in 0..n {
        let d = f_a[i] - f_ab_i[i];
        if !d.is_finite() {
            return Err(PlanError::new(PlanErrorCode::NonFiniteInput, "Non-finite Sobol eval", d));
        }
        sq_diff = d.mul_add(d, sq_diff);
    }
    Ok(sq_diff / (2.0 * (n as Real) * total_variance))
}
```
