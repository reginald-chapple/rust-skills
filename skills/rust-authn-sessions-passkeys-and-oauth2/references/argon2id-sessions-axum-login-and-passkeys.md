# Argon2id Timing-Safe Password Auth, `tower-sessions` / `axum-login` & `webauthn-rs` Passkeys

Distilled from **Palmieri's *Password Auth in Rust, From Scratch***, **IETF RFC 7617**, **`tower-sessions` (`0.14`)**, **`axum-login` (`0.18`)**, **`webauthn-rs` (`0.5`/`0.6`)**, and **`axum-quickstart`**.

## 1. Timing-Safe Argon2id Verification on `spawn_blocking` (Palmieri + OWASP 2026)

### Three Subtle Bugs That Break Naive Rust Password Handlers

1. **Async executor starvation:** `Argon2id` (`19 MiB`, `t=2`) deliberately burns `10–25 ms` of CPU. Running it directly inside an `async fn` blocks the Tokio worker thread, spiking p99 latency across unrelated requests!
2. **`'static` borrow trap on `PasswordHash<'a>`:** `PasswordHash::new(&phc_str)` borrows `&'a str`, which cannot cross `tokio::task::spawn_blocking(move || ...)` (`'static`). Move the **owned `SecretString` PHC** into the closure and parse `PasswordHash::new(phc.expose_secret())` *inside* the blocking thread!
3. **1 ms vs. 15 ms User-Enumeration Timing Oracle:** Returning `Err(401)` immediately when `SELECT password_hash FROM users WHERE username = $1` returns `None` leaks whether an account exists! Always substitute a precomputed dummy Argon2id PHC with identical `m_cost`/`t_cost`/`p_cost` parameters and verify unconditionally before checking `user_id.is_some()`:

```rust,ignore
use argon2::{Algorithm, Argon2, Params, PasswordHash, PasswordVerifier, Version};
use secrecy::{ExposeSecret, SecretString};
use uuid::Uuid;

/// Pre-computed dummy PHC matching production OWASP Argon2id cost (`m=19456,t=2,p=1`)!
const DUMMY_ARGON2ID_PHC: &str =
    "$argon2id$v=19$m=19456,t=2,p=1$gZiV/M1gPc22ElAH/Jh1Hw$CWOrkoo7oJBQ/iyh7uJ0LO2aLEfrHwTWllSAxT0zRno";

pub async fn verify_user_credentials(
    stored: Option<(Uuid, SecretString)>,
    candidate_password: SecretString,
) -> Result<Uuid, AuthFailure> {
    let (found_user_id, expected_phc) = match stored {
        Some((uid, phc)) => (Some(uid), phc),
        None => (None, SecretString::from(DUMMY_ARGON2ID_PHC)),
    };

    let current_span = tracing::Span::current();
    let hash_matched = tokio::task::spawn_blocking(move || {
        current_span.in_scope(|| {
            let parsed = PasswordHash::new(expected_phc.expose_secret())
                .map_err(|_| AuthFailure::InternalPhcCorruption)?;
            Ok::<bool, AuthFailure>(
                Argon2::default()
                    .verify_password(candidate_password.expose_secret().as_bytes(), &parsed)
                    .is_ok(),
            )
        })
    })
    .await
    .map_err(|_| AuthFailure::BlockingPoolPanicked)??;

    // BOTH `hash_matched` AND `found_user_id` must succeed after spending full Argon2id CPU work!
    match (found_user_id, hash_matched) {
        (Some(uid), true) => Ok(uid),
        _ => Err(AuthFailure::InvalidCredentials),
    }
}
```

---

## 2. Verifiable PHC Parameter-Upgrade Detector & RFC 7617 `username:password` Parser

When OWASP raises recommended Argon2id parameters, detect stale `$argon2id$v=19$m=...,t=...,p=...$` hashes **immediately after a successful login** and re-hash the already-verified password in the background. And per **RFC 7617 §2**, passwords in HTTP `Basic` credentials frequently contain `':'`—always split on the **first** colon (`split_once(':')`), while rejecting control characters and colons inside `user-id`:

```rust
//! Argon2id PHC cost-upgrade inspector and RFC 7617 UTF-8 `user-id:password` credential splitter.

/// Target Argon2id work-factor policy (OWASP 2026 floor: `19 MiB`, `t >= 2`, `p = 1`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Argon2idPolicy {
    /// Minimum memory cost in kibibytes (`>= 19_456`).
    pub min_m_cost_kib: u32,
    /// Minimum iteration count (`>= 2`).
    pub min_t_cost: u32,
}

impl Default for Argon2idPolicy {
    fn default() -> Self {
        Self {
            min_m_cost_kib: 19_456,
            min_t_cost: 2,
        }
    }
}

/// Returns `true` when `stored_phc` uses a legacy algorithm, older Argon2 version (`v < 19`),
/// or cost parameters below `policy` and should be transparently upgraded on login.
///
/// # Examples
///
/// ```
/// # use tier5_authn_oauth_demo::{Argon2idPolicy, phc_needs_rehash};
/// let policy = Argon2idPolicy::default();
/// assert!(!phc_needs_rehash("$argon2id$v=19$m=19456,t=2,p=1$c2FsdA$aGFzaA", policy));
/// // Legacy 15_000 KiB hash from 2021 (`m < 19_456`) triggers transparent upgrade on login:
/// assert!(phc_needs_rehash("$argon2id$v=19$m=15000,t=2,p=1$c2FsdA$aGFzaA", policy));
/// // Non-Argon2id (`argon2i` / `bcrypt`) triggers upgrade:
/// assert!(phc_needs_rehash("$argon2i$v=19$m=65536,t=3,p=1$c2FsdA$aGFzaA", policy));
/// ```
#[must_use]
pub fn phc_needs_rehash(stored_phc: &str, policy: Argon2idPolicy) -> bool {
    let mut parts = stored_phc.split('$');
    // Leading `$` yields `""`, then `<alg>`, `v=<ver>`, `m=..,t=..,p=..`:
    if parts.next() != Some("") || parts.next() != Some("argon2id") {
        return true;
    }
    if parts.next() != Some("v=19") {
        return true;
    }
    let Some(params_seg) = parts.next() else {
        return true;
    };
    let mut m_cost = None;
    let mut t_cost = None;
    for kv in params_seg.split(',') {
        if let Some(val) = kv.strip_prefix("m=") {
            m_cost = val.parse::<u32>().ok();
        } else if let Some(val) = kv.strip_prefix("t=") {
            t_cost = val.parse::<u32>().ok();
        }
    }
    match (m_cost, t_cost) {
        (Some(m), Some(t)) => m < policy.min_m_cost_kib || t < policy.min_t_cost,
        _ => true,
    }
}

/// Splits decoded UTF-8 RFC 7617 Basic credentials into `(user_id, password_slice)` safely.
///
/// Preserves embedded `':'` characters inside the password (`RFC 7617 §2`) and rejects CTL bytes.
///
/// # Errors
///
/// Returns `Err` if `':'` is missing, `user_id` is empty, or control characters (`0x00..=0x1F`, `0x7F`) appear.
///
/// # Examples
///
/// ```
/// # use tier5_authn_oauth_demo::split_rfc7617_user_pass;
/// assert_eq!(
///     split_rfc7617_user_pass("alice:p@ss:with:colons!"),
///     Ok(("alice", "p@ss:with:colons!"))
/// );
/// assert!(split_rfc7617_user_pass("missing_colon").is_err());
/// assert!(split_rfc7617_user_pass("bad\x00user:secret").is_err());
/// ```
pub fn split_rfc7617_user_pass(decoded_utf8: &str) -> Result<(&str, &str), &'static str> {
    if decoded_utf8.chars().any(char::is_control) {
        return Err("RFC 7617 forbids control characters in Basic credentials");
    }
    let Some((user_id, password)) = decoded_utf8.split_once(':') else {
        return Err("RFC 7617 credentials require 'user-id:password' delimiter");
    };
    if user_id.is_empty() {
        return Err("RFC 7617 user-id must not be empty");
    }
    Ok((user_id, password))
}
```

---

## 3. Stateful Sessions (`tower-sessions` + `axum-login`) & FIDO2 Passkeys (`webauthn-rs`)

### Mandatory `tower-sessions` (`0.14`) + `axum-login` (`0.18`) Security Checklist

1. **Cookie Hardening:** Configure `SessionManagerLayer::new(redis_or_pg_store).with_name("__Host-sid").with_path("/").with_secure(true).with_http_only(true).with_same_site(SameSite::Lax).with_expiry(Expiry::OnInactivity(time::Duration::hours(8)))`.
2. **Session Fixation Prevention:** Inside your login handler (`auth_session.login(&user).await?` in `axum-login`, or manual `Session` login), ensure **`session.cycle_id().await?`** rotates the session ID before binding the authenticated principal (`axum-login` calls `cycle_id` inside `AuthSession::login` automatically!).
3. **Instant Global Logout (`AuthUser::session_auth_hash`):** Never return `&[]` in production (unlike the minimal README toy)! Return `self.password_phc.as_bytes()` or `&self.security_stamp_hmac`: `axum-login` compares a constant-time MAC of `session_auth_hash()` on every request and destroys the session the instant the user changes their password or rotates their security stamp!

### Two-Phase WebAuthn Passkey Ceremony (`webauthn-rs` + Redis `GETDEL` + PostgreSQL)

- **`POST /webauthn/register/start` & `POST /webauthn/auth/start`:**
  - Call `webauthn.start_passkey_registration(...)` / `webauthn.start_passkey_authentication(&stored_passkeys)`.
  - Serialize server-only challenge state (`PasskeyRegistration` / `PasskeyAuthentication`) into Redis under a random `ceremony_id` with **`EX 300`** (5-minute TTL), never sending server state to the browser!
- **`POST /webauthn/register/finish` & `POST /webauthn/auth/finish`:**
  - Atomically fetch-and-erase challenge state from Redis via **`GETDEL`** (prevents concurrent replay races!).
  - Call `webauthn.finish_passkey_registration(&reg, &state)` / `webauthn.finish_passkey_authentication(&auth, &state)`.
  - On authentication success, check `auth_result.needs_update()` and persist updated credential counter (`passkey.update_credential(&auth_result)`) inside a PostgreSQL transaction before issuing the session!
