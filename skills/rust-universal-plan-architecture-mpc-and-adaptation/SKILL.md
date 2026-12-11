---
name: rust-universal-plan-architecture-mpc-and-adaptation
description: >-
  Guides domain-independent mathematical planning architecture, multi-objective trade-off
  selection, execution monitoring, and receding-horizon Model Predictive Control (MPC)
  in Rust 2024: the authoritative `Plan` parent aggregate `P=(S,D,A,R,C,O,M,U,H,E)` with
  borrow-checked peer subordination, exhaustive `VariableDomain` & `AggregationPolicy`
  enums, `K=1` standalone vs `K>=2` comparative gates, hard-constraint feasibility
  firewalls, 5-stage `#[repr(transparent)]` lifecycle newtypes (omitting `Deref`/`From`),
  `DomainAdapter` traits, `pare`/`pareto_front` Pareto skylines & Keeney-Raiffa
  multiplicative utility (`basin::solver::BrentRoot`), `clarabel`/`oximo` `persistent()`
  warm-KKT MPC, and immutable `PlanRevisionSnapshot<'plan>` audit lineage. Use when
  architecting universal planning engines, multi-objective selectors, receding-horizon
  MPC controllers, or versioned replanning loops in Rust.
---

# Rust 2024 Universal `Plan` Architecture, Multi-Objective Trade-Offs & Adaptive MPC

Distilled from the **Universal Mathematical Planning System Rust 2024 Specification (§§1–3, 7.1, 9, 11–12)**, **Keeney & Raiffa (1976) Multi-Attribute Utility**, **Receding-Horizon Model Predictive Control (MPC)**, and Rust's aliasing-XOR-mutability borrow model.

> **Scope Distinction:** Use **`rust-universal-plan-architecture-mpc-and-adaptation`** for top-level `Plan` aggregate ownership, hard-constraint and 5-stage lifecycle firewalls, `DomainAdapter` extensibility, multi-objective selection without silent scalarization, replanning triggers, receding-horizon MPC, and append-only `PlanRevisionSnapshot` lineage. See **`rust-arena-soa-numerics-and-zero-alloc-verification`** for 3-tier arenas and `MatrixSoAView`; **`rust-resource-efficiency-frontiers-and-dual-optimization`** for Cobb–Douglas/Translog/SFA and dual budget optimization; **`rust-constrained-conic-milp-and-stochastic-optimization`** for L-BFGS-B/Clarabel/MILP/CP/SAA/CVaR; **`rust-probabilistic-forecasting-qmc-and-value-of-information`** for `PredictiveModel` and VoI; and **`rust-scheduling-dags-pert-and-rcpsp`** for CPM/PERT/RCPSP.

## Core Engineering Rules

1. **Enforce `Plan` as the Single Authoritative Parent Aggregate ($P = (S, D, A, R, C, O, M, U, H, E)$):**
   - `Plan` owns the backing arenas (`PermArena`, `EpochArena`) and all subordinate capabilities (`PlanState`, `DecisionSpace`, `AlternativeSet`, `ResourceContext`, `ConstraintSystem`, `ObjectiveSystem`, `PredictiveModel`, `UncertaintyContext`, `ScheduleNetwork`, `ExecutionLedger`).
   - **Strict Peer Subordination:** Predictions never own resource budgets or efficiency metrics; Resources never own predictive model parameters. Both exchange 64-byte aligned `MatrixSoAView` borrows strictly under `Plan` coordination, aligned with Rust's `&T` (shared read) XOR `&mut T` (exclusive output/scratch) rules.
2. **Gate Cardinality (`K=1` vs. `K>=2`), Variable Domains, and Hard Feasibility Structurally:**
   - Distinguish standalone evaluation ($K=1$) from comparative ranking ($K \ge 2$); invoking comparative ranking with $K < 2$ must return `Err(PlanErrorCode::InsufficientAlternativesForComparison)`.
   - Encode every coordinate domain in an exhaustive `VariableDomain` enum (`Continuous`, `BoundedInteger`, `Binary`, `Categorical`) so smooth solvers cannot be dispatched to discrete/categorical coordinates.
   - Enforce hard physical/financial/operational constraints ($g(x,s) \le 0, h(x,s) = 0$) as a boolean feasibility firewall—never disguise infeasible candidates behind finite penalty weights.
3. **Separate the 5 Epistemic/Action Lifecycle States at Compile Time via `#[repr(transparent)]` Newtypes:**
   - Wrap values in distinct zero-cost newtypes—`PredictedOutcome<T>`, `SolverRecommendation<T>`, `ApprovedDecision<T>`, `ExecutedAction<T>`, and `ObservedTelemetry<T>`—**deliberately omitting `Deref` and implicit `From` conversions** across stages. A `SolverRecommendation<T>` can never be logged as an `ExecutedAction<T>` without an explicit `Plan` authorization transition.
4. **Never Silently Scalarize Conflicting Objectives—Support Explicit `AggregationPolicy` & Exact Pareto:**
   - Require every `ObjectiveSystem` to declare an exhaustive `AggregationPolicy` (`Single`, `Weighted`, `KeeneyRaiffa`, `Lexicographic`, `Goal`, `Pareto`) and per-objective `Sense::{Maximize, Minimize}`.
   - Under `Pareto`, compute exact non-dominated skylines (`pare::ParetoFrontier` / `pareto_front`) while preserving every raw $f_m(x)$ value. For preference complementarity ($\sum k_m < 1$) or substitutability ($\sum k_m > 1$), solve the Keeney–Raiffa interaction root $1 + k = \prod (1 + k k_m)$ via safeguarded Brent (`basin::solver::BrentRoot`).
5. **Run Closed-Loop Receding-Horizon MPC with Warm KKT Reuse & Immutable Revision Lineage:**
   - At each epoch $t$, ingest `ObservedTelemetry`, compute innovation $e_t = y_t^{\text{obs}} - \hat{y}_t$, track drift with `average` Welford accumulators, and fire configured replanning triggers deterministically.
   - For convex LP/QP/SOCP MPC subproblems, reuse symbolic KKT factorizations via `oximo-clarabel`'s `persistent()` / `clarabel` `update_data` API, commit **only the immediate step $u_0^*$** by default, and append an immutable `PlanRevisionSnapshot<'plan>` in `PermArena` linking `parent_version_id`, trigger reason, prior assumptions, and realized telemetry.

## Verification Commands

```sh
cargo clippy --all-targets -- -D warnings
cargo test --workspace --release
```

## Reference Guides

- **[`Plan` Aggregate, 5-Stage Lifecycle Newtypes, `DomainAdapter` & Multi-Objective Utility](./references/plan-aggregate-lifecycle-and-multi-objective.md)** — `VariableDomain`, `AggregationPolicy`, compile-time lifecycle newtype firewall, `DomainAdapter` trait, Keeney–Raiffa Brent root solver, and `pare` Pareto dominance rules.
- **[Receding-Horizon MPC, Execution Monitoring Triggers & Immutable Audit Lineage](./references/receding-horizon-mpc-triggers-and-versioning.md)** — 4-section auditable evaluation report, innovation/drift trigger matrix, `oximo-clarabel` persistent KKT MPC loop, and append-only `PlanRevisionSnapshot<'plan>` versioning.
