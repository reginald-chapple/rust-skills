---
name: laravel-rust-auth-authorization-and-security
description: Guides authentication (`Authenticatable`, session guard, `RequestGuard`, `Auth<User>`, `Authenticated<User>`, `#[laravel::auth::page(...)]`), login throttling, `MustVerifyEmail` / `EmailVerification<User>`, `Passwords<User>` resets, `laravel::auth::social` OAuth 2.0 login/custom `Driver`s, compile-time `#[policy]` authorization (`Access`, `before`, `Authorizable`, `#[validate(authorize(...))]`), `laravel::crypt` / `Encrypted<T>` key rotation, and `laravel::hash` (`Password`, `PasswordHash`, bcrypt) on the `laravel-rust 0.3.0` beta baseline (Rust Edition 2024). Use when implementing auth flows, policies, social login, encryption, or hashing in a `laravel-rust` application.
---

# Laravel for Rust (`0.3.0`): Authentication, Authorization & Security

Distilled from the official **`laravel-rust 0.3.0`** documentation (`authentication.md`, `authorization.md`, `verification.md`, `passwords.md`, `social-login.md`, `encryption.md`, `hashing.md`) and starter skill (`auth-and-authorization/SKILL.md`).

> **Version Pin & Drift Guard:** Grounded in **`laravel-rust 0.3.0`** (commit `d1b762b2`, Rust Edition 2024 / MSRV 1.99). `laravel-rust` is a `0.x` beta crate whose APIs may evolve between minor releases—run `cargo pkgid laravel-rust` first and verify against the installed crate's bundled `docs/` if your app's `0.x` minor version differs.

> **Scope Distinction:** For `#[model]` definitions, fill structs, and relationships, use `laravel-rust-models-relationships-and-search`. For standalone Rust auth/Argon2id/Passkeys/OAuth2 or PASETO/JWT/Casbin without `laravel-rust`, use `rust-authn-sessions-passkeys-and-oauth2` or `rust-tokens-paseto-biscuit-jwt-and-authz`.

## Core Engineering Rules

1. **Use One Session Guard + `RequestGuard` for Stateless APIs & Protect Secrets at Compile Time:**
   - Register a single session guard (`auth.session::<model::Users<User>>()`) in `src/app.rs` and model roles (e.g. `is_admin`) on `User` checked in policies rather than adding extra session guards. Implement `RequestGuard` on a `#[singleton]` with `Authenticate::via::<ApiTokens>()` for stateless bearer/API-key routes (storing only a SHA-256 hash of each API token).
   - Use `laravel::hash::Password` on forms (redacts `Debug`, enforces bcrypt's 72-byte limit as a field validation error) and mark `PasswordHash`, `RememberToken`, and `Encrypted<T>` with `#[serde(skip)]` (enforced at compile time). Normalize login/signup emails with `#[transform(lowercase)]` for PostgreSQL/SQLite case sensitivity.
2. **Throttle Auth Endpoints, Invalidate Other Sessions on Password Changes & Clear Inertia History on Logout:**
   - Rate-limit login failures (`rate_limit::check` / `hit` / `clear` on `login:{email}|{ip}`), password resets, and verification resend/verify routes (using separate `Throttle::per_minute(6).bucket(...)` buckets).
   - Call `auth.update_password(&form.password).await?` for password changes and "log out other devices"—Laravel stores a signed password-hash fingerprint in sessions/remember cookies, automatically logging out other devices when the hash changes. On `auth.logout().await?`, call `inertia.clear_history()` with `config.encrypt_history(true)`.
3. **Prevent Account Takeover in Social Login, Verification & Password Resets:**
   - In OAuth callbacks (`social::user(provider)`), look up users by `(provider, provider_id)` **first**, never by email alone. Only link existing accounts using `profile.verified_email()` (enable `xms_edov` optional claim on Microsoft Entra work/school accounts), and **clear `password: None`** before linking an unverified local account.
   - Keep `Passwords<User>` reset tokens in a shared cache store (`database`/`redis`) and queue reset mail via `mail::to(&user).queue(...)` (which encrypts queued mail). Return identical status messages whether or not an email exists.
4. **Enforce Compile-Time `#[policy]` Authorization on Every Protected Action (No String Gates):**
   - `laravel-rust 0.3.0` uses compile-time `#[policy]` structs for both record-scoped (`PostPolicy::update`) and recordless/global (`AdminPolicy::view_dashboard`) abilities—there is no string-based `Gate::define`. Keep non-ability helpers in a separate `impl` block without `#[policy]`.
   - Use `user.authorize(PostPolicy::update, &post).await?`, `#[validate(authorize(PostPolicy::update, route("post")))]` on `#[laravel::input]` structs, `Access::deny_as_not_found()` (`404`) for cross-tenant hiding, and `Option<&User>` only on abilities that explicitly allow guests.
5. **Rotate `APP_KEY` Safely via `APP_PREVIOUS_KEYS` & Re-Encrypt `Encrypted<T>` Columns Before Retiring Keys:**
   - Choose `APP_CIPHER` (`AES-256-CBC` default, `AES-128-CBC`, `AES-128-GCM`, `AES-256-GCM`) before generating `APP_KEY`—changing ciphers later breaks decryption even with `APP_PREVIOUS_KEYS`.
   - To rotate `APP_KEY`, copy the old key into `APP_PREVIOUS_KEYS`, run `laravel key:generate --force`, and re-encrypt `Encrypted<T>` database columns where `val.uses_previous_key()` before removing the old key. Store a separate indexed one-way hash column when you need to query by a secret.

## Verification Commands

```sh
cargo pkgid laravel-rust
cargo clippy --workspace --all-targets -- -D warnings
cargo test
```

## Reference Guides

- **[Guards, Login, Email Verification, Password Resets & Social OAuth](./references/guards-login-verification-passwords-and-social.md)** — `Authenticatable`, `#[laravel::auth::page(...)]`, throttled login, `RequestGuard`, `MustVerifyEmail` / `EmailVerification`, `Passwords<User>`, and `laravel::auth::social` (built-in + custom `Driver` + `social::fake()`).
- **[Policies, `Access` Responses, Encryption & Password Hashing](./references/policies-gates-encryption-and-hashing.md)** — `#[policy]` / `Access` / `before` / async checks / `Authorizable` / form & frontend sharing, `laravel::crypt` / `Encrypted<T>` key rotation, and `laravel::hash` (`Password`, `PasswordHash`, bcrypt rehash).
