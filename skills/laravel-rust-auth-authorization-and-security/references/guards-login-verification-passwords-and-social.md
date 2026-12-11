# Guards, Login, Email Verification, Password Resets & Social OAuth (`laravel-rust 0.3.0`)

## 1. User Setup, Session Guard, Page Markers & Route Protection

Register the single session guard in `src/app.rs` via `.with_auth(|auth, _| { auth.session::<model::Users<User>>(); })`. Derive `Authenticatable` (and `MustVerifyEmail` if using email verification) on `User`, marking `password: PasswordHash` (or `Option<PasswordHash>` with social login) and `remember_token: Option<RememberToken>` with `#[serde(skip)]`. Use `#[auth(username)]` on a column to sign in by username instead of `email`.

| `#[laravel::auth::page(...)]` marker | Purpose |
| --- | --- |
| `#[laravel::auth::page(login)]` | Target for `Authenticate` guest redirects |
| `#[laravel::auth::page(home)]` | Target for `RedirectIfAuthenticated` (defaults to `/`) |
| `#[laravel::auth::page(reset_password)]` | Target for `Passwords<User>` reset links (`/reset-password/{token}?email=...`) |
| `#[laravel::auth::page(verification_notice)]` | Target for `RequireVerifiedEmail` redirects |
| `#[laravel::auth::page(verify_email)]` | Handler for signed `/verify-email/{id}/{hash}` links |

- **Extractors & middleware:** Protect routes with `Authenticate` (guests → login page or `401` JSON) and guest-only routes with `RedirectIfAuthenticated`. In handlers, extract `Authenticated<User>` (derefs to `User`), `Auth<User>` (`user()`, `check()`, `id()`, `attempt()`, `validate()`, `login()`, `logout()`, `update_password()`), or call `request.user::<User>().await?` / `request.authenticated().await?` (cached per request).

```rust,ignore
use laravel::auth::Auth;
use laravel::hash::Password;
use laravel::prelude::*;
use laravel::rate_limit::{self, Limit};
use laravel::validation::ValidRequest;

#[laravel::input]
#[validate(anyone)]
pub struct Login {
    #[transform(lowercase)] // WHY: Postgres/SQLite text comparisons are case-sensitive.
    #[validate(required, email)]
    email: String,
    #[validate(required)]
    password: Password, // Redacts Debug; rejects >72 bytes on the field before bcrypt.
    #[serde(default)]
    remember: bool,
}

pub async fn login(auth: Auth<User>, login: ValidRequest<Login>) -> laravel::Result<Redirect> {
    let limit = Limit::per_minute(5);
    let key = format!("login:{}|{}", login.email.to_lowercase(), login.request().ip());
    rate_limit::check(&key, limit).await??;

    // WHY: attempt() checks password in constant-ish time, auto-rehashes if BCRYPT_ROUNDS rose,
    // regenerates session ID, and returns a validation error on the email/username field on failure.
    if let Err(err) = auth.attempt(&login.email, &login.password).remember(login.remember).await {
        rate_limit::hit(&key, limit).await?;
        return Err(err);
    }
    rate_limit::clear(&key).await?;
    Ok(Redirect::intended(dashboard::show, ()))
}
```

- **Custom failure logic (e.g. suspended accounts):** Call `auth.validate(&email, &password).await?` (`Option<User>`), check `user.suspended_at`, then `auth.login(&user).remember(remember).await?`.
- **Logout & other devices:** `auth.logout().await?` clears session, regenerates session ID + CSRF token, and invalidates all remember cookies (pair with `inertia.clear_history()` + `config.encrypt_history(true)`). `auth.update_password(&form.password).await?` updates the bcrypt hash and refreshes the current session's password-hash fingerprint, automatically logging out all other devices.

## 2. Stateless API Authentication (`RequestGuard`)

```rust,ignore
use laravel::auth::{Authenticate, RequestGuard};
use laravel::container::singleton;
use laravel::prelude::*;
use sha2::{Digest, Sha256};

#[singleton]
pub struct ApiTokens;

impl RequestGuard for ApiTokens {
    type User = User;
    async fn user(&self, request: &Request) -> laravel::Result<Option<User>> {
        let Some(token) = request.bearer_token() else { return Ok(None); };
        // WHY: Store SHA-256 hash of API tokens so a DB leak never exposes live credentials.
        let hash = hex::encode(Sha256::digest(token));
        User::first_where(User::api_token.eq(hash)).await
    }
}

// Route protection (works on `api` group without sessions; session methods like login/logout error there):
// route.middleware(Authenticate::via::<ApiTokens>()).group(|r| { r.get("/me", users::me); });
```

## 3. Email Verification (`MustVerifyEmail` & `EmailVerification<User>`)

Requires `#[derive(MustVerifyEmail)]` on `User` (`email` + `email_verified_at: Option<Timestamp>`) and `impl From<&User> for laravel::mail::Address`. Mount 3 routes behind `Authenticate`: `GET /verify-email` (`verification_notice`), `POST /verify-email` (throttled `bucket("verification-resend")`), and `GET /verify-email/{id}/{hash}` (`verify_email`, throttled `bucket("verification-verify")`).

```rust,ignore
use laravel::auth::{Authenticate, EmailVerification, InvalidVerificationLink, RequireVerifiedEmail};
use laravel::prelude::*;
use laravel::url::InvalidSignature;

// Send on sign-up or resend (queues VerificationEmail signed for 60 min; no-op if already verified):
verification.send_link(&user).await?;

// Verify handler:
#[laravel::auth::page(verify_email)]
pub async fn verify(verification: EmailVerification<User>) -> laravel::Result<Redirect> {
    if let Err(err) = verification.verify().await {
        if err.is::<InvalidSignature>() || err.is::<InvalidVerificationLink>() {
            return Ok(redirect!(notice).with("status", "Verification link expired or invalid."));
        }
        return Err(err);
    }
    Ok(Redirect::intended(dashboard::show, ()).with("status", "Your email is verified."))
}
// Protect routes: route.middleware(Authenticate).middleware(RequireVerifiedEmail).group(...)
```

- **Email changes:** Clear `email_verified_at: None` in the same `update!(user { email: &form.email, email_verified_at: None })` and call `verification.send_link(&user).await?` (old links invalidate immediately because they hash the old email). Custom mailable: build link with `verification.url(&user)?` (check `user.has_verified_email()` first).

## 4. Password Resets (`Passwords<User>`)

Tokens live in the default **cache** store (use `database`/`redis` across multiple servers), are single-use for 60 minutes, throttled to 1 send per 60s, and emails are queued via `mail::to(&user).queue(...)` (which encrypts queued mail—never put raw reset tokens in plain queued jobs).

```rust,ignore
use laravel::auth::Passwords;
use laravel::prelude::*;

// 1. Send link (silent no-op if email doesn't exist; always return the same status message):
passwords.send_reset_link(&form.email).await?;
// Or custom mailable: passwords.send_reset_link_with(&form.email, async |user, token| { .. }).await?;

// 2. Optional pre-check on GET /reset-password/{token} without consuming token:
if passwords.validate(&email, &token).await?.is_none() { /* render expired page */ }

// 3. Reset (invalidates all sessions/remember cookies; does NOT auto-login unless you call auth.login(&user)):
let user = passwords.reset(&form.email, &form.token, &form.password).await?;
```

## 5. Social Login (`laravel::auth::social`)

Built-in providers: `Provider::GOOGLE`, `Provider::GITHUB` (supports `GITHUB_URL` for GHE), `Provider::MICROSOFT` (`MICROSOFT_TENANT`: `common`/`organizations`/`consumers`/<tenant-id>; **must** add `xms_edov` optional claim in Entra for work/school email verification). Default callback: `/auth/{provider}/callback` (override via `{PROVIDER}_REDIRECT_URI`). Register routes in `web` + `RedirectIfAuthenticated`.

```rust,ignore
use laravel::auth::social::{self, Provider};
use laravel::model::{create, update};

pub async fn redirect(Params(provider): Params<Provider>) -> laravel::Result<Redirect> {
    social::redirect(provider) // Or social::provider(Provider::GITHUB).scopes(["repo"]).with([..]).redirect()
}

pub async fn callback(Params(provider): Params<Provider>, auth: Auth<User>) -> laravel::Result<Redirect> {
    let profile = match social::user(provider).await {
        Ok(p) => p,
        Err(social::Error::Denied) => return Ok(redirect!(login::show)),
        Err(e) => return Err(e.into()), // InvalidState -> 403, Provider -> 502
    };
    // Optional Google Workspace org restriction (never rely solely on `hd` query param!):
    // laravel::abort_if(profile.provider == Provider::GOOGLE && profile.raw["hd"] != "example.com", 403)?;

    // WHY: Always look up by (provider, provider_id) first—emails can change at the provider.
    let user = if let Some(u) = User::first_where(
        User::provider.eq(&profile.provider) & User::provider_id.eq(&profile.id)
    ).await? {
        u
    } else {
        // WHY: Only link by verified_email()—unverified emails allow account takeover!
        let Some(email) = profile.verified_email().map(str::to_lowercase) else {
            return Ok(redirect!(login::show).with("status", "Unverified email."));
        };
        if let Some(mut existing) = User::first_where(User::email.eq(&email)).await? {
            // WHY: Clear password on unverified local accounts to prevent pre-hijacking.
            if existing.email_verified_at.is_none() {
                update!(existing { password: None, email_verified_at: laravel::now() }).await?;
            }
            if existing.provider.is_none() {
                update!(existing { provider: &profile.provider, provider_id: &profile.id }).await?;
            }
            existing
        } else {
            create!(User {
                name: profile.name.as_deref().unwrap_or(&email),
                email: &email,
                email_verified_at: laravel::now(),
                provider: &profile.provider,
                provider_id: &profile.id,
            }).await?
        }
    };
    auth.login(&user).remember(true).await?;
    Ok(Redirect::intended(dashboard::show, ()))
}
```

- **Custom OAuth 2.0 providers:** Implement `social::Driver` (`authorize_url`, `token_url`, `scopes`, `user(&self, tokens: &Tokens<'_>)` using `tokens.user_info(...)` for OIDC, `tokens.id_token()`, or `laravel::http::client`) and register in `src/app.rs` with `app.social().extend("gitlab", |config| ..)` (reads `GITLAB_CLIENT_ID`/`GITLAB_CLIENT_SECRET`). Laravel handles state, PKCE, and token exchange automatically.
- **Testing:** Use `app.get(...).acting_as(&user)` (bypasses `RequestGuard`), `assert_authenticated_as(&user)`, `assert_guest`, `with_cookies_from(&response)`, `mail::fake()` for `VerificationEmail` / `ResetPasswordEmail`, and `social::fake().with(Provider::GOOGLE, social::User::fake("id").verified_email("...").raw(json!({..})))` or `.denied(...)`.
