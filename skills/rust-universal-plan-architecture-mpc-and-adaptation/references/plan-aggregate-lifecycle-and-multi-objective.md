# `Plan` Aggregate, 5-Stage Lifecycle Newtypes, `DomainAdapter` & Multi-Objective Utility

Distilled from the **Universal Mathematical Planning System Rust 2024 Specification (§§1–3, 7.1, 11–12)**.

## 1. Ten-Component Universal Plan Tuple $P = (S, D, A, R, C, O, M, U, H, E)$

| Symbol | Role | Rust 2024 Representation | Invariant |
| :--- | :--- | :--- | :--- |
| $S$ | State space & $s_t$ | `PlanState<'a>` (64-byte aligned `&'a [Real]` + discrete mode flags) | Snapshot read-only during generation/optimization |
| $D$ | Controlled decisions | `DecisionSpace<'a>` (`&'a [VariableSpec]` with `VariableDomain`) | Exhaustive match blocks wrong solver dispatch |
| $A$ | Candidate actions | `AlternativeSet<'a>` (`MatrixSoAView<'a>` / `faer::MatRef`) | $K=1$ standalone vs. $K \ge 2$ comparative gate |
| $R$ | Resources & frontiers | `ResourceContext<'a>` (`ResourceSpecView<'a>`) | Peer to $M$; never owns predictive parameters |
| $C$ | Hard constraints | `ConstraintSystem` → `PlanResult<FeasibilityReport>` | Infeasible candidates quarantined, never selected |
| $O$ | Objectives & trade-offs | `ObjectiveSystem` (`AggregationPolicy`, `Sense`) | Raw $f_m(x)$ always preserved alongside scalar utility |
| $M$ | Predictive models | `&'plan dyn PredictiveModel` | Peer to $R$; forecasts are informational, not decisions |
| $U$ | Epistemic/aleatory | `UncertaintyContext` (53-bit `f64` Sobol + `rand_xoshiro` CRN) | Epistemic ($\theta$) kept distinct from aleatory ($\epsilon$) |
| $H$ | Horizon & schedule | `HorizonSpec` + `ScheduleNetwork` (`petgraph` → CSR) | Acyclic DAG verified via `algo::toposort` |
| $E$ | Execution ledger | `ExecutionLedger<'plan>` (`&'plan [PlanRevisionSnapshot<'plan>]`) | Append-only in `PermArena`; never mutates history |

---

## 2. Compile-Time 5-Stage Lifecycle Firewall, `VariableDomain` & `DomainAdapter`

```rust
//! Compile-time lifecycle separation (`#[repr(transparent)]`, no `Deref`/`From`),
//! exhaustive `VariableDomain` & `AggregationPolicy`, and `DomainAdapter` extensibility.
#![forbid(unsafe_code)]

use crate::plan_core::{PlanError, PlanErrorCode, PlanResult, Real};

// --- 5-Stage Epistemic/Action Lifecycle Firewall ---
// WHY: Deliberately omitting `Deref` and cross-stage `From` prevents a solver
// recommendation or forecast from ever being logged as an executed action by accident.

#[repr(transparent)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PredictedOutcome<T>(T);

#[repr(transparent)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct SolverRecommendation<T>(T);

#[repr(transparent)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ApprovedDecision<T>(T);

#[repr(transparent)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ExecutedAction<T>(T);

#[repr(transparent)]
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct ObservedTelemetry<T>(T);

impl<T> PredictedOutcome<T> {
    #[inline]
    pub const fn new(value: T) -> Self { Self(value) }
    #[inline]
    pub const fn as_inner(&self) -> &T { &self.0 }
}

impl<T> SolverRecommendation<T> {
    #[inline]
    pub const fn new(value: T) -> Self { Self(value) }
    #[inline]
    pub const fn as_inner(&self) -> &T { &self.0 }

    /// Explicit authorization gate: only an authorized `Plan` transition promotes a
    /// `SolverRecommendation` into an `ApprovedDecision`.
    #[inline]
    pub fn approve(self, hard_feasible: bool) -> PlanResult<ApprovedDecision<T>> {
        if !hard_feasible {
            return Err(PlanError::new(
                PlanErrorCode::HardConstraintViolation,
                "Cannot approve an infeasible solver recommendation",
                0.0,
            ));
        }
        Ok(ApprovedDecision(self.0))
    }
}

impl<T> ApprovedDecision<T> {
    #[inline]
    pub const fn as_inner(&self) -> &T { &self.0 }
    #[inline]
    pub fn mark_executed(self) -> ExecutedAction<T> { ExecutedAction(self.0) }
}

impl<T> ExecutedAction<T> {
    #[inline]
    pub const fn as_inner(&self) -> &T { &self.0 }
}

impl<T> ObservedTelemetry<T> {
    #[inline]
    pub const fn new(value: T) -> Self { Self(value) }
    #[inline]
    pub const fn as_inner(&self) -> &T { &self.0 }
}

/// Exhaustive decision coordinate domain—checked structurally before solver dispatch.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum VariableDomain {
    Continuous { lower: Real, upper: Real },
    BoundedInteger { lower: i64, upper: i64 },
    Binary,
    Categorical { cardinality: u32 },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Sense {
    Maximize,
    Minimize,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum AggregationPolicy {
    Single,
    Weighted,
    KeeneyRaiffa,
    Lexicographic,
    Goal,
    Pareto,
}

/// Cardinality gate: comparative ranking strictly requires `K >= 2` alternatives.
///
/// # Errors
/// Returns `PlanErrorCode::InsufficientAlternativesForComparison` when `n_alternatives < 2`.
#[inline]
pub fn require_comparative_cardinality(n_alternatives: usize) -> PlanResult<()> {
    if n_alternatives < 2 {
        return Err(PlanError::new(
            PlanErrorCode::InsufficientAlternativesForComparison,
            "Comparative ranking requires at least K >= 2 alternatives",
            n_alternatives as Real,
        ));
    }
    Ok(())
}

/// Compile-time domain extensibility boundary (zero domain branches inside core `Plan`).
pub trait DomainAdapter {
    type State;
    type Decision;
    type UnitTag;

    fn step_state(&self, state: &Self::State, decision: &Self::Decision) -> PlanResult<Self::State>;
    fn check_hard_constraints(&self, state: &Self::State, decision: &Self::Decision) -> PlanResult<bool>;
}
```

---

## 3. Keeney–Raiffa Multiplicative Utility & Exact Pareto Filtration

When normalized single-attribute utilities $u_m \in [0, 1]$ satisfy mutual utility independence:
- If $\sum_{m=1}^M k_m = 1$ (additive independence): $U(u) = \sum_{m=1}^M k_m u_m$.
- If $\sum_{m=1}^M k_m \ne 1$: solve $1 + k = \prod_{m=1}^M (1 + k k_m)$ for the unique non-zero root $k > -1$ via safeguarded Brent (`basin::solver::BrentRoot` or internal zero-alloc Brent):
  - **Substitutes ($\sum k_m > 1$):** unique root in $(-1, 0)$.
  - **Complements ($\sum k_m < 1$):** unique root in $(0, \infty)$.
  - Evaluate $U(u) = \frac{1}{k}\left[\prod_{m=1}^M (1 + k k_m u_m) - 1\right]$.
- Under `AggregationPolicy::Pareto`, filter non-dominated candidates via `pare::ParetoFrontier` (or `pareto_front`) with explicit per-objective `Direction::Maximize`/`Direction::Minimize` and return all raw $f_m(x)$ columns.
