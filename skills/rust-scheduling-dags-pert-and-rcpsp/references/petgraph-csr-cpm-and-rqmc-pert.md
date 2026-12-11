# `petgraph` → `PermArena` CSR DAGs, Deterministic CPM & Merge-Bias-Free RQMC-PERT

Distilled from the **Universal Mathematical Planning System Rust 2024 Specification (§§8.1–8.2, Slice 11)**.

## 1. Setup-Time `petgraph` Validation → Hot-Path `PermArena` CSR

1. Build the precedence network in `petgraph::graph::Graph<ActivitySpec, PrecedenceLag, Directed>` during `Plan` setup.
2. Run `petgraph::algo::toposort(&graph, None)`; on `Err(_)`, return `Err(PlanError::new(PlanErrorCode::CyclicDependencyGraph, ...))`.
3. Reindex nodes by topological rank `0..n` and write forward/reverse adjacency lists into contiguous `PermArena` CSR slices (`succ_offsets`, `succ_nodes`, `succ_lags` and `pred_offsets`, `pred_nodes`, `pred_lags`). Hot CPM and RQMC-PERT passes then run with **zero heap allocations** and sequential cache access.

---

## 2. Deterministic CPM Forward/Backward Pass & Beta-PERT Moments

```rust
//! Zero-allocation CSR Critical Path Method (CPM) forward/backward pass
//! and classical Beta-PERT baseline moments.
#![forbid(unsafe_code)]

use crate::plan_core::{PlanError, PlanErrorCode, PlanResult, Real};

/// Topologically ordered precedence DAG stored in contiguous `PermArena` CSR slices.
/// INVARIANT: For every edge `u -> v`, `u < v` (guaranteed by `petgraph::algo::toposort`).
#[derive(Clone, Copy, Debug)]
pub struct CsrScheduleDag<'a> {
    pub n_activities: usize,
    pub succ_offsets: &'a [usize], // length n_activities + 1
    pub succ_nodes: &'a [usize],   // length n_edges
    pub succ_lags: &'a [Real],     // finish-to-start lag >= 0 (or signed offset)
}

#[derive(Debug)]
pub struct CpmOutput<'a> {
    pub es: &'a mut [Real],          // Earliest Start
    pub ef: &'a mut [Real],          // Earliest Finish
    pub ls: &'a mut [Real],          // Latest Start
    pub lf: &'a mut [Real],          // Latest Finish
    pub total_float: &'a mut [Real], // LS - ES (<= tol => critical)
}

/// Computes classical Beta-PERT `(mean, variance)` from `(optimistic, most_likely, pessimistic)`.
///
/// # Errors
/// Returns `PlanErrorCode::NonFiniteInput` if any bound is non-finite or `a > m` or `m > b`.
#[inline]
pub fn beta_pert_moments(a: Real, m: Real, b: Real) -> PlanResult<(Real, Real)> {
    if !a.is_finite() || !m.is_finite() || !b.is_finite() || a < 0.0 || a > m || m > b {
        return Err(PlanError::new(
            PlanErrorCode::NonFiniteInput,
            "Beta-PERT requires finite 0 <= optimistic <= most_likely <= pessimistic",
            b - a,
        ));
    }
    let mean = (a + 4.0 * m + b) / 6.0;
    let std = (b - a) / 6.0;
    Ok((mean, std * std))
}

/// Runs deterministic O(|V| + |E|) CPM forward and backward passes over a topologically sorted CSR DAG.
/// Returns the deterministic project makespan `C_max`.
///
/// # Errors
/// Returns `PlanErrorCode::DimensionMismatch` or `PlanErrorCode::NonFiniteInput`.
pub fn eval_cpm_csr(
    dag: &CsrScheduleDag<'_>,
    durations: &[Real],
    out: &mut CpmOutput<'_>,
) -> PlanResult<Real> {
    let n = dag.n_activities;
    if durations.len() != n
        || dag.succ_offsets.len() != n + 1
        || out.es.len() != n
        || out.ef.len() != n
        || out.ls.len() != n
        || out.lf.len() != n
        || out.total_float.len() != n
    {
        return Err(PlanError::new(
            PlanErrorCode::DimensionMismatch,
            "CPM buffer lengths must match n_activities",
            n as Real,
        ));
    }

    out.es.fill(0.0);
    let mut makespan = 0.0_f64;

    // Forward pass (topological order 0..n)
    for u in 0..n {
        let dur = durations[u];
        if !dur.is_finite() || dur < 0.0 {
            return Err(PlanError::new(
                PlanErrorCode::NonFiniteInput,
                "Activity duration must be finite and non-negative",
                dur,
            ));
        }
        let ef_u = out.es[u] + dur;
        out.ef[u] = ef_u;
        makespan = makespan.max(ef_u);

        let start = dag.succ_offsets[u];
        let end = dag.succ_offsets[u + 1];
        for e in start..end {
            let v = dag.succ_nodes[e];
            let candidate_es = ef_u + dag.succ_lags[e];
            if candidate_es > out.es[v] {
                out.es[v] = candidate_es;
            }
        }
    }

    // Backward pass (reverse topological order (0..n).rev())
    out.lf.fill(makespan);
    for u in (0..n).rev() {
        let start = dag.succ_offsets[u];
        let end = dag.succ_offsets[u + 1];
        let mut lf_u = makespan;
        for e in start..end {
            let v = dag.succ_nodes[e];
            let req = out.ls[v] - dag.succ_lags[e];
            if req < lf_u {
                lf_u = req;
            }
        }
        out.lf[u] = lf_u;
        out.ls[u] = lf_u - durations[u];
        out.total_float[u] = (out.ls[u] - out.es[u]).max(0.0);
    }

    Ok(makespan)
}
```

---

## 3. Eliminating MacCrimmon–Ryavec Merge-Event Bias via `pulp`-Vectorized RQMC-PERT

- **Merge-Event Bias:** On $k$ parallel independent paths with equal mean $\mu$, the true merge-node start time $\max(T_1, \dots, T_k)$ has $\mathbb{E}[\max_j T_j] > \mu$. Classical PERT ignores non-critical parallel paths, underestimating mean makespan and misidentifying bottleneck activities.
- **SoA Vectorized Simulation:** Store scenario durations in a 64-byte aligned `MatrixSoAView` (`n_activities` rows × `n_scenarios` padded columns), invert 53-bit `f64` Owen-scrambled Sobol draws via `statrs` Beta/Triangular PPF (or `puruspe::invbetai`), and run the CSR forward/backward pass across all `n_scenarios` lanes simultaneously with `pulp` SIMD (`es[v][s] = es[v][s].max(ef[u][s] + lag)`).
- **Criticality Index:** For each activity $u$, $\text{CI}_u = \frac{1}{S} \sum_{s=1}^S \mathbf{1}[\text{TF}_{u,s} \le \varepsilon]$ measures the exact probability that delaying $u$ delays total project completion.
