# Production Functions, Gamma GLM QR IRLS, Retransformation & Sign-Split `erfcx` SFA

Distilled from the **Universal Mathematical Planning System Rust 2024 Specification (§§6.2, 10.4, Slice 7)**.

## 1. Cobb–Douglas & Symmetric Translog Analytical Derivatives

For strictly positive resource inputs $x_i > 0$ ($z_i = \ln x_i$) and symmetric interaction matrix $\Gamma = \Gamma^T$ ($\gamma_{ij} = \gamma_{ji}$):

$$\ln Y(x) = \beta_0 + \sum_{i=1}^n \beta_i \ln x_i + \frac{1}{2} \sum_{i=1}^n \sum_{j=1}^n \gamma_{ij} (\ln x_i)(\ln x_j)$$

- **Output Elasticity:** $\varepsilon_i(x) = \frac{\partial \ln Y}{\partial \ln x_i} = \beta_i + \sum_{j=1}^n \gamma_{ij} \ln x_j$ (reduces to $\beta_i$ for Cobb–Douglas when $\Gamma = 0$).
- **APP / MPP / MVP:** $\text{APP}_i = Y / x_i$, $\text{MPP}_i = \varepsilon_i \cdot (Y / x_i)$, $\text{MVP}_i = p_y \cdot \text{MPP}_i$.
- **Level-Scale Hessian Concavity Audit:** $H_{ij}(x) = \frac{Y}{x_i x_j}\left(\gamma_{ij} + \varepsilon_i \varepsilon_j - \delta_{ij}\varepsilon_i\right)$. Verify local concavity before invoking dual optimization by factoring $-H(x)$ with `faer::cholesky_in_place` (trapping `LltError::NonPositivePivot`) or `faer::lblt`.

---

## 2. Retransformation Bias & Estimator Selection Matrix

| Modeling Scenario | Recommended Estimator | Critical Rust Safeguard |
| :--- | :--- | :--- |
| Skewed $Y > 0$, $\operatorname{Var}(Y\mid x) \propto \mu^2$ | **Direct-scale Log-Link Gamma GLM** | Fisher scoring IRLS via `faer::qr_in_place` + `MemStack` on $\sqrt{W}X$ (never $X^TWX$) |
| Log-linear OLS, verified Gaussian $\varepsilon$ | Exact parametric $\exp(\hat{\eta} + \frac{1}{2}\sigma^2)$ | Propagate $\sigma^2$ finite-sample bias or use unbiased MVUE |
| Log-linear OLS, non-Gaussian homoscedastic | **Duan smearing** $\frac{1}{n}\sum \exp(\hat{e}_i)$ | Compute via shifted log-sum-exp to prevent `exp` overflow |
| Log-linear OLS, heteroscedastic $\sigma^2(x)$ | Covariate-conditioned smearing $\hat{\phi}(x)$ | Constant Duan factor biases marginal effects under heteroscedasticity |
| Bayesian log-linear with conjugate Inv-Gamma | **GIG prior / Zellner relative loss / `statrs::StudentsT` quantiles** | Log-Student-$t$ arithmetic mean $\mathbb{E}[\exp(y)]$ **diverges ($\infty$)** for all finite $n$ |

---

## 3. Sign-Split `erfcx` Stochastic Frontier Analysis (`eval_sfa_efficiency_soa`)

For composed error $\epsilon_i = v_i - s \cdot u_i$ ($s = +1$ production frontier, $s = -1$ cost frontier), $v_i \sim \mathcal{N}(0, \sigma_v^2)$, $u_i \sim \mathcal{N}^+(\mu, \sigma_u^2)$:
- $\sigma^2 = \sigma_v^2 + \sigma_u^2$, $\sigma_* = \frac{\sigma_v \sigma_u}{\sigma}$, $\mu_{i*} = \frac{\mu \sigma_v^2 - s \epsilon_i \sigma_u^2}{\sigma^2}$, and $z_i = \mu_{i*} / \sigma_*$.
- Because $\exp(-u)$ is strictly convex, $\widehat{\text{TE}}_i^{\text{BC}} = \mathbb{E}[e^{-u_i} \mid \epsilon_i] > \exp(-\widehat{u}_i^{\text{JLMS}})$ whenever $\sigma_* > 0$.
- For $z_i \le 0$ (favorable shocks, e.g., $z_i = -464$), substituting $\Phi(z) = \frac{1}{2}\exp(-\frac{1}{2}z^2)\operatorname{erfcx}(-z/\sqrt{2})$ **cancels $\exp(\frac{1}{2}\sigma_*^2 - \mu_{i*})$ identically** in $\widehat{\text{TE}}_i^{\text{BC}}$!

```rust
//! Sign-split JLMS inefficiency and Battese-Coelli technical efficiency using
//! `erfcx` (Faddeeva / `errorfunctions` or 5-term far-tail asymptotic for `u > 26`).
#![forbid(unsafe_code)]

use crate::plan_core::{PlanError, PlanErrorCode, PlanResult, Real};

#[derive(Clone, Copy, Debug)]
pub struct SfaParams {
    pub sigma_v: Real,
    pub sigma_u: Real,
    pub mu_trunc: Real,         // 0.0 for half-normal; general truncated-normal otherwise
    pub is_cost_frontier: bool, // false => s = +1 (production); true => s = -1 (cost)
}

/// Five-term asymptotic expansion for `erfcx(u)` when `u > 26.0` (< 1e-15 relative error,
/// avoiding subnormal underflow while remaining strictly positive and finite).
#[inline]
#[must_use]
pub fn erfcx_far_tail(u: Real) -> Real {
    let inv_u = 1.0 / u;
    let inv_2u2 = 0.5 * inv_u * inv_u;
    // 1 - 1/(2u^2) + 3/(2u^2)^2 - 15/(2u^2)^3 + 105/(2u^2)^4
    let poly = 1.0
        + inv_2u2 * (-1.0 + inv_2u2 * (3.0 + inv_2u2 * (-15.0 + inv_2u2 * 105.0)));
    (core::f64::consts::FRAC_2_SQRT_PI * 0.5) * inv_u * poly
}

/// Evaluates `erfcx(u)` for `u >= 0.0` via `errorfunctions::RealErrorFunctions::erfcx`
/// for moderate `u` and `erfcx_far_tail` for `u > 26.0`.
#[inline]
#[must_use]
fn erfcx_nonneg(u: Real) -> Real {
    if u > 26.0 {
        erfcx_far_tail(u)
    } else {
        // Production crate call: `errorfunctions::RealErrorFunctions::erfcx(u)` (or `xsf::erfcx(u)`).
        errorfunctions::RealErrorFunctions::erfcx(u)
    }
}

/// Evaluates JLMS `E[u_i | eps_i]` and Battese-Coelli `E[exp(-u_i) | eps_i]` across a slice
/// of composed residuals without `0/0 = NaN` underflow or `exp` overflow for any `z_i`.
///
/// # Errors
/// Returns `PlanErrorCode::DimensionMismatch` if slice lengths differ, or
/// `PlanErrorCode::NonFiniteInput` if variance parameters or residuals are invalid.
pub fn eval_sfa_efficiency_soa(
    sfa: &SfaParams,
    composed_residuals: &[Real],
    out_jlms_inefficiency: &mut [Real],
    out_bc_technical_efficiency: &mut [Real],
) -> PlanResult<()> {
    let k = composed_residuals.len();
    if out_jlms_inefficiency.len() != k || out_bc_technical_efficiency.len() != k {
        return Err(PlanError::new(
            PlanErrorCode::DimensionMismatch,
            "SFA output slice lengths must match composed_residuals",
            k as Real,
        ));
    }
    if !sfa.sigma_v.is_finite()
        || !sfa.sigma_u.is_finite()
        || !sfa.mu_trunc.is_finite()
        || sfa.sigma_v <= 0.0
        || sfa.sigma_u <= 0.0
    {
        return Err(PlanError::new(
            PlanErrorCode::NonFiniteInput,
            "SFA requires finite strictly positive sigma_v and sigma_u",
            sfa.sigma_u,
        ));
    }

    let s = if sfa.is_cost_frontier { -1.0 } else { 1.0 };
    let sv2 = sfa.sigma_v * sfa.sigma_v;
    let su2 = sfa.sigma_u * sfa.sigma_u;
    let sigma2 = sv2 + su2;
    let sigma_star = (sv2 * su2 / sigma2).sqrt();
    let inv_sqrt2 = core::f64::consts::FRAC_1_SQRT_2;
    let sqrt_2_over_pi = (2.0 * core::f64::consts::FRAC_1_PI).sqrt();

    for i in 0..k {
        let eps = composed_residuals[i];
        if !eps.is_finite() {
            return Err(PlanError::new(
                PlanErrorCode::NonFiniteInput,
                "Non-finite SFA composed residual",
                eps,
            ));
        }

        let mu_star = (sfa.mu_trunc * sv2 - s * eps * su2) / sigma2;
        let z = mu_star / sigma_star;
        let z_shift = z - sigma_star;

        // 1. Inverse Mills Ratio lambda(z) = phi(z) / Phi(z)
        let imr = if z >= 0.0 {
            let phi = (-0.5 * z * z).exp() * (sqrt_2_over_pi * 0.5);
            let cap_phi = 0.5 * libm::erfc(-z * inv_sqrt2);
            phi / cap_phi
        } else {
            // WHY: For z < 0, phi(z)/Phi(z) = sqrt(2/pi) / erfcx(-z / sqrt(2)) — never underflows!
            sqrt_2_over_pi / erfcx_nonneg(-z * inv_sqrt2)
        };
        out_jlms_inefficiency[i] = (mu_star + sigma_star * imr).max(0.0);

        // 2. Battese-Coelli TE = [Phi(z - sigma_*) / Phi(z)] * exp(0.5 * sigma_*^2 - mu_*)
        let te = if z <= 0.0 {
            // INVARIANT: z <= 0 => z_shift < 0; exp prefactor cancels identically!
            erfcx_nonneg(-z_shift * inv_sqrt2) / erfcx_nonneg(-z * inv_sqrt2)
        } else if z_shift >= 0.0 {
            // Both Phi arguments are >= 0.5 (bounded away from 0), and 0.5*s^2 - mu_* = s*(0.5*s - z) <= 0.
            let num = 0.5 * libm::erfc(-z_shift * inv_sqrt2);
            let den = 0.5 * libm::erfc(-z * inv_sqrt2);
            (num / den) * (0.5 * sigma_star * sigma_star - mu_star).exp()
        } else {
            // 0 < z < sigma_*: z_shift < 0, z > 0 => combine erfcx(num) with erfc(den) safely.
            let num_erfcx = erfcx_nonneg(-z_shift * inv_sqrt2);
            let den_erfc = libm::erfc(-z * inv_sqrt2);
            (num_erfcx / den_erfc) * (-0.5 * z * z).exp()
        };
        out_bc_technical_efficiency[i] = te.clamp(0.0, 1.0);
    }
    Ok(())
}
```
