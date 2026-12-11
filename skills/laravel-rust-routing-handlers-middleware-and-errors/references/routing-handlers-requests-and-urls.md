# Routing, Handlers, Requests & Signed URLs (`laravel-rust 0.3.0`)

## Route Registration & `resource!`

Register route files in `src/app.rs` via `.with_routing(|routing, config| ...)`:
- `routing.web(routes::web::routes)` — runs `web` middleware group (encrypted cookies, session, CSRF, `HandleInertiaRequests`).
- `routing.api(routes::api::routes)` — stateless `api` group, auto-prefixed `/api` (override with `.api_prefix("/api/v1")`).
- `routing.routes(routes::webhooks::routes)` — no group middleware, no prefix (ideal for webhooks with signature middleware).
- `routing.health("/up")` — returns `200` after boot (`503` if boot fails); runs **before** all middleware so IP probes work. To gate startup on DB reachability, run `db::query!("SELECT 1").statement().await?` in `.booted(...)`.

### Verbs, Parameters, Priority & Groups

- **Verbs:** `get` (also answers `HEAD`), `post`, `put`, `patch`, `delete`, `options`, `on(&[Method::GET, Method::POST], uri, h)`, `any(uri, h)`, `redirect(from, to)` (`302`), `permanent_redirect(from, to)` (`301`, supports `{param}` & `{*slug}`), `view(uri, name)`, `inertia(uri, component)`.
- **Parameters:** `{user}` (segment), `{*path}` (wildcard with slashes), `{year?}/{month?}` (trailing optional segments), `{post:slug}` (model lookup by column). Priority per segment: fixed > `{param}` > `{*wildcard}`. Unparseable `Params<T>` (including `#[derive(Deserialize)]` enums) returns `404` before handler execution.
- **Domain routing:** `route.domain("{account}.example.com").group(...)`. Domain params come **first** in `Params<(String, u64)>` and `route!(users::show, "acme", 42)?`. Specific hosts must be registered before wildcard domain patterns; in production, non-`APP_URL` hosts must be added to `trust_hosts`.
- **Fallback & static files:** Misses check `public/` static files first, then `route.fallback(...)` (handles `GET`/`HEAD` only; `POST` to unknown URIs returns `404` directly without hitting CSRF).
- **Form method spoofing:** `<input type="hidden" name="_method" value="DELETE">` (must appear **before** file inputs in multipart forms).
- **Head metadata:** `.with_head(Head::new().title("..."))` on routes or groups (route overrides group).

### `resource!` Macro Patterns

```rust,ignore
use laravel::auth::{Authenticate, RequireVerifiedEmail};
use laravel::routing::{Action, resource};

pub fn routes(route: &mut Router) {
    resource!(photos);                                           // All 7 CRUD actions present as pub fns
    resource!(invoices::{index, show});                          // Only listed actions
    resource!(photos).except([Action::Create, Action::Edit]);    // Exclude specific actions
    resource!(photos::comments).shallow();                       // /photos/{photo}/comments + /comments/{comment}
    resource!(profile).single();                                 // /profile, /profile/edit (no {id}, no index)

    route.middleware(Authenticate).group(|route| {
        resource!(photos)
            .middleware_for([Action::Store, Action::Update, Action::Destroy], RequireVerifiedEmail)
            .without_middleware_for::<Authenticate>([Action::Index, Action::Show]);
    });
}
```

> **Nested Resource Trap:** `resource!(admin::users)` treats `admin` as a parent resource (`/admin/{admin}/users`). For folder namespaces, import `use crate::http::handlers::admin::users;` and wrap `resource!(users)` in `route.prefix("/admin").group(...)`.

---

## Handlers & Extractor Rules

| Extractor | Purpose | Body-Consuming? |
| --- | --- | --- |
| `post: Post` | Route model binding (`404` if missing); in middleware use `request.model::<Post>("post").await?` | No |
| `Params(p): Params<T>` | Path/domain params (scalar, tuple, or `#[derive(Deserialize)]` struct — best when combined with models) | No |
| `Query(q): Query<T>` | Lenient `#[laravel::query]` query string parser (can appear anywhere) | No |
| `Authenticated(u): Authenticated<User>` / `Auth<User>` | Logged-in user (redirects guests) / auth state | No |
| `Session`, `Inject<T>`, `Section<T>`, `Inertia` | Session (`web` only), DI service, config section, Inertia state | No |
| `Valid(v): Valid<T>` / `ValidRequest<T>` / `Request` | Validated body / validated body + request / raw request | **YES — MUST BE LAST (max 1)** |

- Add `#[laravel::routing::debug_handler]` when a route fails with `"this function can't handle requests"` (typically body extractor not last, or `std::sync::MutexGuard` held across `.await`).
- **Avoid Axum's `Query`/`Form`:** They return plain text on failure and bypass Laravel error pages, JSON `422` formatting, and session old-input flashing.

---

## `Request`: Inspection, Input, Uploads & Middleware

```rust,ignore
// Path, host, method, URL manipulation
request.path();      // "/users/1"
request.url();       // "https://example.com/users/1"
request.full_url();  // "https://example.com/users/1?tab=posts"
request.origin();    // "https://example.com"
request.host();      // "example.com"
request.is_secure(); // bool (requires trust_proxies behind TLS-terminating LB)
request.ip();        // IpAddr
request.resembles("admin/*");
request.full_url_with_query([("sort", "name")]);
request.full_url_without_query(["page"]);

// Headers, route & content negotiation
request.header("user-agent");    // Option<&str>
request.bearer_token();          // Option<&str>
request.accepts(&["text/csv"]);
request.prefers(&["text/html", "text/markdown"]);
request.wants_json();            // true when JSON is preferred
request.prefetch();              // Sec-Purpose/Purpose: prefetch -> skip analytics/side effects
request.route("account");        // Option<&str>; or request.route_as::<u64>("user")? -> 404 on mismatch
request.route_is(users::show);   // None/false in global middleware (runs before routing!)
```

- **Body parsing:** Use `Valid<T>` for validated forms/JSON, `request.parse::<T>()?` for unvalidated `#[laravel::input]` structs, `request.json::<Vec<Item>>()?` for top-level JSON arrays/scalars (`400` invalid JSON / `422` schema mismatch), and `request.content()` for raw untrimmed bytes (webhook HMAC verification; returns `None` for multipart).
- **Uploads (`UploadedFile`):** Default limits are 16 MB and 20 files (`SERVER_MAX_FILE_UPLOADS` / `LimitUploads`). `content_type()` and `extension()` inspect magic bytes (`None` for plain text/CSV—use `#[validate(extensions("csv"))]`). Never trust `client_name()` / `client_content_type()`. Read small files with `.bytes().await?`, stream large ones from `.path()`, persist with `.store("avatars").disk("public").await?` or `.store_as(...)`.
- **Middleware body access:** Request bodies are lazy in middleware. Call `request.load_input().await?` before `request.parse()`. To transform fields lazily across routes without forcing body reads, use `request.transform_input(|input| { ... })` (or field-level `#[transform(lowercase)]` on structs).

---

## URL Generation & Signed URLs (`laravel::url`)

- Uses incoming request scheme/host during HTTP requests, and `APP_URL` in jobs/commands (always set `APP_URL` in production!).
- `route!(users::show, &user)?`, `route!(users::show, user = 1, tab = "posts")?` (extra named args become query params; quote non-identifiers like `"utm-source" = "newsletter"`), `route!(archive::show, 2026, None::<u8>)?`. Implement `laravel::url::RouteParam` for custom types.
- `url::to("/about")` for static paths; `url::vendor_asset("inspire", "inspire.css")` for cache-busted package assets.
- **Signed URLs (signed with `APP_KEY`; reserves `signature` & `expires` query keys):**

```rust,ignore
use laravel::http::middleware::ValidateSignature;
use laravel::url::{self, InvalidSignature};

// Generation
let url = url::signed_route(newsletter::unsubscribe, 1)?;
let temp = url::temporary_signed_route(invoices::download, 30.minutes(), 42)?;

// Enforcement (403 InvalidSignature::Expired | InvalidSignature::Incorrect)
route.get("/unsubscribe/{user}", newsletter::unsubscribe)
    .middleware(ValidateSignature::ignore(["utm_source", "utm_campaign"]));
// Or global ignore via APP_SIGNED_URL_IGNORE=utm_source,utm_campaign,fbclid
// Or manual inside handler: laravel::abort_unless(request.has_valid_signature(), 403)?;
```

> **Signed URL Security Rule:** Signatures cover **only the URL** (path + query), never the request body. Always read signed values from route params or `Query<T>` / `request.query()`, never from `Valid<T>` or `request.parse()`, and never trust query params listed in `ValidateSignature::ignore` / `APP_SIGNED_URL_IGNORE`.
