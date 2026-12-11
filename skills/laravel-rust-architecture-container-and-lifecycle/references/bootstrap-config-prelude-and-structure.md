# Bootstrap, Configuration, Prelude & Directory Structure (`laravel-rust 0.3.0`)

## Toolchain, CLI & Build Hygiene

| Setting / Command | Exact `laravel-rust 0.3.0` Convention | Why It Matters |
| --- | --- | --- |
| Rust & Edition | Rust `1.99+` (MSRV 1.99), Rust Edition 2024 | Required by `laravel-rust 0.3.0` macros and async closures (`async \|app\|`) |
| Crate library name | `[lib] name = "app"` in `Cargo.toml` | Integration tests in `tests/` and framework macros import `app::*`; only rename `[package] name` |
| Local dev runner | `laravel dev` (or `npm run dev:server` / `dev:queue` / `dev:vite`) | Runs web server (`127.0.0.1:8000`), queue worker, and Vite Plus with hot reload |
| Console commands | `laravel route:list`, `laravel migrate`, `laravel list` (or `cargo run -- <cmd>`) | `src/main.rs` calls `app::configure().run()`, dispatching CLI args or serving HTTP |
| Shared Cargo cache | `.cargo/config.toml`: `build-dir = "{cargo-cache-home}/build/laravel-rust"` | Reuses compiled deps across apps/worktrees; **use `cargo clean --workspace`** so you don't wipe the shared cache! |
| Fast dev links | `[profile.dev] debug = "line-tables-only"` + `[profile.dev.package."*"] debug = false` | Keeps panic backtraces for app code while shrinking link times and disk usage |
| Optional Cargo features | `database-postgres` (default), `database-sqlite`, `database-mysql`, `redis`, `sqs`, `s3`, `ses`, `reverb`, `opentelemetry` | Check `Cargo.toml` before using an optional driver; remove unused features to cut build time |

---

## Directory Structure & Where Code Lives

```text
├── Cargo.toml                  # [package] name can change; keep [lib] name = "app"
├── build.rs                    # println!("cargo::rerun-if-changed=database/migrations")
├── .env / .env.example         # Never commit .env; process-manager env overrides .env
├── database/migrations/        # Forward-only migrations; database/seeders/ for seeders
├── resources/js/pages/         # Inertia React/TS pages + resources/views/app.html
├── public/ & storage/          # public/build/ (Vite), storage/app/public -> /storage, storage/app/private
├── tests/                      # Each file is a separate crate importing pub modules from `app::*`
└── src/
    ├── main.rs                 # fn main() -> ExitCode { app::configure().run() }
    ├── lib.rs                  # Declares all modules (`pub mod` for anything tests need)
    ├── app.rs                  # Central Application::configure() wiring
    ├── testing.rs              # for_testing() + test env overrides + refresh_database()
    ├── config/                 # database.rs, cors.rs, services.rs (#[config::section] / #[derive(Section)])
    ├── routes/                 # web.rs (stateful), api.rs (/api stateless), channels.rs
    ├── http/handlers/          # Resource CRUD modules (index/create/store/show/edit/update/destroy)
    ├── http/middleware/        # HandleInertiaRequests + custom #[middleware]
    ├── models/                 # Model struct + its enums + #[policy] + factory in one file
    ├── actions/                # Plain `pub async fn` reusable multi-step domain operations
    ├── services/               # Container services (#[singleton] / #[bind]) & API clients
    ├── jobs/, workflows/, mail/, notifications.rs, events/, listeners/, console/, features.rs, support/
```

> **Module Discovery Trap:** Laravel discovers `#[config::section]`, `#[derive(Section)]`, `#[singleton]`, `#[bind]`, `#[command]`, `#[listener]`, jobs, and feature flags across declared modules automatically—no registration in `src/app.rs` is needed. However, if you forget `mod foo;` in `src/lib.rs` or `mod.rs`, Rust skips the file silently and nothing in it registers.

### Thin Resource Handlers & Plain Action Functions

Prefer standard 7 CRUD actions per resource module; extract sub-resources instead of custom verbs (e.g., publishing a post → `src/http/handlers/published_posts.rs` with `store` / `destroy`). Extract multi-step reusable logic into plain `pub async fn` functions in `src/actions/` (not empty service structs):

```rust,ignore
// src/actions/posts.rs
use laravel::model::update;
use laravel::prelude::*;

use crate::events::PostPublished;
use crate::models::Post;

pub async fn publish(mut post: Post) -> laravel::Result<Post> {
    update!(post { published_at: laravel::now() }).await?;
    PostPublished { post_id: post.id }.dispatch().await?;

    Ok(post)
}
```

---

## Configuration: `.env`, Framework Sections & Custom Sections

### Environment Rules & Production Guards

- `APP_ENV` defaults to `production` when unset. In `production`, destructive commands (`migrate`) require confirmation and Laravel only answers requests for `APP_URL` and its subdomains. Tests always run as `testing`.
- `APP_DEBUG` must be `false` in production—when `true`, server errors render full error chains, causes, route, and request details.
- `.env` quoting: double quotes for spaces and `${OTHER_VAR}` interpolation; single quotes for literal `$` (e.g., passwords like `'postgres://app:s3cr$t@127.0.0.1/app'`).
- `APP_BASE_PATH` **must** be set in the process manager (or use systemd `WorkingDirectory=` / container `WORKDIR`)—setting it inside `.env` does not work because `.env` is loaded from the starting directory. Build paths with `laravel::config().app.storage_path(...)` and `.public_path(...)`.

```rust,ignore
use laravel::config::app::Environment;

let env = &laravel::config().app.env;
if env.is_local() || matches!(env, Environment::Staging) {
    // ...
}
```

### Extending a Framework Config Section (`#[config::section]`)

Add a file under `src/config/` and declare `mod <name>;` in `src/config/mod.rs`:

```rust,ignore
// src/config/database.rs
use laravel::config::database::{ConnectionConfig, Database};
use laravel::config::{self, Env};

#[config::section]
fn database(env: &Env) -> Database {
    let mut database = Database::from_env(env);
    // WHY: env.get returns Option<T>; env.require fails startup with a full list of missing/invalid vars.
    let url: String = env.get("REPORTING_DATABASE_URL").unwrap_or_default();
    database.add_connection("reporting", ConnectionConfig::new(url));

    database
}
```

### Defining Your Own Typed Section (`#[derive(Clone, Section)]`)

```rust,ignore
// src/config/services.rs
use laravel::config::Section;
use laravel::time::ExactDuration;

#[derive(Clone, Section)]
pub struct Stripe {
    #[env("STRIPE_KEY", required)]
    pub key: String,

    #[env("STRIPE_ACCOUNT")]
    pub account: Option<String>,

    #[env("STRIPE_TIMEOUT", seconds, default = 10)]
    pub timeout: ExactDuration,

    #[env("STRIPE_ADMIN_ROLES", separator = ",")]
    pub admin_roles: Vec<String>,
}
```

`#[env("NAME", ...)]` options: `required` (fails boot if missing), `default = ..`, `seconds` / `minutes` (parses integer into `ExactDuration`), `separator = ","` (splits into `Vec<String>`).

### Reading Configuration & Testing Overrides

| Context | How to Read |
| --- | --- |
| Handler / `#[singleton]` / `#[bind]` | Extractor argument `stripe: Section<Stripe>` (works for framework sections too: `Section<App>`) |
| Jobs, commands, actions, middleware | `laravel::config().app.name` or `laravel::config().section::<Stripe>()` |
| `ServiceProvider::register` | `app.config()` (runs before `laravel::config()` context is live) |
| Per-test override | `app::testing::configure().with_env("SESSION_LIFETIME", "5").create()` via `#[laravel::test(app = custom_fn)]` |

---

## The Prelude (`use laravel::prelude::*`)

Import `use laravel::prelude::*;` in handlers and route files. It intentionally **excludes** `laravel::Result` and `laravel::Error` so Rust's `std::result::Result` is not shadowed—always write `laravel::Result<T>` and `laravel::Error`.

- **Types & Macros:** `Request`, `Response`, `Redirect`, `Json`, `Query`, `StatusCode`, `Router`, `Params`, `Session`, `Inject`, `Application`, `Valid`, `Authenticated`, `route!`, `redirect!`, `view`, `data!`, `#[derive(Enum)]`, `#[derive(Newtype)]`.
- **Extension Trait Methods (fail to compile if prelude is missing):** `.context(...)` / `.with_context(...)`, `.or_abort(code)` on `Option`, `.can(...)` / `.authorize(...)`, `.features()`, `Rule::unique` / `Rule::exists`, `Str` methods (`.snake()`, `.slug()`), `Dates` methods (`.is_past()`, `.plus(...)`), `ToSpan` (`5.minutes()`), `.with_cookie(...)` / `.without_cookie(...)`, `.load(...)` / `.with(...)`.
- **Tests:** Import `use laravel::testing::prelude::*;` (superset of prelude plus `app.get`/`post`/etc., `command`, `assert_database_has`, and `json!`).
