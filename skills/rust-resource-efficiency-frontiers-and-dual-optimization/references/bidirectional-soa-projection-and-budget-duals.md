# Bidirectional SoA Coupling, Bound-Safe Box-Budget Projection & 4-Stage Dual Solver

Distilled from the **Universal Mathematical Planning System Rust 2024 Specification (§§6.1, 6.4, 10.4, Slices 6 & 9)**.

## 1. Bidirectional Prediction–Resource Coupling Under `Plan` Authority

- **Direction A (Predictions → Resources):** Predictive models populate read-only `&[Real]` / `MatrixSoAView` yields, quantiles, scenarios, and sensitivities. `eval_resource_efficiency_soa`, `eval_translog_soa`, `eval_sfa_efficiency_soa`, and `optimize_resource_dual` consume these borrows without mutating predictive state.
- **Direction B (Resources → Predictions & Filtering):**
  1. **Control Variates (`control_variate_mc_estimate`):** Pair nonlinear stochastic draws $Y_{\text{sim}}$ with analytical Cobb–Douglas surrogate draws $Y_{\text{sur}}$ having exact expectation $\mu_{\text{sur}}$: $\hat{Y}_{\text{CV}} = \bar{Y}_{\text{sim}} - \hat{\beta}^*(\bar{Y}_{\text{sur}} - \mu_{\text{sur}})$ with $\hat{\beta}^* = \widehat{\operatorname{Cov}}(Y_{\text{sim}}, Y_{\text{sur}}) / \widehat{\operatorname{Var}}(Y_{\text{sur}})$ computed via Welford accumulators.
  2. **Derived Economic Covariates (`enrich_features_soa`):** Write total expenditure $c^T x$, budget utilization $(c^T x)/B$, SFA technical efficiency, $\text{MVP}_i - c_i$ gaps, and shadow prices $\lambda^*$ into `MatrixSoAViewMut` feature rows so downstream forecasters condition on congestion.
  3. **Bound-Safe Box-Budget Projection (`project_box_budget_soa`):** Keep UKF sigma points (`kfilter`), particle-filter proposals, SDE steps, and Pearl `do(x)` interventions inside $\{x : l \le x \le u,\; c^T x \le B\}$.

---

## 2. Bound-Safe Box-Budget Projection (`ExcessAboveBaseline` vs. `ExactEuclideanL2`)

| Proposal $x_{\text{raw}} = [30, 40, 20]^T$ ($B=75$, $c=[2,1,4]$) | Ch 1 $[10, 50]$ | Ch 2 $[20, 100]$ | Ch 3 $[5, 40]$ | Cost | Feasible? |
| :--- | :--- | :--- | :--- | :--- | :--- |
| Naive scaling $x \cdot B / (c^T x)$ | 12.50 | **16.67** ($< 20$) | 8.33 | 75.00 | **Invalid** |
| **Baseline-Preserving Excess Scaling** ($O(n)$) | 12.50 | 22.50 | 6.875 | 75.00 | **Valid** |
| **Exact Euclidean ($L_2$) Projection** | 12.00 | 31.00 | 5.00 | 75.00 | **Valid** |

```rust
//! Zero-allocation bound-safe box-budget projection (ExcessAboveBaseline & ExactEuclideanL2)
//! and 4-stage Lagrangian dual gate specification.
#![forbid(unsafe_code)]

use crate::plan_core::{PlanError, PlanErrorCode, PlanResult, Real};

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ProjectionMode {
    ExcessAboveBaseline,
    ExactEuclideanL2,
}

/// Projects `x` in place onto `{ l <= x <= u, c^T x <= budget_cap }` without violating `l_i > 0`.
///
/// # Errors
/// Returns `PlanErrorCode::DimensionMismatch`, `PlanErrorCode::NonFiniteInput`, or
/// `PlanErrorCode::InfeasibleBudget` if `l_i > u_i`, `c_i < 0`, or `c^T l > budget_cap`.
pub fn project_box_budget_vec(
    x: &mut [Real],
    costs: &[Real],
    lower: &[Real],
    upper: &[Real],
    budget_cap: Real,
    mode: ProjectionMode,
) -> PlanResult<()> {
    let n = x.len();
    if costs.len() != n || lower.len() != n || upper.len() != n {
        return Err(PlanError::new(
            PlanErrorCode::DimensionMismatch,
            "Box-budget vector lengths must match",
            n as Real,
        ));
    }

    let mut min_cost = 0.0;
    let mut clipped_cost = 0.0;
    for i in 0..n {
        let (xi, ci, li, ui) = (x[i], costs[i], lower[i], upper[i]);
        if !xi.is_finite() || !ci.is_finite() || !li.is_finite() || !ui.is_finite() || ci < 0.0 {
            return Err(PlanError::new(
                PlanErrorCode::NonFiniteInput,
                "Invalid non-finite or negative cost in box-budget projection",
                ci,
            ));
        }
        if li > ui {
            return Err(PlanError::new(
                PlanErrorCode::InfeasibleBudget,
                "Lower bound exceeds upper bound",
                li - ui,
            ));
        }
        let x_clip = xi.clamp(li, ui);
        x[i] = x_clip;
        min_cost = ci.mul_add(li, min_cost);
        clipped_cost = ci.mul_add(x_clip, clipped_cost);
    }

    if min_cost > budget_cap + 1e-12 {
        return Err(PlanError::new(
            PlanErrorCode::InfeasibleBudget,
            "Minimum feasible baseline expenditure c^T l exceeds budget cap",
            min_cost - budget_cap,
        ));
    }
    if clipped_cost <= budget_cap {
        return Ok(());
    }

    match mode {
        ProjectionMode::ExcessAboveBaseline => {
            // WHY: Scaling strictly the excess (x_clip - l) guarantees x_i >= l_i for every i.
            let avail_excess = (budget_cap - min_cost).max(0.0);
            let used_excess = clipped_cost - min_cost;
            let alpha = if used_excess > 0.0 { (avail_excess / used_excess).clamp(0.0, 1.0) } else { 0.0 };
            for i in 0..n {
                x[i] = lower[i] + alpha * (x[i] - lower[i]);
            }
            Ok(())
        }
        ProjectionMode::ExactEuclideanL2 => {
            // Solve c^T clip(x_clip - lambda * c, l, u) == budget_cap via safeguarded bisection
            // on the monotone non-increasing piecewise-linear function phi(lambda).
            let mut lo = 0.0_f64;
            let mut hi = 0.0_f64;
            for i in 0..n {
                if costs[i] > 0.0 {
                    hi = hi.max((x[i] - lower[i]) / costs[i]);
                }
            }
            for _ in 0..80 {
                let mid = 0.5 * (lo + hi);
                let mut cost_mid = 0.0;
                for i in 0..n {
                    let v = (x[i] - mid * costs[i]).clamp(lower[i], upper[i]);
                    cost_mid = costs[i].mul_add(v, cost_mid);
                }
                if (cost_mid - budget_cap).abs() <= 1e-12 * (1.0 + budget_cap.abs()) {
                    lo = mid;
                    hi = mid;
                    break;
                }
                if cost_mid > budget_cap { lo = mid; } else { hi = mid; }
            }
            let lam = 0.5 * (lo + hi);
            for i in 0..n {
                x[i] = (x[i] - lam * costs[i]).clamp(lower[i], upper[i]);
            }
            Ok(())
        }
    }
}
```

---

## 3. Four-Stage `optimize_resource_dual` Verification Sequence

Given $\max_{l \le x \le u,\; c^T x \le B} f(x)$ dualized as $L(x, \lambda) = f(x) - \lambda (c^T x - B)$:

1. **Primal Feasibility Gate:** Compute $B_{\min} = \sum_{c_i > 0} c_i l_i$. If $B_{\min} > B$ or any $l_i > u_i$, return `Err(PlanErrorCode::InfeasibleBudget)` immediately.
2. **Inactive Budget Gate ($\lambda^* = 0$):** Solve the inner box-constrained L-BFGS-B at $\lambda = 0$ using `scratch.reborrow()`. If $c^T x^*(0) \le B$, return `DualOptimizationResult { shadow_price_lambda: 0.0, budget_binding: false, .. }`.
3. **Adaptive Bracketing & Concavity Gate:** Double $\lambda_{\text{hi}}$ from an initial positive guess until $g(\lambda_{\text{hi}}) = c^T x^*(\lambda_{\text{hi}}) - B \le 0$. If $f$ has linear segments, add a small proximal quadratic regularizer; if $f$ is non-concave (indefinite Translog) and the empirical primal-dual gap exceeds tolerance, return `Err(PlanErrorCode::NonConcaveDualityGap)`.
4. **Tolerance-Separated Brent & KKT Audit:** Solve $g(\lambda^*) = 0$ on $[\lambda_{\text{lo}}, \lambda_{\text{hi}}]$ via safeguarded Brent (`basin::solver::BrentRoot` or zero-alloc Brent) with inner L-BFGS-B gradient tolerance $\varepsilon_{\text{inner}} \le 10^{-2} \varepsilon_{\text{brent}}$. Audit $|c^T x^* - B| \le \varepsilon_{\text{brent}}$, $\lambda^* \ge 0$, and complementary slackness $|\lambda^*(c^T x^* - B)| \approx 0$.
