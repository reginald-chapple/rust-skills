# SAA, Mak–Morton–Wood MRP Optimality Gaps & Rockafellar–Uryasev Variational $\text{CVaR}_\alpha$

Distilled from the **Universal Mathematical Planning System Rust 2024 Specification (§§6.5, 7.2, Slice 10)**.

## 1. Mak–Morton–Wood (1999) Multiple Replications Procedure (MRP)

Because optimizing over a finite scenario sample exploits favorable draws, Sample Average Approximation (SAA) carries upward maximization bias: $\mathbb{E}[\hat{v}_N] \ge v^*$. To certify a candidate $\hat{x} \in \mathcal{F}$:

1. Draw $M$ independent RQMC replications $\Xi^{(1)}, \dots, \Xi^{(M)}$ ($M \ge 20$), each of size $N$.
2. For each replication $m$, solve $\hat{v}_N^{(m)} = \max_{x \in \mathcal{F}} \hat{f}_N^{(m)}(x)$ and evaluate the fixed candidate $\hat{f}_N^{(m)}(\hat{x})$ on the **exact same scenario set $\Xi^{(m)}$** (Common Random Numbers).
3. Form paired optimality-gap samples $G_m(\hat{x}) = \hat{v}_N^{(m)} - \hat{f}_N^{(m)}(\hat{x}) \ge 0$.
4. Accumulate $\bar{G}_M$ and sample standard deviation $s_G$ via Welford (`average::Variance`) and report the one-sided $(1 - \alpha)$ upper confidence bound using `statrs::distribution::StudentsT`:

$$\text{UCB}_{1-\alpha}(v^* - f(\hat{x})) = \bar{G}_M + t_{M-1, 1-\alpha} \frac{s_G}{\sqrt{M}}$$

5. Pair with an independent out-of-sample evaluation $\hat{f}_{N_{\text{oos}}}(\hat{x})$ ($N_{\text{oos}} \gg N$).

```rust
//! Mak-Morton-Wood paired CRN optimality-gap accumulator (Welford variance) and
//! exact Rockafellar-Uryasev empirical CVaR_alpha evaluation.
#![forbid(unsafe_code)]

use crate::plan_core::{PlanError, PlanErrorCode, PlanResult, Real};

#[derive(Clone, Copy, Debug)]
pub struct MrpGapCertificate {
    pub replications: usize,
    pub mean_gap: Real,
    pub std_error: Real,
    pub upper_confidence_bound: Real,
}

/// Computes the Mak-Morton-Wood paired optimality-gap certificate from `M >= 2` CRN replications.
/// Pass `t_critical = StudentsT::new(0.0, 1.0, (m - 1) as f64)?.inverse_cdf(1.0 - alpha)`.
///
/// # Errors
/// Returns `PlanErrorCode::DimensionMismatch` if slice lengths differ or `M < 2`,
/// or `PlanErrorCode::NonFiniteInput` on non-finite values or negative paired gaps.
pub fn certify_mrp_optimality_gap(
    rep_opt_values: &[Real],
    rep_candidate_values: &[Real],
    t_critical: Real,
) -> PlanResult<MrpGapCertificate> {
    let m = rep_opt_values.len();
    if rep_candidate_values.len() != m || m < 2 {
        return Err(PlanError::new(
            PlanErrorCode::DimensionMismatch,
            "MRP requires M >= 2 matching replication slices",
            m as Real,
        ));
    }
    if !t_critical.is_finite() || t_critical <= 0.0 {
        return Err(PlanError::new(
            PlanErrorCode::NonFiniteInput,
            "t_critical must be finite and positive",
            t_critical,
        ));
    }

    // Welford single-pass mean & variance over paired gaps G_m = v_hat_m - f_hat_m(x_hat) >= 0.
    let mut mean = 0.0;
    let mut m2 = 0.0;
    for i in 0..m {
        let gap = rep_opt_values[i] - rep_candidate_values[i];
        if !gap.is_finite() || gap < -1e-10 {
            return Err(PlanError::new(
                PlanErrorCode::NonFiniteInput,
                "Invalid or strictly negative paired CRN optimality gap",
                gap,
            ));
        }
        let g = gap.max(0.0);
        let k = (i + 1) as Real;
        let delta = g - mean;
        mean += delta / k;
        m2 += delta * (g - mean);
    }

    let sample_var = m2 / ((m - 1) as Real);
    let std_error = (sample_var / (m as Real)).sqrt();
    let ucb = mean + t_critical * std_error;
    Ok(MrpGapCertificate {
        replications: m,
        mean_gap: mean,
        std_error,
        upper_confidence_bound: ucb,
    })
}
```

---

## 2. Rockafellar–Uryasev Variational $\text{CVaR}_\alpha$ Linearization

Given $S$ equiprobable loss scenarios $L_s(x)$ (or weights $p_s$ summing to 1), confidence level $\alpha \in (0, 1)$ (e.g., $\alpha = 0.95$ for the worst 5% tail), and risk-aversion weight $\lambda_{\text{risk}} \ge 0$:

$$\max_{x \in \mathcal{F},\; \zeta \in \mathbb{R},\; z \in \mathbb{R}_+^S} \; \mathbb{E}[U(x, \xi)] - \lambda_{\text{risk}} \left( \zeta + \frac{1}{1 - \alpha} \sum_{s=1}^S p_s z_s \right)$$

subject to $z_s \ge L_s(x) - \zeta$ and $z_s \ge 0$ for all $s = 1, \dots, S$.

- **Why this formulation:** Avoids non-differentiable sorting, preserves convexity/linearity (so **`clarabel`** solves continuous LP/QP/SOCP and **`good_lp`/`highs`/`microlp`** solves MILP globally), and recovers $\text{VaR}_\alpha = \zeta^*$ as a free byproduct.
- **Chance Constraints ($\mathbb{P}(g(x, \xi) \le 0) \ge 1 - \beta$):** For exact discrete-scenario enforcement, introduce binary indicators $y_s \in \{0, 1\}$ with tightened data-driven Big-$M$ ($g(x, \xi_s) \le M_s y_s$, $\sum_s p_s y_s \le \beta$) in `good_lp`/`highs`/`microlp`, or use the conservative convex $\text{CVaR}_{1-\beta}(g(x, \xi)) \le 0$ inner approximation in `clarabel`.
