# Middleware, Sessions, Cookies, CSRF & Rate Limiting (`laravel-rust 0.3.0`)

## Writing & Registering Middleware (`#[middleware]`)

```rust,ignore
use laravel::auth::Auth;
use laravel::http::{Next, Request, Response, middleware};

// Extractors go BEFORE `request`; route-supplied parameters (must be Clone) go AFTER `next`.
#[middleware]
pub async fn ensure_role(
    auth: Auth<User>,
    request: Request,
    next: Next,
    role: Role,
) -> laravel::Result<Response> {
    let user = auth.user().await?;
    laravel::abort_unless(user.is_some_and(|u| u.role == role), 403)?;

    Ok(next.run(request).await)
}
// Usage: route.delete("/posts/{post}", posts::destroy).middleware(ensure_role(Role::Admin));
```

- **Grouping:** Bundle reusable stacks with `MiddlewareGroup::new().with(A).with(B)` or tuples `.middleware((Authenticate, RequireVerifiedEmail))`.
- **Excluding:** `.without_middleware::<PreventRequestForgery>()` or `.without_middleware::<ensure_token_is_valid>()` on routes or route groups. Cannot exclude global middleware—modify those in `src/app.rs`.
- **Tower interop:** Wrap any Tower layer with `laravel::http::layer`: `middleware.append(layer(CompressionLayer::new()))` (remove via `middleware.remove::<CompressionLayer>()`).

### Default Middleware Stack & `src/app.rs` Customization

| Order | Middleware | Scope | Behavior / Customization |
| --- | --- | --- | --- |
| 0 | Trusted Proxies | Pre-global | `middleware.trust_proxies(["10.0.0.0/8"])` (or `"*"` for single proxy; auto on Laravel Cloud). **Never** use `"*"` behind multi-hop CDN+LB |
| 1 | `SecurityHeaders` | Global | Adds `X-Frame-Options: SAMEORIGIN` & `X-Content-Type-Options: nosniff` (preserves handler-set values). Move to `web`/`api` if one route needs `without_middleware::<SecurityHeaders>()` |
| 2 | `TrustHosts` | Global | Production-only (`400` for non-`APP_URL` hosts); customize via `middleware.trust_hosts(["example.com", "*.example.com"])` (replaces default!) |
| 3 | `HandleCors` | Global | Configured in `src/config/cors.rs` (`#[config::section] fn cors() -> Cors`); default allows any origin on `api/*` |
| 4 | `SpoofMethods` | Global | Rewrites `POST` with `_method` hidden field before routing |
| 5 | `TrimStrings` | Global | Trims strings except passwords; `middleware.replace(TrimStrings::except(["secret"]))` |
| 6 | `ConvertEmptyStringsToNull` | Global | Turns `""` into `null`; remove via `middleware.remove::<ConvertEmptyStringsToNull>()` |
| 7 | `EncryptCookies` | `web` | Encrypts/signs outgoing cookies and decrypts incoming (`middleware.replace(EncryptCookies::except(["theme"]))`) |
| 8 | `StartSession` | `web` | Loads session before handler and saves **after handler returns, before body streams** |
| 9 | `PreventRequestForgery` | `web` | CSRF protection on non-`GET`/`HEAD`/`OPTIONS` |

### Limits & Cache Headers

| Middleware | Default | Usage |
| --- | --- | --- |
| `LimitBody` | 2 MB (JSON key budget = 10× limit; `SERVER_MAX_INPUT_VARS` = 1,000) | `LimitBody::megabytes(10)`, `::bytes(n)`, `::none()` (`413` on exceed) |
| `LimitUploads` | 16 MB (`SERVER_MAX_FILE_UPLOADS` = 20 files) | `LimitUploads::megabytes(500)`, `::bytes(n)`, `::none()` (`413` on exceed) |
| `Timeout` | 30 seconds (`503` on exceed; stops once handler returns—streams continue) | `Timeout::after(2.minutes())`, `Timeout::none()` |
| `CacheHeaders` | None (`GET`/`HEAD` 2xx only) | `CacheHeaders::new().public().max_age(5.minutes()).etag()` (**Never** use `.public()` on `web` routes that set session cookies!) |

---

## Sessions (`Session`) & Cookies (`Cookie`)

### Session Drivers & Security Rules

- **Drivers (`SESSION_DRIVER`):** `database` (default in new apps; migration via `laravel::session::table!()`; GC lottery `2/100`), `redis` (requires `redis` Cargo feature; separate Redis DB from cache), `file`, `cookie` (4 KB browser limit including flashed errors/old input; **cannot revoke logged-out cookies server-side**), `memory` (default in tests).
- **Config:** `SESSION_LIFETIME` (default `120` min), `SESSION_ENCRYPT=true` (encrypts server-side payloads too), `SESSION_COOKIE`, `SESSION_DOMAIN`, `SESSION_SECURE_COOKIE`, `SESSION_SAME_SITE` (`lax`), `SESSION_EXPIRE_ON_CLOSE`.
- **API (`web` routes only—taking `Session` on `api` routes fails with 500; use `request.session()` if optional):**
  - `session.get::<T>("settings.theme")` (dot notation), `has` (non-null), `exists` (even if null), `pull`, `all`.
  - `session.put("settings.theme", "dark")`, `flash("status", "Saved!")`, `now("status", "...")` (current request only), `reflash()`, `keep(["status"])`, `forget("k")`, `flush()` (preserves CSRF token).
  - **Session fixation:** Call `session.regenerate()?` on custom login and `session.invalidate()?` on logout (both rotate CSRF token).
- **Custom store:** Implement `laravel::session::SessionStore` (`read`, `write` respecting `Write::Existing`, `destroy`, optional `collect_garbage`/`destroy_others`) and register via `app.sessions().extend("memcached", ...)`.

### Cookies (`with_cookie` / `without_cookie`)

- Read decrypted value on `web` routes via `request.cookie("theme") -> Option<String>` (tampered cookies return `None`).
- Attach to any `IntoResponse`: `.with_cookie(("theme", "dark"))` (session cookie) or `Cookie::new("theme", "dark").max_age(30.days())` / `.forever()` (400 days) / `.expires(...)` / `.path(...)` / `.domain(...)` / `.secure(true)` / `.http_only(false)` / `.same_site(SameSite::None)`.
- Delete with `.without_cookie("tour")` (pass a `Cookie` with matching `.path()`/`.domain()` if originally customized).
- **JS-readable cookies:** Must **both** exclude from `EncryptCookies::except(["theme"])` **and** set `.http_only(false)`. Never exclude sensitive cookies; cookies set by global middleware bypass `EncryptCookies`.

---

## CSRF Protection (`PreventRequestForgery`)

- Runs in `web` group on all methods except `GET`, `HEAD`, `OPTIONS` (keep those side-effect free!).
- **2-step check:** (1) Allows same-origin `Sec-Fetch-Site` over HTTPS; (2) otherwise validates session CSRF token (`403` + `X-CSRF-Error: token-mismatch` on failure).
- **Sending tokens:** Forms use `{{ csrf_field() }}` (`_token`); Axios/Inertia read `XSRF-TOKEN` cookie → `X-XSRF-TOKEN` header automatically; `fetch` reads `<meta name="csrf-token" content="{{ csrf_token() }}">` fresh on each request → `X-CSRF-TOKEN` header.
- **Exemptions & Subdomains:** Prefer putting webhooks in `api.rs` or `.routes(...)`. In `web.rs`, use `.without_middleware::<PreventRequestForgery>()` or `middleware.replace(PreventRequestForgery::new().except(["stripe/*"]))`. For cross-subdomain forms, use `PreventRequestForgery::new().allow_same_site()`.

---

## Rate Limiting (`Throttle` & `laravel::rate_limit`)

Backed by your default cache store (use `database` or `redis` in production, never `memory`). Uses a **token bucket** algorithm (emits `X-RateLimit-Limit`, `X-RateLimit-Remaining`, and `429` `TooManyAttempts` + `Retry-After`).

```rust,ignore
use laravel::auth::Authenticate;
use laravel::http::middleware::Throttle;
use laravel::rate_limit::{self, Limit};

// WHY: Place Throttle AFTER Authenticate::via so API requests key by user ID, not IP.
route.get("/api/me", users::me)
    .middleware(Authenticate::via::<ApiTokens>())
    .middleware(Throttle::per_minute(60).bucket("api-me").and(Limit::per_day(5_000)));

// Global counter across all clients (always name a bucket)
route.post("/signups", signups::store)
    .middleware(Throttle::per_minute(1_000).bucket("signups").global());

// Dynamic per-team/plan limit inside #[middleware]:
// Throttle::per_minute(plan_limit).by(format!("team:{}", team.id)).handle(request, next).await

// Programmatic rate limiting (note `??`: outer Result = cache err, inner Result = TooManyAttempts -> 429)
rate_limit::attempt(&format!("messages:{}", user.id), Limit::per_minute(5)).await??;

// Count only failed logins: check() -> attempt auth -> hit() on Err -> clear() on Ok
rate_limit::check(&key, limit).await??;
```

- **In Queued Jobs:** Propagating `TooManyAttempts` via `??` releases the job back onto the queue until capacity returns. Configure `#[job(retry_for = 1.hours())]` instead of fixed `tries`.
- **Testing:** Each test has an isolated cache. Use `app.travel(2.minutes())`, `.with_ip([203, 0, 113, 7])`, `.acting_as(&user)`, and `.assert_status(429).assert_error::<TooManyAttempts>()`.
