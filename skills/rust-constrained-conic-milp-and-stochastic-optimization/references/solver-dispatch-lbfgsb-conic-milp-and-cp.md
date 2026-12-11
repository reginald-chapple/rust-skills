# Multi-Paradigm Solver Dispatch, Compact L-BFGS-B, `clarabel`, MILP & `pumpkin-solver`

Distilled from the **Universal Mathematical Planning System Rust 2024 Specification (§§6.3, 7, Slice 8)**.

## 1. Structural Problem-to-Rust-Crate Dispatch Matrix

| Problem Structure | Variable Domains | Primary Solver Family | Recommended Rust Crates |
| :--- | :--- | :--- | :--- |
| Smooth unconstrained | Continuous $\mathbb{R}^n$ | L-BFGS, Newton-CG, Trust-Region | `basin` (`Lbfgs`, Newton TR), `argmin` |
| Smooth box-constrained | Continuous $[l, u]$ | Compact L-BFGS-B (GCP + SMW + Strong-Wolfe) | `ScratchArena` native L-BFGS-B, `basin::solver::Lbfgsb` |
| Smooth concave + box + 1 budget | Continuous $[l, u], c^T x \le B$ | Safeguarded Lagrangian dual Brent wrapping L-BFGS-B | `optimize_resource_dual` + `basin::solver::BrentRoot` |
| Linear objective & constraints | Continuous | Interior-Point Conic LP or Revised Simplex | `clarabel` (pure-Rust IPM), `microlp`, `highs` |
| Convex QP / SOCP | Continuous | Interior-Point QP / SOCP | `clarabel`, `oximo` (`clarabel-faer` KKT LDL) |
| Pure discrete / mixed linear | Integer / Binary / Mixed | Branch-and-Cut MILP | `good_lp` + `highs` (feature-gated FFI), `microlp` (pure Rust) |
| Precedence / disjunctive scheduling | Discrete / Interval | Constraint Programming (LCG + propagation) | `pumpkin-solver` (pure Rust CP) |
| Conflicting objectives | Continuous or Discrete | $\varepsilon$-constraint, exact skyline filtration | `pare`, `pareto_front` |
| Tail risk ($\text{CVaR}_\alpha$) & chance | Continuous or Mixed | Rockafellar–Uryasev convex LP/QP/SOCP/MILP | `clarabel` (continuous), `good_lp`/`highs`/`microlp` (MILP) |
| Sequential state feedback | Continuous or Mixed | Receding-Horizon MPC | `oximo-clarabel` (`persistent()` warm KKT) |

---

## 2. L-BFGS-B Projected-Gradient & Curvature Safeguard Kernel

For minimization of $f(x)$ over $l \le x \le u$ (for maximization, minimize $-f(x)$ with gradient $-\nabla f(x)$):
- **Projected Gradient Norm:** $g_{\text{proj}, i}(x) = \operatorname{clip}(x_i - g_i, l_i, u_i) - x_i$. Converged (`OptimalConverged`) when $\|g_{\text{proj}}(x)\|_\infty \le \varepsilon_{\text{pg}}$.
- **Bounded Strong-Wolfe Step:** Compute maximum feasible box step $\alpha_{\max} = \min_{d_i \ne 0} \text{dist}(x_i, \text{bound}_i) / |d_i|$ and search $\alpha \in (0, \alpha_{\max}]$ satisfying both Armijo decrease ($c_1 = 10^{-4}$) and curvature ($c_2 = 0.9$).
- **BFGS Curvature Safeguard:** Update compact $(S_k, Y_k)$ only if $s_k^T y_k > \varepsilon_{\text{curv}} \|s_k\|_2 \|y_k\|_2$; if boundary truncation breaks curvature, **skip the update without evicting** the oldest correction pair so the compact Hessian approximation remains strictly positive definite.

```rust
//! Projected-gradient convergence norm, box step-length ceiling, and BFGS curvature safeguard.
#![forbid(unsafe_code)]

use crate::plan_core::{PlanError, PlanErrorCode, PlanResult, Real};

/// Computes `||clip(x - grad, lower, upper) - x||_inf` for L-BFGS-B KKT stationarity.
///
/// # Errors
/// Returns `PlanErrorCode::DimensionMismatch` or `PlanErrorCode::NonFiniteInput`.
pub fn projected_gradient_inf_norm(
    x: &[Real],
    grad: &[Real],
    lower: &[Real],
    upper: &[Real],
) -> PlanResult<Real> {
    let n = x.len();
    if grad.len() != n || lower.len() != n || upper.len() != n {
        return Err(PlanError::new(
            PlanErrorCode::DimensionMismatch,
            "L-BFGS-B slice lengths must match",
            n as Real,
        ));
    }
    let mut max_pg = 0.0_f64;
    for i in 0..n {
        let (xi, gi, li, ui) = (x[i], grad[i], lower[i], upper[i]);
        if !xi.is_finite() || !gi.is_finite() {
            return Err(PlanError::new(
                PlanErrorCode::NonFiniteInput,
                "Non-finite iterate or gradient in L-BFGS-B",
                gi,
            ));
        }
        let pg = (xi - gi).clamp(li, ui) - xi;
        max_pg = max_pg.max(pg.abs());
    }
    Ok(max_pg)
}

/// Computes maximum feasible step `alpha_max >= 0` such that `l <= x + alpha * d <= u`.
#[must_use]
pub fn max_box_step(x: &[Real], dir: &[Real], lower: &[Real], upper: &[Real]) -> Real {
    let mut alpha_max = Real::INFINITY;
    for i in 0..x.len() {
        let di = dir[i];
        if di > 0.0 && upper[i].is_finite() {
            alpha_max = alpha_max.min(((upper[i] - x[i]) / di).max(0.0));
        } else if di < 0.0 && lower[i].is_finite() {
            alpha_max = alpha_max.min(((lower[i] - x[i]) / di).max(0.0));
        }
    }
    alpha_max
}

/// Returns `true` iff `(s, y)` satisfies the BFGS positive-curvature safeguard `s^T y > tol * ||s|| * ||y||`.
#[must_use]
pub fn passes_bfgs_curvature_safeguard(s: &[Real], y: &[Real], rel_tol: Real) -> bool {
    let (mut sy, mut ss, mut yy) = (0.0, 0.0, 0.0);
    for (&si, &yi) in s.iter().zip(y.iter()) {
        sy = si.mul_add(yi, sy);
        ss = si.mul_add(si, ss);
        yy = yi.mul_add(yi, yy);
    }
    sy.is_finite() && sy > rel_tol * (ss * yy).sqrt() && sy > 1e-16
}
```

---

## 3. Cargo Feature Hygiene for Pure-Rust vs. C++ FFI Solvers

Keep pure-Rust crates (`clarabel`, `oximo`, `microlp`, `pumpkin-solver`) in default dependencies so builds stay WASM- and Miri-friendly, and gate native C++ FFI MILP (`highs`) behind an additive Cargo feature:

```toml
[dependencies]
clarabel = "0.11.1"
oximo = { version = "0.7.0", features = ["clarabel-faer"] }
microlp = "0.8.0"
good_lp = { version = "1.15.3", default-features = false, features = ["clarabel"] }
highs = { version = "2.4.0", optional = true }
pumpkin-solver = "0.5.0"

[features]
default = []
highs-milp = ["dep:highs", "good_lp/highs"]
```
