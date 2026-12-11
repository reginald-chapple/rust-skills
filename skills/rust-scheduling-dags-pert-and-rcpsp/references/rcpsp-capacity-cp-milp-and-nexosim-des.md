# RCPSP Capacity Invariants, `pumpkin-solver` CP, Time-Indexed MILP & `nexosim` DES

Distilled from the **Universal Mathematical Planning System Rust 2024 Specification (§§8.3, 11, Slice 11)**.

## 1. RCPSP Renewable Capacity Invariant & Backend Selection

Every feasible schedule must satisfy both precedence edges ($S_v \ge S_u + d_u + \text{lag}_{uv}$) and renewable resource calendar capacities across every resource $k \in \{1,\dots,R\}$ and time period $t \in \{0,\dots,T-1\}$:

$$\sum_{j \in \mathcal{A}(t)} r_{jk} \le R_{kt}, \qquad \mathcal{A}(t) = \{ j : S_j \le t < S_j + d_j \}$$

| Problem Scale & Structure | Recommended Rust Backend | Strengths |
| :--- | :--- | :--- |
| Precedence + disjunctive + cumulative RCPSP | **`pumpkin-solver`** (`0.5.0`, pure Rust CP) | Native cumulative/disjunctive propagation and lazy clause generation without huge time-indexed binary matrices |
| Exact small/medium horizon with linear costs | **`good_lp` + `highs` / `microlp`** (time-indexed MILP) | Exact global optimality + linear budget/resource coupling (`x_{j,t} \in \{0,1\}`) |
| Hot-path heuristic / warm-start / large $n$ | **Arena Serial / Parallel SGS** (`ScratchArena`) | Zero heap allocations; guarantees hard precedence & capacity feasibility in microseconds |
| Non-Markovian queueing, breakdowns, logistics | **`nexosim`** (`1.0.0`, multi-threaded DES) | Actor-based async discrete-event simulation with deterministic seeded event clocks |

---

## 2. Independent RCPSP Hard-Feasibility Verifier (`#![forbid(unsafe_code)]`)

Always verify candidate schedules returned by CP, MILP, or SGS against the calendar capacity invariant independently before promoting to `SolverRecommendation`:

```rust
//! Independent zero-allocation RCPSP precedence & renewable resource-calendar audit.
#![forbid(unsafe_code)]

use crate::plan_core::{PlanError, PlanErrorCode, PlanResult, Real};

/// Verifies that `start_times` and `durations` satisfy renewable capacity `capacity_kt[k * horizon + t]`
/// across all resources `k` and periods `t in 0..horizon` using a scratch usage buffer.
///
/// # Errors
/// Returns `PlanErrorCode::DimensionMismatch` if slice lengths mismatch or
/// `PlanErrorCode::HardConstraintViolation` on the first capacity over-allocation.
pub fn verify_rcpsp_capacity(
    start_times: &[usize],
    durations: &[usize],
    demands_jk: &[Real],   // row-major [n_activities * n_resources]
    capacity_kt: &[Real],  // row-major [n_resources * horizon]
    n_resources: usize,
    horizon: usize,
    scratch_usage_kt: &mut [Real],
) -> PlanResult<()> {
    let n = start_times.len();
    let expected_cap = n_resources.saturating_mul(horizon);
    if durations.len() != n
        || demands_jk.len() != n.saturating_mul(n_resources)
        || capacity_kt.len() != expected_cap
        || scratch_usage_kt.len() != expected_cap
    {
        return Err(PlanError::new(
            PlanErrorCode::DimensionMismatch,
            "RCPSP verifier slice dimensions mismatch",
            n as Real,
        ));
    }

    scratch_usage_kt.fill(0.0);
    for j in 0..n {
        let s = start_times[j];
        let e = s.checked_add(durations[j]).ok_or_else(|| {
            PlanError::new(PlanErrorCode::HardConstraintViolation, "Activity end overflow", s as Real)
        })?;
        if e > horizon {
            return Err(PlanError::new(
                PlanErrorCode::HardConstraintViolation,
                "Activity exceeds planning horizon",
                e as Real,
            ));
        }
        for k in 0..n_resources {
            let r_jk = demands_jk[j * n_resources + k];
            if r_jk == 0.0 {
                continue;
            }
            for t in s..e {
                let idx = k * horizon + t;
                scratch_usage_kt[idx] += r_jk;
                if scratch_usage_kt[idx] > capacity_kt[idx] + 1e-9 {
                    return Err(PlanError::new(
                        PlanErrorCode::HardConstraintViolation,
                        "RCPSP renewable resource capacity exceeded",
                        scratch_usage_kt[idx] - capacity_kt[idx],
                    ));
                }
            }
        }
    }
    Ok(())
}
```
