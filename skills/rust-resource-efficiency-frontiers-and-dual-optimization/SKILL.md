---
name: rust-resource-efficiency-frontiers-and-dual-optimization
description: >-
  Guides bidirectional Plan-owned resource efficiency, production frontier econometrics,
  and penalty-free Lagrangian dual budget optimization in Rust 2024: separating efficiency
  ratio (`eta_k = Y/X_k`) from Net Expected Value (`p_y E[Y] - c^T x`), Direction A/B
  zero-alloc SoA coupling (control variates, derived economic covariates, and
  `project_box_budget_soa` Baseline-Preserving Excess Scaling vs Exact Euclidean L2
  projection protecting positive lower bounds `l_i > 0`), Cobb-Douglas & `pulp`-vectorized
  Translog kernels (`faer` Cholesky/`lblt` Hessian concavity), retransformation-bias
  elimination (Fisher-scoring Log-Link Gamma GLM via `faer::qr_in_place` + `MemStack`,
  exact Log-Normal, heteroscedastic Duan smearing, Bayesian log-Student-t safeguards),
  sign-split SFA (`errorfunctions::erfcx` + far-tail asymptotic + `libm::erfc` for JLMS
  & Battese-Coelli TE), and 4-stage `optimize_resource_dual` with tolerance-separated
  Brent root-finding. Use when modeling resource efficiency, production frontiers, SFA,
  or shared-budget dual optimization in Rust.
---

# Rust 2024 Resource Efficiency, Production Frontiers & Dual Budget Optimization

Distilled from the **Universal Mathematical Planning System Rust 2024 Specification (§§5, 6.1–6.2, 6.4, 10.4)**, **Christensen–Jorgenson–Lau Translog**, **Duan (1983) Retransformation**, **JLMS (1982) / Battese–Coelli (1988) Stochastic Frontier Analysis**, and **Safeguarded Lagrangian Budget Duals**.

> **Scope Distinction:** Use **`rust-resource-efficiency-frontiers-and-dual-optimization`** for Plan-owned resource efficiency vs. Net Value, Cobb–Douglas/Translog production kernels, Gamma GLM IRLS & retransformation bias, sign-split `erfcx` SFA, bound-safe box-budget projection, control variates, and 1D shared-budget Lagrangian duals. See **`rust-constrained-conic-milp-and-stochastic-optimization`** for L-BFGS-B internals, `clarabel` conic LP/QP/SOCP, MILP, SAA, and $\text{CVaR}_\alpha$; **`rust-arena-soa-numerics-and-zero-alloc-verification`** for `ScratchArena` and `MatrixSoAView`; and **`rust-universal-plan-architecture-mpc-and-adaptation`** for top-level `Plan` ownership.

## Core Engineering Rules

1. **Always Separate Efficiency Ratios ($\eta_k = Y / X_k$) from Net Expected Value ($p_y \mathbb{E}[Y] - c^T x$):**
   - Under diminishing marginal returns, maximizing a unit productivity ratio $\eta_k$ selects a tiny operating point, whereas maximizing Net Expected Value expands commitment until $\text{MVP}_i = p_y \text{MPP}_i = c_i$ or a hard bound/budget binds. Every `ResourceEfficiencySoAView` retains both side-by-side.
2. **Never Use Naive Multiplicative Scaling ($x \cdot B / (c^T x)$) on Box-Budget Projections:**
   - Whenever any lower bound is strictly positive ($l_i > 0$, e.g., guarding $\ln X_i$ covariates against `NaN`), uniform downscaling drags coordinates below $l_i$. Use **`project_box_budget_soa`** with either **Baseline-Preserving Excess Scaling** ($x_i = l_i + \alpha(x_i^{\text{clip}} - l_i)$ in $O(n)$) or **Exact Euclidean ($L_2$) Projection** ($x_i(\lambda) = \operatorname{clip}(x_i^{\text{raw}} - \lambda c_i, l_i, u_i)$ via breakpoint sorting or Brent in `ScratchArena`).
3. **Eliminate Log-Scale Retransformation Bias & Guard Bayesian Log-Student-$t$ Divergence:**
   - Naive $\exp(\hat{\eta})$ underestimates $\mathbb{E}[Y \mid x]$ by Jensen's inequality. Prefer direct-scale **Log-Link Gamma GLM** solved via Fisher-scoring IRLS with **`faer::qr_in_place` + `MemStack`** (never normal equations $X^T W X$ that square $\kappa(X)$!).
   - When fitting log-linear OLS, use exact $\exp(\hat{\eta} + \frac{1}{2}\sigma^2)$ (Gaussian) or **heteroscedastic-aware Duan smearing** via shifted log-sum-exp. For Bayesian log-linear regression with conjugate Inverse-Gamma $\sigma^2$, the natural-scale log-Student-$t$ mean **diverges for all finite $n$**—use a GIG prior, Zellner relative quadratic loss, or `statrs::distribution::StudentsT` quantiles.
4. **Compute SFA Technical Efficiency with Sign-Split `errorfunctions::erfcx`—Never Raw $\phi(z)/\Phi(z)$:**
   - On favorable shocks ($z_i = \mu_{i*}/\sigma_* \ll -8$), IEEE 754 `f64` $\Phi(z_i)$ underflows to `0.0` (`0/0 = NaN`), while for $z_i \gg 30$, $\exp(\frac{1}{2}\sigma_*^2 - \mu_{i*})$ overflows to `inf`.
   - Use **`errorfunctions::RealErrorFunctions::erfcx`** (or `xsf::erfcx`) with a 5-term far-tail asymptotic expansion for $u > 26$ ($< 10^{-15}$ rel. error) and `libm::erfc` on the opposite branch, cancelling the $\exp$ prefactor identically so Battese–Coelli $\widehat{\text{TE}}_i^{\text{BC}} \in (0, 1]$ stays exact across $z_i \in [-500, +500]$.
5. **Gate Shared-Budget Lagrangian Duals (`optimize_resource_dual`) Through 4 Verification Stages:**
   - (1) Primal feasibility gate ($\sum c_i l_i \le B$ else `InfeasibleBudget`); (2) Inactive budget gate at $\lambda = 0$ (if $c^T x^*(0) \le B$, return $\lambda^* = 0$); (3) Adaptive bracket doubling ($\lambda_{\text{hi}} \leftarrow 2\lambda_{\text{hi}}$ until $g(\lambda_{\text{hi}}) \le 0$) + concavity/duality-gap audit (`NonConcaveDualityGap` on non-concave Translog); (4) Tolerance-separated Brent root-finding (`basin::solver::BrentRoot` or zero-alloc Brent) with inner L-BFGS-B tolerance **$\le 10^{-2} \times$ Brent tolerance** and KKT complementary-slackness audit.

## Verification Commands

```sh
cargo clippy --all-targets -- -D warnings
cargo test --workspace --release
```

## Reference Guides

- **[Production Functions, Gamma GLM QR IRLS, Retransformation & Sign-Split `erfcx` SFA](./references/production-frontiers-retransformation-and-sfa.md)** — Cobb–Douglas/Translog elasticities & `faer` Hessian concavity, `qr_in_place` Fisher-scoring IRLS, Duan smearing, and complete `#![forbid(unsafe_code)]` sign-split `erfcx` JLMS & Battese–Coelli SFA kernel.
- **[Bidirectional SoA Coupling, Bound-Safe Box-Budget Projection & 4-Stage Dual Solver](./references/bidirectional-soa-projection-and-budget-duals.md)** — `ResourceSpecView`/`ResourceEfficiencySoAView`, `project_box_budget_soa` (Excess Scaling vs. Exact $L_2$ projection), Welford control variates, and 4-stage `optimize_resource_dual` KKT certification.
