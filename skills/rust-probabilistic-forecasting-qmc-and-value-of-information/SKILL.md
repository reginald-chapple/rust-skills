---
name: rust-probabilistic-forecasting-qmc-and-value-of-information
description: >-
  Guides probabilistic forecasting, uncertainty decomposition, Randomized Quasi-Monte
  Carlo (RQMC), global sensitivity analysis, and preposterior Value of Information in
  Rust 2024: `PredictiveModel` trait (`&'plan dyn PredictiveModel`), 5-tier evaluation
  hierarchy (closed-form `faer`/`statrs`, `gauss-quad` cached in `PermArena`, 53-bit
  `f64` Owen-scrambled Sobol vs `sobol_burley` `f32` precision trap,
  `rand_xoshiro::Xoshiro256PlusPlus::jump()` CRN & `kfilter`/`bayes_estimate` UKF,
  `diffsol` ODE/DAE & `nexosim` DES), epistemic vs aleatory separation, EVPI fast
  upper-bound gate / EVSI / ENGS, Jansen-Saltelli total-effect Sobol indices, Pearl
  `do(x)` counterfactuals, shifted log-sum-exp, `average` Welford/Chan-Golub-LeVeque
  moments, and simulation ESS/convergence gates. Use when building probabilistic
  forecasters, QMC/CRN samplers, sensitivity analyzers, or VoI engines in Rust.
---

# Rust 2024 Probabilistic Forecasting, RQMC & Value of Information

Distilled from the **Universal Mathematical Planning System Rust 2024 Specification (§§4, 6.5, 10.5)**, **Owen-Scrambled Sobol RQMC**, **Jansen (1999) / Saltelli et al. (2010) Global Sensitivity**, and **Preposterior Bayesian Value of Information (EVPI / EVSI / ENGS)**.

> **Scope Distinction:** Use **`rust-probabilistic-forecasting-qmc-and-value-of-information`** for the `PredictiveModel` contract, 5-tier evaluation dispatch, epistemic/aleatory decomposition, 53-bit `f64` RQMC Sobol & `rand_xoshiro` CRN substreams, `gauss-quad` caching, `kfilter`/`bayes_estimate` filtering, Jansen/Saltelli Sobol indices, and EVPI/EVSI/ENGS. See **`rust-resource-efficiency-frontiers-and-dual-optimization`** for Translog/SFA and Gamma GLM retransformation; **`rust-constrained-conic-milp-and-stochastic-optimization`** for SAA/MRP optimality gaps and $\text{CVaR}_\alpha$; and **`rust-arena-soa-numerics-and-zero-alloc-verification`** for arena lifetimes and `MatrixSoAView`.

## Core Engineering Rules

1. **Dispatch Predictions Through the 5-Tier Computational Hierarchy—Never Simulate When Closed Form Suffices:**
   - Select the cheapest exact tier supported by `PredictiveModel`: **(1) Closed-form analytical** (`faer` factorizations + `statrs` PDF/CDF/PPF for linear-Gaussian, Gamma GLM, Bradley–Terry/Plackett–Luce, Multinomial/Nested Logit, linear Kalman); **(2) Deterministic quadrature** (`gauss-quad` Golub–Welsch Gauss–Hermite or $O(n)$ Bogaert Gauss–Legendre precomputed once via `as_node_weight_pairs()` into `PermArena`); **(3) Owen-scrambled Sobol RQMC**; **(4) Standard MC + Sequential Filtering** (`rand_xoshiro::Xoshiro256PlusPlus::jump()`, `kfilter::ukf`, `bayes_estimate`); **(5) Path-dependent ODE/SDE/DES** (`diffsol`, `nexosim`).
2. **Maintain Separate Epistemic ($\theta$) and Aleatory ($\epsilon$) Uncertainty Representations:**
   - Every `PredictiveModel` models $p(y \mid x, \theta, \epsilon)$ with explicit epistemic parameter uncertainty (reducible via sensors/experiments) separated from irreducible aleatory process noise (managed via hedging, buffers, or $\text{CVaR}_\alpha$).
3. **Avoid the `sobol_burley` `f32` Precision Trap on 53-Bit `f64` Quantile Inversions:**
   - `sobol_burley` (`0.5.0`) delivers fast 4-wide SIMD Owen-scrambled Sobol draws up to 256 dimensions, **but its public output is `f32` on $[0, 1)$**. For full 53-bit IEEE 754 `f64` inverse-CDF tail accuracy without grid coarsening, embed 64-bit Sobol direction numbers in `PermArena` with bitwise Owen scrambling (or `scirs2-integrate` `f64` QMC), paired with **`rand_xoshiro::Xoshiro256PlusPlus::jump()`** CRN substreams shared identically across all $K$ alternatives.
4. **Gate Sensor & Experiment Budgets with the Fast `EVPI` Upper Bound Before Running `EVSI`:**
   - Because noisy measurements $Z$ can never outperform perfect clairvoyance, $\text{EVSI}(Z) \le \text{EVPI} = \mathbb{E}_\theta[\max_{x \in \mathcal{F}} U(x,\theta)] - \max_{x \in \mathcal{F}} \mathbb{E}_\theta[U(x,\theta)]$. Reject any proposed sensor or pilot with cost $C_{\text{info}} \ge \text{EVPI}$ **immediately** without preposterior simulation. Only when $C_{\text{info}} < \text{EVPI}$, compute $\text{EVSI}$ and recommend instrumentation iff $\text{ENGS} = \text{EVSI} - C_{\text{info}} > 0$.
5. **Enforce Shifted Log-Sum-Exp, Welford Moments, Non-Negative Jansen Sobol Indices & Diagnostic Gates:**
   - Compute log-probability normalizations via shifted log-sum-exp (`max_v + sum(exp(v - max_v)).ln()`) and `libm::log1p`; accumulate streaming moments via **`average`** Welford / Chan–Golub–LeVeque accumulators; compute total-effect Sobol sensitivity $S_{T_i}$ via the non-negative **Jansen (1999) / Saltelli (2010)** radial estimator; and return `Err(PlanErrorCode::UnverifiedSimulationDiagnostics)` whenever ESS, MCMC chain convergence, or RQMC standard-error gates fail.

## Verification Commands

```sh
cargo clippy --all-targets -- -D warnings
cargo test --workspace --release
```

## Reference Guides

- **[`PredictiveModel` Trait, 5-Tier Evaluation Hierarchy, Quadrature & Filtering](./references/predictive-model-hierarchy-and-filtering.md)** — `&'plan dyn PredictiveModel` interface, `gauss-quad` `PermArena` caching, shifted log-sum-exp, `kfilter`/`bayes_estimate` UKF + box projection, and simulation diagnostic gates.
- **[53-Bit RQMC Sobol, `rand_xoshiro` CRN, Jansen/Saltelli Sensitivity & EVPI/EVSI/ENGS](./references/rqmc-sobol-crn-sensitivity-and-voi.md)** — `sobol_burley` `f32` vs. 53-bit `f64` Sobol guidance, `Xoshiro256PlusPlus::jump()` CRN substreams, complete `#![forbid(unsafe_code)]` Jansen total-effect Sobol & EVPI/ENGS gate kernels.
