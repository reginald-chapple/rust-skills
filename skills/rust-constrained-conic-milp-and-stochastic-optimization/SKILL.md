---
name: rust-constrained-conic-milp-and-stochastic-optimization
description: >-
  Guides multi-paradigm constrained, conic, mixed-integer, and stochastic optimization
  in Rust 2024: structural `VariableDomain`-driven solver dispatch, zero-allocation
  `ScratchArena` L-BFGS-B (Generalized Cauchy Point, direct primal subspace SMW via
  `faer`, bounded Strong-Wolfe line search, BFGS curvature safeguard) &
  `basin::solver::Lbfgsb`, pure-Rust conic LP/QP/SOCP (`clarabel`, `oximo`
  `clarabel-faer`), MILP (`good_lp` + `highs` / WASM-safe `microlp`), Constraint
  Programming (`pumpkin-solver`), RQMC Sample Average Approximation (SAA) with CRN &
  Mak-Morton-Wood Multiple Replications Procedure (MRP) optimality-gap bounds
  (`statrs::StudentsT` + `average`), Rockafellar-Uryasev variational `CVaR_alpha`
  convex programs & chance constraints, and independent post-solve hard-feasibility
  audits. Use when implementing LP/QP/SOCP/MILP/CP solvers, L-BFGS-B, SAA, or CVaR
  optimization in Rust.
---

# Rust 2024 Constrained, Conic, MILP & Stochastic Optimization

Distilled from the **Universal Mathematical Planning System Rust 2024 Specification (§§6.3, 6.5, 7, 7.2)**, **Byrd–Lu–Nocedal–Zhu L-BFGS-B**, **Mak–Morton–Wood (1999) SAA Optimality Gaps**, and **Rockafellar–Uryasev (2000, 2002) Variational $\text{CVaR}_\alpha$**.

> **Scope Distinction:** Use **`rust-constrained-conic-milp-and-stochastic-optimization`** for solver dispatch across smooth box-constrained (L-BFGS-B/`basin`), conic (`clarabel`/`oximo`), MILP (`good_lp`/`highs`/`microlp`), CP (`pumpkin-solver`), SAA/MRP optimality-gap certification, and variational $\text{CVaR}_\alpha$. See **`rust-resource-efficiency-frontiers-and-dual-optimization`** for 1D shared-budget Lagrangian duals and Translog/SFA; **`rust-probabilistic-forecasting-qmc-and-value-of-information`** for Sobol RQMC/CRN streams and EVPI/EVSI; and **`rust-scheduling-dags-pert-and-rcpsp`** for RCPSP/PERT scheduling.

## Core Engineering Rules

1. **Dispatch Solvers Structurally from `DecisionSpace` Domains & Constraint Geometry:**
   - Pattern-match exhaustively on `VariableDomain` (`Continuous`, `BoundedInteger`, `Binary`, `Categorical`) and constraint convexity before invoking any backend. Never send integer, binary, or categorical coordinates to L-BFGS-B or continuous gradient solvers.
   - Route continuous LP/QP/SOCP to pure-Rust **`clarabel`** (with **`oximo`** `clarabel-faer` LDL backend), discrete/mixed linear models to **`good_lp` + `highs`** (feature-gated C++ FFI) or pure-Rust WASM-safe **`microlp`**, and disjunctive/precedence scheduling to **`pumpkin-solver`** CP.
2. **Enforce All 5 Phases of Compact `ScratchArena` L-BFGS-B Without Penalty Conditioning Decay:**
   - For smooth box-constrained problems ($l \le x \le u$), run L-BFGS-B (`basin::solver::Lbfgsb` or arena-backed compact Byrd–Nocedal–Schnabel $m \in [5, 20]$ using `faer` for the $2m \times 2m$ middle matrix): (1) projected-gradient convergence check, (2) Generalized Cauchy Point (GCP) piecewise-linear active-set identification, (3) direct primal subspace minimization via Sherman–Morrison–Woodbury, (4) bounded Strong-Wolfe line search ($c_1 = 10^{-4}, c_2 = 0.9$), and (5) BFGS curvature safeguard ($s_k^T y_k > \epsilon \|s_k\|\|y_k\|$; skip update **without evicting** oldest pair so $B_k \succ 0$ holds).
3. **Eliminate Non-Differentiable Quantile Sorting with Rockafellar–Uryasev Variational $\text{CVaR}_\alpha$:**
   - Define $\alpha \in (0, 1)$ strictly as the **confidence level** (e.g., $\alpha = 0.95$ averages the worst 5% tail). Linearize $\text{CVaR}_\alpha$ over $S$ scenarios via scalar threshold $\zeta$ and non-negative excess slacks $z_s \ge 0$, $z_s \ge L(x, \xi_s) - \zeta$:
     $$\text{CVaR}_\alpha(x) = \min_{\zeta \in \mathbb{R}} \left\{ \zeta + \frac{1}{(1-\alpha)S} \sum_{s=1}^S z_s \right\}$$
   - Dispatch continuous formulations to **`clarabel`** and mixed-integer formulations to **`good_lp`/`highs`/`microlp`**; optimal $\zeta^*$ recovers $\text{VaR}_\alpha$ automatically.
4. **Certify SAA Solutions Against Upward Bias via Mak–Morton–Wood MRP & Out-of-Sample Testing:**
   - Finite-sample SAA carries upward maximization bias ($\mathbb{E}[\hat{v}_N] \ge v^*$). Run $M \ge 20$ independent RQMC replications with **identical CRN scenarios** inside both terms of $G_m(\hat{x}) = \hat{v}_N^{(m)} - \hat{f}_N^{(m)}(\hat{x}) \ge 0$, accumulate $\bar{G}_M, s_G$ with **`average`** Welford accumulators, compute the one-sided $(1-\alpha)$ UCB $\bar{G}_M + t_{M-1, 1-\alpha} s_G / \sqrt{M}$ via **`statrs::distribution::StudentsT`**, and pair with an independent out-of-sample evaluation.
5. **Independently Audit Hard Feasibility After Every Solve:**
   - Never trust solver `Optimal` status codes blindly. Re-evaluate every hard inequality, equality, integrality, and box bound directly on the returned $x^*$ before promoting to `SolverRecommendation<T>`.

## Verification Commands

```sh
cargo clippy --all-targets -- -D warnings
cargo test --workspace --release
```

## Reference Guides

- **[Multi-Paradigm Solver Dispatch, Compact L-BFGS-B, `clarabel`, MILP & `pumpkin-solver`](./references/solver-dispatch-lbfgsb-conic-milp-and-cp.md)** — Complete problem-to-crate routing table, L-BFGS-B 5-phase invariants, `oximo`/`clarabel` conic setup, and `good_lp`/`microlp`/`highs` feature gating.
- **[SAA, Mak–Morton–Wood MRP Optimality Gaps & Rockafellar–Uryasev Variational $\text{CVaR}_\alpha$](./references/saa-mrp-optimality-gaps-and-variational-cvar.md)** — Paired CRN MRP gap estimator in Rust 2024, `StudentsT` UCB certification, and linearized $\text{CVaR}_\alpha$ LP/MILP formulation.
