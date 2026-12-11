# `PredictiveModel` Trait, 5-Tier Evaluation Hierarchy, Quadrature & Filtering

Distilled from the **Universal Mathematical Planning System Rust 2024 Specification (§§4.1–4.3, 10.5, Slice 3)**.

## 1. Five-Tier Computational Evaluation Hierarchy

| Tier | Evaluation Method | Representative Model Families | Rust Crate & Arena Pattern |
| :--- | :--- | :--- | :--- |
| **1. Closed-Form** | Exact moments, quantiles, analytical gradients | Linear-Gaussian, Log-Link Gamma GLM, Log-Normal, Bradley–Terry, Plackett–Luce, Multinomial/Nested Logit, Linear Kalman | `faer` QR/Cholesky + `statrs` PDF/CDF/PPF; zero simulation |
| **2. Deterministic Quadrature** | Gauss–Hermite (Golub–Welsch), $O(n)$ Bogaert Gauss–Legendre, Gauss–Laguerre/Jacobi | Low-dimensional smooth Bayesian marginalizations | `gauss-quad` computed **once** via `as_node_weight_pairs()` into `PermArena` |
| **3. RQMC** | Independent Owen-scrambled Sobol point sets | Medium-dimensional expectations, PERT DAGs, SAA | 64-bit Sobol direction tables in `PermArena` (53-bit `f64`), replication CIs |
| **4. Standard MC & Filtering** | Jump-ahead CRN PRNGs, UKF, particle filters | Nonlinear state-space dynamics, high-dim stochastic processes | `rand_xoshiro::Xoshiro256PlusPlus::jump()`, `kfilter::ukf`, `bayes_estimate` (projected via `project_box_budget_soa`) |
| **5. Path-Dependent Sim** | Adaptive ODE/DAE/SDE integrators, multi-threaded DES | Continuous physical dynamics, non-Markovian queueing/logistics | `diffsol` (`0.20.3`), `nexosim` (`1.0.0`) |

---

## 2. `PredictiveModel` Contract, Shifted Log-Sum-Exp & Diagnostic Gate

```rust
//! Subordinate `PredictiveModel` trait (owned by `Plan` in `PermArena`),
//! overflow-safe shifted log-sum-exp, and mandatory simulation credibility gate.
#![forbid(unsafe_code)]

use crate::plan_core::{MatrixSoAView, PlanError, PlanErrorCode, PlanResult, Real, ScratchArena};

#[repr(u8)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum EvalTier {
    ClosedForm,
    DeterministicQuadrature,
    RqmcSobol,
    MonteCarloOrFilter,
    PathDependentSim,
}

/// Output SoA slices written by a `PredictiveModel` without owning resource state.
pub struct PredictionOutputSoA<'a> {
    pub expected_value: &'a mut [Real],
    pub epistemic_var: &'a mut [Real],
    pub aleatory_var: &'a mut [Real],
}

/// Mandatory simulation quality diagnostics checked before exposing MC/RQMC/MCMC results.
#[derive(Clone, Copy, Debug)]
pub struct SimulationDiagnostics {
    pub effective_sample_size: Real,
    pub min_required_ess: Real,
    pub rqmc_relative_std_error: Real,
    pub max_allowed_rse: Real,
    pub converged: bool,
}

impl SimulationDiagnostics {
    /// Blocks unconverged or degenerate simulations from reaching downstream optimizers.
    ///
    /// # Errors
    /// Returns `PlanErrorCode::UnverifiedSimulationDiagnostics` if any credibility gate fails.
    pub fn verify(&self) -> PlanResult<()> {
        if !self.converged
            || !self.effective_sample_size.is_finite()
            || self.effective_sample_size < self.min_required_ess
            || !self.rqmc_relative_std_error.is_finite()
            || self.rqmc_relative_std_error > self.max_allowed_rse
        {
            return Err(PlanError::new(
                PlanErrorCode::UnverifiedSimulationDiagnostics,
                "Simulation failed ESS, convergence, or RQMC standard-error gate",
                self.effective_sample_size,
            ));
        }
        Ok(())
    }
}

/// Subordinate prediction interface: read-only features in, disjoint output slices out.
pub trait PredictiveModel {
    fn preferred_tier(&self) -> EvalTier;
    fn predict_soa(
        &self,
        features_soa: MatrixSoAView<'_>,
        out: &mut PredictionOutputSoA<'_>,
        scratch: ScratchArena<'_>,
    ) -> PlanResult<()>;
}

/// Overflow- and underflow-safe shifted log-sum-exp `ln(sum_i exp(logits[i]))`.
///
/// # Errors
/// Returns `PlanErrorCode::DimensionMismatch` if empty or `PlanErrorCode::NonFiniteInput` on `NaN`.
pub fn shifted_log_sum_exp(logits: &[Real]) -> PlanResult<Real> {
    if logits.is_empty() {
        return Err(PlanError::new(
            PlanErrorCode::DimensionMismatch,
            "shifted_log_sum_exp requires non-empty input",
            0.0,
        ));
    }
    let mut max_v = Real::NEG_INFINITY;
    for &x in logits {
        if x.is_nan() {
            return Err(PlanError::new(
                PlanErrorCode::NonFiniteInput,
                "NaN logit in shifted_log_sum_exp",
                x,
            ));
        }
        if x > max_v {
            max_v = x;
        }
    }
    if max_v.is_infinite() {
        return Ok(max_v);
    }
    let mut sum_exp = 0.0;
    for &x in logits {
        sum_exp += (x - max_v).exp();
    }
    Ok(max_v + sum_exp.ln())
}
```
