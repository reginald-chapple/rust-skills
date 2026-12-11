---
name: rust-scheduling-dags-pert-and-rcpsp
description: >-
  Guides temporal planning, precedence DAG scheduling, stochastic PERT merge-bias
  mitigation, Resource-Constrained Project Scheduling (RCPSP), and discrete-event
  simulation in Rust 2024: `petgraph::graph::Graph` + `petgraph::algo::toposort`
  cycle detection (`PlanErrorCode::CyclicDependencyGraph`) flattened into contiguous
  `PermArena` CSR slices, deterministic Critical Path Method (ES/EF/LS/LF/Total Float),
  MacCrimmon-Ryavec Merge-Event Bias elimination via `pulp`-vectorized RQMC
  Beta/Triangular (`statrs`/`puruspe::invbetai`) forward passes + per-activity
  Criticality Indices, RCPSP renewable resource-calendar capacity invariants via
  `pumpkin-solver` CP / `good_lp`+`highs`/`microlp` time-indexed MILP / arena
  Serial & Parallel SGS, and `nexosim` multi-threaded DES. Use when implementing
  project schedulers, precedence DAGs, stochastic PERT, RCPSP, or DES in Rust.
---

# Rust 2024 Temporal Planning, Precedence DAGs, RQMC-PERT & RCPSP

Distilled from the **Universal Mathematical Planning System Rust 2024 Specification (§8, Slice 11)**, **MacCrimmon & Ryavec (1967) PERT Merge-Event Bias**, **`petgraph` → CSR Arena Flattening**, **`pumpkin-solver` CP / `good_lp` MILP RCPSP**, and **`nexosim` DES**.

> **Scope Distinction:** Use **`rust-scheduling-dags-pert-and-rcpsp`** for precedence DAG validation & CSR flattening, deterministic CPM, merge-bias-corrected RQMC-PERT & Criticality Indices, RCPSP capacity scheduling (`pumpkin-solver`, `microlp`/`highs`, SGS), and `nexosim` DES. See **`rust-constrained-conic-milp-and-stochastic-optimization`** for general MILP/CP/CVaR dispatch; **`rust-probabilistic-forecasting-qmc-and-value-of-information`** for 53-bit Sobol RQMC & CRN streams; and **`rust-arena-soa-numerics-and-zero-alloc-verification`** for `PermArena`/`ScratchArena` and `pulp` SoA layouts.

## Core Engineering Rules

1. **Validate Precedence Acyclicity with `petgraph::algo::toposort`, Then Flatten to `PermArena` CSR:**
   - Construct activity networks (finish-to-start, start-to-start, finish-to-finish, and lags) in `petgraph::graph::Graph` (`Directed`) during `Plan` setup, verify acyclicity via `petgraph::algo::toposort` (mapping any cycle deterministically to `Err(PlanErrorCode::CyclicDependencyGraph)`), and flatten the topologically ordered adjacency list into contiguous `PermArena` Compressed Sparse Row (CSR) slices (`row_offsets`, `col_indices`, `lags`) so hot CPM and RQMC-PERT passes perform zero heap lookups.
2. **Compute Deterministic CPM Forward/Backward Passes in Linear $O(|V| + |E|)$ Time:**
   - Traverse topological order forward to compute Earliest Start (`ES`) and Earliest Finish (`EF`), then reverse topological order from makespan $C_{\max} = \max_v \text{EF}_v$ to compute Latest Finish (`LF`), Latest Start (`LS`), and Total Float (`TF = LS - ES`). Zero-float activities form the deterministic Critical Path.
3. **Never Trust Analytical PERT Alone on Parallel Paths—Correct MacCrimmon–Ryavec Merge-Event Bias:**
   - Classical Beta-PERT ($\mu = \frac{a + 4m + b}{6}$, $\sigma^2 = (\frac{b-a}{6})^2$) run on expected durations systematically **underestimates expected makespan** and **overestimates variance** whenever parallel paths merge because $\mathbb{E}[\max(X, Y)] > \max(\mathbb{E}[X], \mathbb{E}[Y])$.
   - Treat analytical PERT strictly as a fast initial baseline; execute `pulp`-vectorized SoA forward/backward DAG passes over $S$ RQMC Beta or Triangular duration draws (inverted via `statrs` PPF or `puruspe::invbetai` across 64-byte aligned scenario chunks) to obtain unbiased mean makespan, completion quantiles, and per-activity **Criticality Indices** ($\mathbb{P}(\text{activity } i \text{ is on a critical path})$).
4. **Enforce RCPSP Renewable Resource-Calendar Invariants Structurally ($\sum_{j \in \mathcal{A}(t)} r_{jk} \le R_{kt}$):**
   - Never allow concurrent activities to exceed renewable capacity $R_{kt}$ for any resource $k$ and time period $t$. Dispatch small/medium disjunctive and precedence-heavy schedules to pure-Rust **`pumpkin-solver`** CP (lazy clause generation + cumulative propagation), exact time-indexed formulations to **`good_lp` + `highs` / `microlp`**, or fast hot-path heuristics to arena-allocated **Serial/Parallel Schedule Generation Schemes (SGS)**.
5. **Delegate Non-Markovian Queueing & Logistics Networks to `nexosim` DES:**
   - When state transitions depend on asynchronous event queues, breakdowns, or resource handoffs outside static DAGs, run multi-threaded deterministic Discrete-Event Simulation in **`nexosim`** (`1.0.0`) using CRN seeds from `UncertaintyContext`.

## Verification Commands

```sh
cargo clippy --all-targets -- -D warnings
cargo test --workspace --release
```

## Reference Guides

- **[`petgraph` → `PermArena` CSR DAGs, Deterministic CPM & Merge-Bias-Free RQMC-PERT](./references/petgraph-csr-cpm-and-rqmc-pert.md)** — Complete `#![forbid(unsafe_code)]` CSR CPM forward/backward pass, Beta-PERT moments, and SoA RQMC Criticality Index evaluation.
- **[RCPSP Capacity Invariants, `pumpkin-solver` CP, Time-Indexed MILP & `nexosim` DES](./references/rcpsp-capacity-cp-milp-and-nexosim-des.md)** — RCPSP solver selection matrix, zero-alloc calendar capacity verifier, Serial SGS pattern, and `nexosim` DES integration.
