# `PASETO v4`, `Biscuit` Capability Attenuation & Hardened `JWT` Verification

Distilled from **`rusty_paseto`**, **`paseto-auth`**, **Eclipse `biscuit-rust`**, **IETF RFC 9700 (`§2.3`) / RFC 6750**, **Awesome Rust Security Guide (`CRY-2`)**, and hardened remediation of **Shuttle's JWT Guide**.

## 1. Stateless Security Token Selection Matrix

| Criterion | **`PASETO v4` (`rusty_paseto`)** | **Eclipse `Biscuit` (`biscuit-auth`)** | **Hardened `JWT` (`jsonwebtoken >= 10.3`)** |
| :--- | :--- | :--- | :--- |
| **Primary Use Case** | First-party API tokens, inter-service auth, encrypted stateless cookies (`v4.local`) | Call-chain microservice delegation, fine-grained attenuated worker capabilities | External OAuth 2.0 / OIDC IdP interop (`Auth0`, `Keycloak`, `Entra`, `Google`) |
| **Algorithm Safety** | **Fixed by version (`v4.local` / `v4.public`)** — zero `alg` header footguns! | **Fixed Ed25519 block-chain signatures** | Caller **must** pin `Validation::new(Algorithm::EdDSA)` (never trust wire `alg`!) |
| **Payload Confidentiality** | **`v4.local` encrypts**; `v4.public` is cleartext-signed | Cleartext Datalog facts + symbol table | JWS is **cleartext base64url** (never store secrets/PII in claims!) |
| **Offline Attenuation** | No (requires re-issuance by auth server) | **Yes!** Any holder can append restrictive Datalog `check if ...` blocks offline | No |

---

## 2. `rusty_paseto` (`V4`), `biscuit-auth` Attenuation & Hardened `axum 0.8` JWT Extractor

### Type-Driven `PASETO v4.public` (`Ed25519`) with `Footer` & `ImplicitAssertion` (`rusty_paseto`)

```rust,ignore
use rusty_paseto::prelude::*;

// Auth Service ONLY holds the 64-byte Ed25519 keypair; Resource Servers hold ONLY the 32-byte public key!
pub fn mint_v4_public_token(
    secret_keypair_bytes: &[u8; 64],
    user_id: &str,
    audience_service: &str,
    tenant_implicit_aad: &str,
) -> Result<String, GenericBuilderError> {
    let key = PasetoAsymmetricPrivateKey::<V4, Public>::from(secret_keypair_bytes.as_slice());
    // Default `PasetoBuilder` automatically includes a 1-hour `exp`, `iat`, and `nbf`!
    PasetoBuilder::<V4, Public>::default()
        .set_claim(IssuerClaim::from("https://auth.internal.example"))
        .set_claim(AudienceClaim::from(audience_service))
        .set_claim(SubjectClaim::from(user_id))
        .set_footer(Footer::from("kid:ed25519-2026-q4"))
        // `ImplicitAssertion` binds `tenant_id` cryptographically WITHOUT even putting it on the wire!
        .set_implicit_assertion(ImplicitAssertion::from(tenant_implicit_aad))
        .build(&key)
}
```

### Offline Microservice Attenuation with `biscuit-auth`

```rust,ignore
use biscuit_auth::{Biscuit, KeyPair, macros::{authorizer, biscuit, block}};

// 1. Gateway verifies root Biscuit with `root_public_key`, then attenuates it BEFORE calling `orders-worker`:
pub fn attenuate_to_single_order_read(raw_token: &[u8], root_pub: biscuit_auth::PublicKey) -> Result<Vec<u8>, biscuit_auth::error::Token> {
    let token = Biscuit::from(raw_token, root_pub)?;
    let attenuated = token.append(block!(
        r#"check if resource("/orders/ord-99"), operation("read");"#
    ))?;
    attenuated.to_vec()
}

// 2. `orders-worker` loads ambient request facts + default-deny policy into Datalog `authorizer!`:
pub fn authorize_order_read(token: &Biscuit, path: &str, op: &str) -> Result<usize, biscuit_auth::error::Token> {
    let mut authz = authorizer!(
        r#"
        resource({path});
        operation({op});
        allow if right({path}, {op});
        "#
    )
    .limits(biscuit_auth::AuthorizerLimits { max_time: std::time::Duration::from_millis(2), ..Default::default() })
    .build(token)?;
    authz.authorize() // Default-deny if no `allow if` matches OR if ANY attenuated `check if` block fails!
}
```

### Five Mandatory Fixes Over Naive `jsonwebtoken` Tutorials (`axum 0.8` Native `FromRequestParts`)

Never ship `Validation::default()` or return `400 Bad Request` on invalid tokens:
1. Require **`jsonwebtoken >= 10.3.0`** (`RUSTSEC-2026-0068`).
2. Pin a single asymmetric algorithm (`Validation::new(Algorithm::EdDSA)`), set `validate_exp = true`, `leeway = 30`, **`set_issuer`**, **`set_audience`** (`RFC 9700 §2.3`!), and `set_required_spec_claims(&["exp", "iss", "aud", "sub"])`.
3. Use `axum 0.8`'s native `async fn from_request_parts` (no `#[async_trait]`) and emit **`401 Unauthorized` + `WWW-Authenticate: Bearer error="invalid_token"`** (`RFC 6750 §3.1`).

---

## 3. Verifiable Wire-Prefix, Audience-Restriction & Clock-Skew Token Claims Guard

Regardless of whether claims arrive via `PASETO`, `JWT`, or token introspection, enforce strict **wire-header purpose pinning**, **RFC 9700 §2.3 audience restriction**, **`nbf`/`exp` bounded clock-skew leeway**, and **maximum token lifetime caps** (rejecting accidentally minted 10-year access tokens!):

```rust
//! Strictly pinned token header guard and RFC 9700 §2.3 / RFC 9068 claim validator.

/// Validated standard security-token claims (`RFC 9068` / `PASETO` reserved claims).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StandardTokenClaims<'a> {
    /// Token issuer (`iss`).
    pub iss: &'a str,
    /// Subject identifier (`sub`).
    pub sub: &'a str,
    /// Intended resource-server audiences (`aud`).
    pub aud: &'a [&'a str],
    /// Issued-at Unix timestamp in seconds (`iat`).
    pub iat_unix: u64,
    /// Not-before Unix timestamp in seconds (`nbf`).
    pub nbf_unix: u64,
    /// Expiration Unix timestamp in seconds (`exp`).
    pub exp_unix: u64,
}

/// Verifier policy enforcing issuer, RFC 9700 §2.3 audience restriction, skew leeway, and max TTL.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TokenValidationPolicy<'a> {
    /// Exact trusted issuer URI.
    pub expected_issuer: &'a str,
    /// Exact identifier of THIS resource server (`RFC 9700 §2.3` audience restriction).
    pub this_resource_audience: &'a str,
    /// Maximum tolerated NTP clock skew in seconds (typically `30`s).
    pub clock_skew_leeway_secs: u64,
    /// Hard ceiling on access-token lifetime (`exp - iat`, typically `900..=3600`s).
    pub max_ttl_secs: u64,
}

/// Verifies a `v4.public.` PASETO wire prefix (blocking `v4.local` / `v2` / JWT confusion)
/// before invoking `Ed25519` signature verification.
///
/// # Errors
///
/// Rejects oversized bearer headers (`> 4096` bytes, `SVC-4`) or non-`v4.public.` prefixes.
///
/// # Examples
///
/// ```
/// # use tier5_tokens_authz_demo::extract_paseto_v4_public_wire;
/// assert_eq!(
///     extract_paseto_v4_public_wire("Bearer v4.public.payload_b64url"),
///     Ok("v4.public.payload_b64url")
/// );
/// // Rejects `alg: none` JWTs or symmetric `v4.local.` tokens presented to a `v4.public.` endpoint:
/// assert!(extract_paseto_v4_public_wire("Bearer eyJhbGciOiJub25lIn0.e30.").is_err());
/// assert!(extract_paseto_v4_public_wire("Bearer v4.local.ciphertext").is_err());
/// ```
pub fn extract_paseto_v4_public_wire(auth_header: &str) -> Result<&str, &'static str> {
    if auth_header.len() > 4096 {
        return Err("authorization header exceeds 4 KiB DoS ceiling");
    }
    let Some(token) = auth_header.strip_prefix("Bearer ") else {
        return Err("missing 'Bearer ' authorization scheme");
    };
    if !token.starts_with("v4.public.") {
        return Err("token purpose/version mismatch: expected 'v4.public.'");
    }
    Ok(token)
}

/// Enforces `iss`, `sub`, RFC 9700 §2.3 `aud`, `nbf`, `exp` (with bounded skew), and `max_ttl_secs`.
///
/// # Errors
///
/// Returns a diagnostic static rejection string (log internally; return generic `401` + `WWW-Authenticate`!).
///
/// # Examples
///
/// ```
/// # use tier5_tokens_authz_demo::{StandardTokenClaims, TokenValidationPolicy, validate_token_claims};
/// let policy = TokenValidationPolicy {
///     expected_issuer: "https://auth.example.com",
///     this_resource_audience: "orders-api",
///     clock_skew_leeway_secs: 30,
///     max_ttl_secs: 900,
/// };
/// let claims = StandardTokenClaims {
///     iss: "https://auth.example.com",
///     sub: "usr_42",
///     aud: &["orders-api"],
///     iat_unix: 1_000,
///     nbf_unix: 1_000,
///     exp_unix: 1_600,
/// };
/// assert_eq!(validate_token_claims(&claims, &policy, 1_200), Ok(()));
/// // Token minted for `billing-api` replayed against `orders-api` is rejected (RFC 9700 §2.3!):
/// let wrong_aud = StandardTokenClaims { aud: &["billing-api"], ..claims.clone() };
/// assert_eq!(validate_token_claims(&wrong_aud, &policy, 1_200), Err("token audience mismatch"));
/// // Expired beyond 30s clock-skew leeway is rejected:
/// assert_eq!(validate_token_claims(&claims, &policy, 1_631), Err("token expired"));
/// ```
pub fn validate_token_claims(
    claims: &StandardTokenClaims<'_>,
    policy: &TokenValidationPolicy<'_>,
    now_unix: u64,
) -> Result<(), &'static str> {
    if claims.sub.is_empty() {
        return Err("token subject must not be empty");
    }
    if claims.iss != policy.expected_issuer {
        return Err("token issuer mismatch");
    }
    if !claims.aud.contains(&policy.this_resource_audience) {
        return Err("token audience mismatch");
    }
    if claims.exp_unix <= claims.iat_unix {
        return Err("token exp must exceed iat");
    }
    if claims.exp_unix.saturating_sub(claims.iat_unix) > policy.max_ttl_secs {
        return Err("token TTL exceeds maximum permitted lifetime");
    }
    if now_unix.saturating_add(policy.clock_skew_leeway_secs) < claims.nbf_unix {
        return Err("token not yet valid (nbf)");
    }
    if now_unix >= claims.exp_unix.saturating_add(policy.clock_skew_leeway_secs) {
        return Err("token expired");
    }
    Ok(())
}
```
