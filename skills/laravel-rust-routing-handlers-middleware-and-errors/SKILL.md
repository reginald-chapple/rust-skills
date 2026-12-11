---
name: laravel-rust-routing-handlers-middleware-and-errors
description: Guides HTTP routing, handlers, extractors, requests, signed URLs, middleware, sessions, cookies, CSRF, rate limiting, responses, streaming, and error handling in Laravel for Rust (`laravel-rust 0.3.0` beta, Rust Edition 2024 / MSRV 1.99): `Router` (`web`/`api`/`routes`, `resource!`, `{param}`/`{*wild}`/`{opt?}`), handler-identified `route!`/`redirect!`, body-last `Request`/`Valid<T>` ordering + `#[debug_handler]`, `#[middleware]` + `without_middleware` + `LimitBody`/`LimitUploads`/`Timeout`/`Throttle`, `Session`/`EncryptCookies`/`PreventRequestForgery`, `Created`/`NoContent`/`File`/`Download`/`Streamed`/`JsonStream`/`EventStream`, and `#[derive(Status)]` + `with_errors`. Use when building HTTP routes, middleware, streaming endpoints, or error pipelines in Laravel for Rust.
---

# Laravel for Rust (`0.3.0`) Routing, Handlers, Middleware & Errors

Distilled from the official **`laravel-rust 0.3.0` (commit `d1b762b2`, Rust Edition 2024 / MSRV 1.99)** documentation (`routing.md`, `handlers.md`, `middleware.md`, `requests.md`, `responses.md`, `urls.md`, `session.md`, `cookies.md`, `csrf.md`, `errors.md`, `rate-limiting.md`).

> **Version Pin & Drift Guard:** Grounded in **`laravel-rust 0.3.0`** (beta, commit `d1b762b2`, Rust Edition 2024 / MSRV 1.99). Because pre-1.0 `0.x` releases may change APIs and configuration, run `cargo pkgid laravel-rust` and inspect the installed crate's bundled `docs/` whenever the app's `0.x` minor version differs.

> **Scope Distinction:** For app bootstrap, `src/app.rs` wiring, `#[derive(Section)]`, DI container (`Inject<T>`), task-local context, and packages, use `laravel-rust-architecture-container-and-lifecycle`. For `#[laravel::input]` validation rules, `Valid<T>`/`ValidRequest<T>`, `#[laravel::query]`, `Sometimes<T>`, and custom `ValidationRule`s, use `laravel-rust-validation-and-input`.

## Core Engineering Rules

1. **Identify Routes by Handler, Enforce Body-Last Extractors & Prefer Laravel Extractors:**
   - Register routes in `src/routes/web.rs` (stateful: cookies/session/CSRF/Inertia), `api.rs` (stateless `/api` prefix), or `.routes(...)` (custom middleware, e.g., webhooks), and link via `route!(posts::show, &post)?` / `redirect!(posts::show, &post)`—never hardcode route URIs.
   - Place body-consuming extractors (`Valid<T>`, `ValidRequest<T>`, `Request`) **last** in handler arguments (only one per handler); use `#[laravel::routing::debug_handler]` when a route fails to compile. Always prefer Laravel's `Valid<T>` and `Query<T>` over Axum's `Form`/`Query` so error rendering and session flashing work.
2. **Respect Middleware Ordering & Global-vs-Group Boundaries:**
   - Middleware execute as: Trusted Proxies → Global (`SecurityHeaders`, `TrustHosts`, `HandleCors`, `SpoofMethods`, `TrimStrings`, `ConvertEmptyStringsToNull`) → `web`/`api` group (`EncryptCookies`, `StartSession`, `PreventRequestForgery`) → Route Group → Route.
   - Global middleware run **before** routing and session start: `request.current_route()` is `None`, `Session`/`Auth` aren't ready, cookies set there aren't encrypted, and `without_middleware` cannot skip them (use `middleware.replace(...)` / `middleware.remove::<T>()` in `src/app.rs`).
3. **Harden Proxies, Hosts, Signed URLs, Uploads & CSRF Explicitly:**
   - Configure `trust_proxies` behind load balancers/CDNs (never `"*"` across multi-hop proxies) so `request.ip()`, `is_secure()`, and HTTPS `ValidateSignature` work. For `ValidateSignature`, read signed values **only** from route params or `Query<T>`, never from the body.
   - Never trust `UploadedFile::client_name()` / `client_content_type()` or pass raw user paths into `File::new(...)`. Use `content_type()` / `extension()` (magic-byte sniffed) or `extensions("csv")` rules, and `LimitUploads` / `LimitBody` / `Timeout` per route.
4. **Use Token-Bucket `Throttle` & Server-Side Sessions Safely:**
   - Attach `Throttle::per_minute(...)` **after** `Authenticate::via::<ApiTokens>()` so authenticated API users are keyed by user ID instead of IP. Use `database` or `redis` for sessions and cache in production (never `cookie` sessions for large payloads or revocable logouts, and never `memory` across nodes).
   - Call `session.regenerate()?` on custom login and `session.invalidate()?` on logout; make all session edits **before** returning `Streamed`, `JsonStream`, or `EventStream`.
5. **Separate Expected `4xx` Outcomes from `5xx` Failures & Redact Production Errors:**
   - Derive `#[derive(Debug, thiserror::Error, Status)]` with `#[status(409)]` on domain errors; attach developer-only context via `.context(...)` / `.with_context(...)` (logged and shown on debug pages, never leaked in production responses).
   - Return `laravel::abort_with(status, msg)` only for intentional client-visible `5xx` messages; use `laravel::report(err)` to log-and-continue; exclude sensitive fields with `errors.dont_flash([...])`; assert error types directly in tests via `assert_error::<T>()` and `assert_reported::<T>()`.

## Verification Commands

```sh
cargo pkgid laravel-rust
laravel route:list -v
cargo test
cargo clippy --workspace --all-targets -- -D warnings
```

## Reference Guides

- **[Routing, Handlers, Requests & Signed URLs](./references/routing-handlers-requests-and-urls.md)** — `Router` methods, `{param}`/`{*wild}`/`{opt?}`, `resource!` (`shallow`/`single`/`except`/`middleware_for`), domain routing, `Params<T>`, `Request` input/uploads/negotiation/middleware `load_input`, and `route!` / `ValidateSignature`.
- **[Middleware, Sessions, Cookies, CSRF & Rate Limiting](./references/middleware-sessions-cookies-csrf-and-rate-limits.md)** — `#[middleware]` + parameters, default stack customization, `trust_proxies`/`trust_hosts`/`SecurityHeaders`, `LimitBody`/`LimitUploads`/`Timeout`/`CacheHeaders`/Tower layers, `Session`/`SessionStore`, `EncryptCookies`, `PreventRequestForgery`, and `Throttle`/`rate_limit::*`.
- **[Responses, Streaming & Error Handling](./references/responses-and-error-handling.md)** — `Json`/`Created`/`NoContent`/`Redirect`/`File`/`Download`, `Streamed`/`JsonStream`/`EventStream` (SSE + `</stream>`), `#[derive(Status)]`, `abort!`/`or_abort`/`invalid!`, `with_errors` (`report`/`render`/`respond`/`dont_flash`), and error test assertions.
