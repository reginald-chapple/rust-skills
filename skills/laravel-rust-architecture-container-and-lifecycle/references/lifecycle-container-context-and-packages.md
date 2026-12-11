# Request Lifecycle, Service Container, Task-Local Context & Packages (`laravel-rust 0.3.0`)

## Application Startup & Request Lifecycle

### 4-Phase Startup + Boot Sequence (`Application::configure().run()`)

1. **Configuration:** Loads `.env` and OS environment variables. Every package's `ServiceProvider::config` sets defaults, then application `#[config::section]` / `with_config` runs so app settings always override packages.
2. **Providers Register:** Every package's `ServiceProvider::register(&self, app: &mut Registrar)` registers services, routes, middleware, views, commands, and migrations (can inspect final `app.config()`).
3. **Application Registers:** Laravel discovers `#[singleton]`, `#[bind]`, listeners, and commands, then runs `src/app.rs` callbacks (`with_services`, `with_routing`, `with_middleware`, `with_errors`, etc.) **after** all providers.
4. **Validation & Boot:** Invalid env vars, conflicting routes, or missing scheduled commands halt startup. Then every provider's `async fn boot(&self, app: &Container)` runs, followed by `src/app.rs` `.booted(async |app| ...)`. Services remain **lazy** unless explicitly resolved in `boot` / `booted`.

### Per-Request Kernel Pipeline

```text
Incoming HTTP Request
  └─> HTTP Kernel: strips spoofed X-Forwarded-* (unless trusted proxy), assigns Request ID + task-local Context
        └─> Global Middleware (runs BEFORE routing: trusted hosts, CORS, trim strings, form method spoofing)
              └─> Router match ──(miss)──> static file in public/ ──(miss)──> fallback route or 404
                    └─> Route Group Middleware (`web`: encrypted cookies, session, CSRF, HandleInertiaRequests; `api`: empty by default)
                          └─> Route-specific Middleware (e.g. Authenticate)
                                └─> Handler (errors/panics rendered to HTTP Response BEFORE unwinding middleware)
                                      └─> Middleware unwind in reverse -> Kernel logs status + duration
```

---

## Service Container (`Inject<T>`, `#[singleton]`, `#[bind]`)

### Choosing a Registration Strategy

| Need | Attribute (Preferred) | `src/app.rs` (`with_services`) | Semantics |
| --- | --- | --- | --- |
| Shared client / config-backed service | `#[singleton]` | `app.singleton(async \|app\| ...)` | Lazy on first resolve; one `Arc<T>` shared across all requests |
| Pre-built static value | — | `app.instance(Pricing::new(0.07))` | Eager value; injected as `Inject<Pricing>` |
| Per-request / context-dependent service | `#[bind]` | `app.bind(async \|app\| ...)` | Runs factory on every resolution inside the caller's request context |
| Swappable trait interface | `#[singleton(as = dyn Trait)]` / `#[bind(as = dyn Trait)]` | `app.singleton_as(...)` / `app.bind_as(...)` / `app.instance_as(...)` | Resolves via `Inject<dyn Trait>`; attribute registers **both** concrete `T` and `dyn Trait` sharing one instance |
| Stateless domain logic | Plain `pub async fn` in `src/actions/` | Do **not** register in container | Avoid empty singleton structs; call `laravel::resolve::<T>().await?` directly if needed |

### Concrete Services, Dependencies & Trait Contracts

```rust,ignore
// src/services/stripe.rs
use laravel::config::Section;
use laravel::container::singleton;

#[singleton]
async fn stripe(config: Section<StripeConfig>) -> laravel::Result<Stripe> {
    // WHY: Register `Stripe`, never `Arc<Stripe>` — the container wraps singletons in Arc internally.
    Ok(Stripe::new(&config.key))
}

// Dependent service: store dependencies as `Arc<T>` fields
pub struct Checkout {
    stripe: std::sync::Arc<Stripe>,
    orders: std::sync::atomic::AtomicU64, // WHY: Singletons are shared (&self); use atomics/Mutex for mutable state.
}

// Trait contract: requires `async-trait` for dyn dispatch
use async_trait::async_trait;

#[async_trait]
pub trait Geocoder: Send + Sync {
    async fn locate(&self, address: &str) -> laravel::Result<Coordinates>;
}

#[singleton(as = dyn Geocoder)]
async fn mapbox(config: Section<MapboxConfig>) -> laravel::Result<Mapbox> {
    Ok(Mapbox::new(&config.token))
}
```

- **Resolving:** Handlers, `#[middleware]`, jobs, listeners, and commands take `Inject<Stripe>` or `Inject<dyn Geocoder>`. Outside argument-injected functions (e.g., actions, scheduled tasks), call `let stripe = laravel::resolve::<Stripe>().await?;`.
- **Fail-fast at boot:** Resolve critical services inside `.booted(async |app| { app.resolve::<Stripe>().await?; Ok(()) })` in `src/app.rs` so startup fails immediately instead of on the first request.
- **Replacing & Testing:** Re-registering the same type in `src/app.rs` overrides any package provider's binding. In tests, swap concrete services or use `swap_as` for trait contracts.
- **Sync `Mutex` Across `.await` Trap:** Holding `std::sync::MutexGuard` across `.await` triggers a cryptic `"this function can't handle requests"` error on the route. Add `#[laravel::routing::debug_handler]` to expose the non-`Send` lock; drop it before `.await` or switch to `tokio::sync::Mutex`.

---

## Task-Local Context (`laravel::context`), `#[laravel::once]` & `laravel::task::spawn`

Every HTTP request, console command, queued job, queued listener, scheduled task, and `#[laravel::test]` with `app: Application` runs inside a Tokio task-local context.

```rust,ignore
use laravel::context;
use laravel::http::{Next, middleware};
use laravel::prelude::*;

#[middleware]
pub async fn identify_tenant(request: Request, next: Next) -> Response {
    let tenant = request.host().split('.').next().unwrap_or_default().to_owned();
    context::add("tenant", tenant);          // Included in all log lines & carried to dispatched queued jobs
    context::add_hidden("plan", "pro");      // Omitted from logs; read via context::get_hidden::<String>("plan")

    next.run(request).await
}
```

- **Context API:** `context::add(k, v)`, `context::get::<T>(k) -> Option<T>`, `context::has(k)`, `context::forget(k)`, plus `add_hidden` / `get_hidden` / `forget_hidden`. Cleared automatically when the request ends.
- **Per-Request Memoization (`#[laravel::once]`):** Runs once per request even under concurrent callers; caches errors as well as `Ok` values. Return types must be `Clone` (wrap large values in `Arc<T>`). Keyed functions require owned `Hash` arguments (`id: i64`, `slug: String`, never `&str`). Inline form: `laravel::once_for(id, async |id| User::find(id).await).await` (closures cannot capture variables—pass inputs as the key).
- **CRITICAL — Never Use Bare `tokio::spawn` for Laravel Helpers:** Tokio task-locals do not cross `tokio::spawn`, causing a runtime panic in `laravel::config()`, `laravel::url::to()`, etc. Always spawn with `laravel::task::spawn(async { ... })`, which propagates both the context (including `once` cache and log keys) and tracing span.

---

## Package Development & `ServiceProvider`

Packages are standard Rust library crates depending on `laravel-rust` with `default-features = false` (enable only `database`, `inertia`, or `minijinja` if the package uses them; put `minijinja` in `[dev-dependencies]` for view tests so apps aren't forced to compile it).

```rust,ignore
use laravel::config::{Config, Env};
use laravel::container::{Container, Registrar};
use laravel::foundation::ServiceProvider;

pub struct InspireServiceProvider;

impl ServiceProvider for InspireServiceProvider {
    fn config(&self, config: &mut Config, env: &Env) {
        // WHY: Auto-discovery is automatic for the app crate, but packages opt in explicitly.
        config.discover(env!("CARGO_CRATE_NAME"), env);
    }

    fn register(&self, app: &mut Registrar) {
        app.discover(env!("CARGO_CRATE_NAME")); // Discovers #[singleton], #[bind], #[command], #[listener]
        app.views().namespace("inspire", laravel::embed!("resources/views")); // view("inspire::quote", ...)
        app.routing().assets("inspire", laravel::embed!("public"));           // /vendor/inspire/<path>?id=<hash>
        app.migrations().add(migrations());                                   // Pair with build.rs rerun-if-changed
    }

    async fn boot(&self, app: &Container) -> laravel::Result<()> {
        let _quotes = app.resolve::<Quotes>().await?; // Startup check; returning Err aborts boot
        Ok(())
    }
}
```

- **Registrar builders:** `routing()`, `middleware()`, `views()`, `events()`, `commands()`, `schedule()`, `ticks()`, `errors()`, `logging()`, `head()`, `migrations()`, plus driver hooks `sessions()`, `cache()`, `mail()`, `queue()`, `features()`. Packages **cannot** register auth guards (`with_auth` is app-only).
- **Consuming app installation:** `cargo add example-package`, then `.with_providers(|p| { p.add(example_package::InspireServiceProvider); })` in `src/app.rs`. App callbacks always run after all providers, so apps can mutate `config.section_mut::<T>()`, call `web.remove::<PkgMiddleware>()`, override `resources/views/vendor/<ns>/` or `public/vendor/<ns>/`, or replace services/errors.
- **Testing packages:** Build an isolated test app in `tests/package.rs` (or `tests/common/mod.rs`) with `Application::configure().for_testing(env!("CARGO_MANIFEST_DIR")).with_providers(...)` and pass it to `#[laravel::test(app = create)]`. Verify boot checks with `.create().boot().await.expect_err(...)`.
