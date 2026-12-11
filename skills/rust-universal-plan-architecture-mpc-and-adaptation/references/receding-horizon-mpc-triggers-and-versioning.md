# Receding-Horizon MPC, Execution Monitoring Triggers & Immutable Audit Lineage

Distilled from the **Universal Mathematical Planning System Rust 2024 Specification (§§3.3, 9, 12)**.

## 1. Closed-Loop Receding-Horizon MPC Formulation

At decision epoch $t$ from observed state $s_t$, optimize an $H$-step control sequence $u_{0:H-1} = (u_0, \dots, u_{H-1})$ with discount factor $\gamma \in (0, 1]$, stabilizing terminal value $V_f(s_H)$, and terminal invariant set $\mathcal{S}_f$:

$$\max_{u_{0:H-1}} \sum_{\tau=0}^{H-1} \gamma^\tau U(s_\tau, u_\tau) + \gamma^H V_f(s_H)$$

subject to $s_{\tau+1} = f(s_\tau, u_\tau, \epsilon_\tau)$, $(s_\tau, u_\tau) \in \mathcal{F}_\tau$, and $s_H \in \mathcal{S}_f$.

- **Immediate-Step Commitment Rule:** Commit **only $u_0^*$** (`ApprovedDecision` → `ExecutedAction`) unless multi-step lock-in is explicitly configured. At $t+1$, ingest realized `ObservedTelemetry`, update Bayesian/Kalman posteriors (`kfilter` / `bayes_estimate`) and resource balances, reset `EpochArena::reset(&mut self)`, and re-solve over the shifted horizon.
- **Warm Symbolic KKT Reuse:** When MPC subproblems are convex LP/QP/SOCP, use `oximo-clarabel`'s `Clarabel::persistent()` (wrapping `clarabel`'s `update_data` API) to overwrite $P, q, A, b$ in place while reusing the symbolic KKT LDL factorization across receding epochs.

---

## 2. Configurable Replanning Triggers & 4-Section Auditable Report

| Trigger Class | Mathematical Condition | Response |
| :--- | :--- | :--- |
| **Innovation Drift** | Prediction error $e_t = y_t^{\text{obs}} - \hat{y}_t$ exceeds calibrated threshold (tracked via `average` Welford mean/variance) | Update `PredictiveModel` posterior & re-optimize |
| **Resource / Cost Shift** | Inventory shock, unit cost $c_i$ change, or capacity reduction | Re-check feasibility firewall & re-solve dual/conic problem |
| **Schedule Slippage** | Activity delay impacts critical or near-critical path (high Criticality Index) | Re-run CPM/RQMC-PERT and RCPSP rescheduling |
| **Constraint Activation** | Previously slack hard constraint becomes active or violated | Immediate receding-horizon revision |
| **Information Arrival** | New sensor/experiment data flips the top-ranked alternative | Re-evaluate `AlternativeSet` under updated posterior |

Every completed evaluation emits an immutable 4-section audit view:
1. **Plan Summary:** Objectives, horizon, lifecycle state, recommended alternative, expected outcome.
2. **Alternative Comparison Matrix:** Candidate decisions, expected performance, epistemic + aleatory uncertainty, total cost, utilization, **both** efficiency ratios ($\eta_k$) and net value, tail risk ($\text{CVaR}_\alpha$), and schedule quantiles across all $K$ candidates.
3. **Optimization Certificate:** Selected $x^*$, objective vector, independent hard-feasibility status, active constraints, dual shadow prices $\lambda^*$, KKT stationarity/complementarity errors, Mak–Morton–Wood SAA gap bounds, and solver diagnostics.
4. **Continuous Improvement Diff:** Expected vs. observed outcomes, innovation $e_t$, efficiency/schedule variance, revised decisions, and trigger reason linked to `parent_version_id`.

---

## 3. Append-Only `PlanRevisionSnapshot<'plan>` & Trigger Evaluation

```rust
//! Append-only `PermArena` revision lineage and deterministic innovation-drift trigger.
#![forbid(unsafe_code)]

use crate::plan_core::{PlanError, PlanErrorCode, PlanResult, Real};

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReplanTrigger {
    None,
    InnovationDrift,
    ResourceOrCostShift,
    ScheduleSlippage,
    ConstraintActivated,
    CalibrationDegraded,
    TopAlternativeChanged,
}

/// Immutable audit record stored in `PermArena` (`'plan`). Historical snapshots are never mutated.
#[derive(Clone, Copy, Debug)]
pub struct PlanRevisionSnapshot<'plan> {
    pub version_id: u64,
    pub parent_version_id: Option<u64>,
    pub epoch: u64,
    pub trigger: ReplanTrigger,
    pub committed_action: &'plan [Real],
    pub predicted_outcome: &'plan [Real],
    pub observed_outcome: &'plan [Real],
    pub innovation_l2_norm: Real,
    pub dual_shadow_price: Real,
}

/// Computes `e_t = y_obs - y_hat` into `innovation_out` and evaluates a standardized drift gate.
///
/// # Errors
/// Returns `PlanErrorCode::DimensionMismatch` if slice lengths differ or
/// `PlanErrorCode::NonFiniteInput` if any observation/prediction/sigma is non-finite or `sigma <= 0`.
pub fn evaluate_innovation_trigger(
    predicted: &[Real],
    observed: &[Real],
    pred_std: &[Real],
    z_threshold: Real,
    innovation_out: &mut [Real],
) -> PlanResult<(ReplanTrigger, Real)> {
    let n = predicted.len();
    if observed.len() != n || pred_std.len() != n || innovation_out.len() != n {
        return Err(PlanError::new(
            PlanErrorCode::DimensionMismatch,
            "Innovation slice lengths must match",
            n as Real,
        ));
    }
    if !z_threshold.is_finite() || z_threshold <= 0.0 {
        return Err(PlanError::new(
            PlanErrorCode::NonFiniteInput,
            "z_threshold must be finite and positive",
            z_threshold,
        ));
    }

    let mut sq_sum = 0.0;
    let mut triggered = false;
    for i in 0..n {
        let (y_hat, y_obs, sig) = (predicted[i], observed[i], pred_std[i]);
        if !y_hat.is_finite() || !y_obs.is_finite() || !sig.is_finite() || sig <= 0.0 {
            return Err(PlanError::new(
                PlanErrorCode::NonFiniteInput,
                "Non-finite prediction/observation or non-positive std",
                sig,
            ));
        }
        let err = y_obs - y_hat;
        innovation_out[i] = err;
        sq_sum = err.mul_add(err, sq_sum);
        if (err.abs() / sig) >= z_threshold {
            triggered = true;
        }
    }

    let trigger = if triggered { ReplanTrigger::InnovationDrift } else { ReplanTrigger::None };
    Ok((trigger, sq_sum.sqrt()))
}
```
