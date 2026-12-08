---
name: rust-authn-sessions-passkeys-and-oauth2
description: Guides authentication, session management, FIDO2/WebAuthn Passkeys, and OAuth 2.0 Security BCP (RFC 9700 / BCP 240) in Rust 2024: Argon2id PHC password hashing offloaded via `spawn_blocking` with dummy-hash timing-oracle defense and transparent parameter upgrades; `tower-sessions` + `axum-login` stateful cookies (`cycle_id` fixation defense, `session_auth_hash` instant invalidation, `__Host-` `HttpOnly`/`Secure`/`SameSite`); `webauthn-rs` single-use `GETDEL` challenge ceremonies and signature-counter replay protection; and RFC 9700 / RFC 8252 / RFC 7617 OAuth 2.0 flows (mandatory PKCE `S256`, exact redirect-URI matching, `iss` mix-up defense, refresh-token rotation, banning Implicit & ROPC grants). Use when implementing login, passwords, sessions, passkeys, or OAuth2/OIDC in Rust.
---

# Rust Authentication: Argon2id, Sessions, Passkeys & OAuth 2.0 (`RFC 9700`)

Distilled from **Palmieri's *Password Auth in Rust, From Scratch***, **`tower-sessions` (`0.14`)**, **`axum-login` (`0.18`)**, **`webauthn-rs` (`0.5`/`0.6`)**, **IETF RFC 9700 (OAuth 2.0 Security BCP 240, Jan 2025)**, **RFC 8252**, **RFC 7617**, and **OWASP `CheatSheetSeries`**.

> **Scope Distinction:** For stateless bearer token formats (`PASETO v4`, `Biscuit`, hardened `JWT`) and `casbin-rs` RBAC/ABAC policy engines, use `rust-tokens-paseto-biscuit-jwt-and-authz`. For low-level zeroization, CSPRNG, and `rustls`, use `rust-secure-coding-supply-chain-and-hardening`.

## Core Engineering Rules

1. **Hash Passwords with Argon2id PHC on `spawn_blocking` & Defeat User-Enumeration Timing:**
   - Use **`argon2 >= 0.6` (`Algorithm::Argon2id`, `Version::V0x13`, OWASP floor `m_cost >= 19_456` KiB, `t_cost >= 2`, `p_cost = 1`)** stored in self-describing **PHC format** (`$argon2id$v=19$m=19456,t=2,p=1$<salt>$<hash>`).
   - Offload `verify_password` to `spawn_blocking` (moving owned `SecretString` PHC into the `'static` closure and propagating `tracing::Span::current()`), **always verifying against a pre-computed dummy Argon2id PHC string when the username does not exist** so `unknown user` and `wrong password` take identical ~10–25 ms wall time! Re-hash transparently on login when stored PHC `m_cost`/`t_cost` trails current policy.
2. **Rotate Session IDs on Login (`cycle_id`) & Bind `session_auth_hash` (`tower-sessions` + `axum-login`):**
   - Call **`session.cycle_id().await?`** on every login and privilege change to prevent Session Fixation.
   - Return the user's PHC password hash (or monotonic `security_stamp` bytes) from `AuthUser::session_auth_hash(&self)` so password resets or `"sign out all devices"` invalidate active cookies immediately. Set `__Host-` prefix, `Secure = true`, `HttpOnly = true`, `SameSite::Lax`, and bounded inactivity expiry.
3. **Consume WebAuthn Passkey Challenges Atomically (`GETDEL`) & Persist Counters in ACID Storage:**
   - Never trust client-returned WebAuthn challenge state! Store `PasskeyRegistration` / `PasskeyAuthentication` server-side (e.g., Redis 300s TTL), fetch-and-delete atomically via **`GETDEL`** in `finish_*` so challenges are strictly single-use, and persist `Passkey` credentials + updated signature counters atomically in PostgreSQL (`webauthn-rs`).
4. **Enforce IETF RFC 9700 (BCP 240) OAuth 2.0 Rules Without Exception:**
   - **Require PKCE `S256`** (`RFC 7636`) for **all** Authorization Code clients (public *and* confidential!) and block PKCE downgrade attacks (`RFC 9700 §2.1.1`, `§4.8`).
   - **Never implement or enable** the Implicit Grant (`response_type=token`) or Resource Owner Password Credentials Grant (`grant_type=password`, **`MUST NOT` in RFC 9700 §2.4**).
   - Compare `redirect_uri` via **exact string equality** (allowing dynamic port *only* on `http://127.0.0.1` / `http://[::1]` native loopback per `RFC 8252 §7.3`), validate authorization-response `iss` (`RFC 9207` mix-up defense), and rotate public-client refresh tokens with replay-family revocation (`RFC 9700 §2.2.2`).
5. **Parse HTTP `Basic` Auth as UTF-8 (`RFC 7617`) into Redacted `SecretString`:**
   - Split decoded `username:password` with `split_once(':')` (passwords may contain `':'`!), wrap the password immediately in `SecretString`, and return `401` + `WWW-Authenticate: Basic realm="..."` on failure.

## Verification Commands

```sh
CARGO_BUILD_WARNINGS=deny cargo test --workspace --all-targets --all-features
CARGO_BUILD_WARNINGS=deny cargo clippy --workspace --all-targets -- -D warnings -D clippy::unwrap_used
```

## Reference Guides

- **[Argon2id Timing-Safe Password Auth, `tower-sessions` / `axum-login` & `webauthn-rs` Passkeys](./references/argon2id-sessions-axum-login-and-passkeys.md)** — Dummy-hash timing defense, `spawn_blocking` `'static` PHC verification & parameter upgrade detection, RFC 7617 Basic parser, `cycle_id` + `session_auth_hash`, and single-use `webauthn-rs` Passkey flows.
- **[OAuth 2.0 Security BCP (`RFC 9700` / `RFC 8252`): PKCE `S256`, Exact Redirects & Refresh Rotation](./references/oauth2-rfc9700-pkce-redirect-and-refresh-rotation.md)** — RFC 9700 threat matrix, PKCE `S256` & downgrade guard, RFC 8252 loopback-aware exact redirect validator, `iss` mix-up guard, and refresh-token family replay revocation.
