---
name: laravel-rust-architecture-container-and-lifecycle
description: Guides Laravel for Rust (`laravel-rust 0.3.0` beta, Rust Edition 2024 / MSRV 1.99) application bootstrap, typed configuration, directory conventions, prelude, request lifecycle, service container, task-local context, package service providers, and core utilities: `Application::configure()` in `src/app.rs`, `#[config::section]` and `#[derive(Section)]` with `#[env(...)]`, `[lib] name = "app"` module discovery, `use laravel::prelude::*`, lazy `#[singleton]` / `#[bind]` and `Inject<T>` / `Inject<dyn Trait>` contracts, `laravel::context` + `#[laravel::once]` + `laravel::task::spawn`, `ServiceProvider` packages, Jiff `laravel::time` (`laravel::now()`, `ToSpan`), `Str` / `uuid7` / `ulid`, and `Lottery`. Use when bootstrapping, structuring, configuring, wiring DI/packages, or writing core utilities in a Laravel for Rust application.
---

# Laravel for Rust (`0.3.0`) Architecture, Container, Context & Utilities

Distilled from the official **`laravel-rust 0.3.0` (commit `d1b762b2`, Rust Edition 2024 / MSRV 1.99)** documentation (`installation.md`, `development.md`, `configuration.md`, `structure.md`, `prelude.md`, `lifecycle.md`, `container.md`, `context.md`, `packages.md`, `time.md`, `strings.md`, `lottery.md`) and starter skill `writing-laravel-rust-apps`.

> **Version Pin & Drift Guard:** Grounded in **`laravel-rust 0.3.0`** (beta, commit `d1b762b2`, Rust Edition 2024 / MSRV 1.99). Because pre-1.0 `0.x` releases may change APIs and configuration, run `cargo pkgid laravel-rust` and inspect the installed crate's bundled `docs/` (or run `node .agents/skills/writing-laravel-rust-apps/scripts/docs-path.mjs`) whenever the app's `0.x` minor version differs.

> **Scope Distinction:** For HTTP routing, handlers, requests, responses, middleware, sessions, cookies, CSRF, rate limiting, and error handling, use `laravel-rust-routing-handlers-middleware-and-errors`. For `#[laravel::input]`, `Valid<T>`, `#[laravel::query]`, `Query<T>`, and custom validation rules, use `laravel-rust-validation-and-input`.

## Core Engineering Rules

1. **Preserve the Skeleton Contract & Declare Every Module Explicitly:**
   - Keep `[lib] name = "app"` in `Cargo.toml` (tests import `app::*`), register routes, middleware, guards, migrations, and providers in `src/app.rs`, and keep handlers thin CRUD modules (`index`/`create`/`store`/`show`/`edit`/`update`/`destroy`), extracting sub-resources or plain `pub async fn` actions under `src/actions/` instead of custom verbs.
   - Attribute-discovered items (`#[config::section]`, `#[singleton]`, `#[bind]`, `#[command]`, `#[listener]`, jobs, features) only exist if their module is declared with `mod` in `src/lib.rs` / `mod.rs`—an undeclared file is silently ignored by Rust.
2. **Keep Configuration Typed & Environment-Driven; Never Scatter Raw Env Reads:**
   - Define app/third-party settings via `#[derive(Clone, Section)]` + `#[env("VAR", required | default = .. | seconds | minutes | separator = ",")]` (or `#[config::section]` returning a framework section like `Database::from_env(env)`). Read them via `Section<T>` in handlers or `laravel::config().section::<T>()` elsewhere.
   - Always set `APP_ENV=production` and `APP_DEBUG=false` in production; set `APP_BASE_PATH` in the process manager (never in `.env`), and use `cargo clean --workspace` rather than bare `cargo clean` when `.cargo/config.toml` shares `build-dir`.
3. **Reserve the Service Container for State, Clients & Swappable Contracts:**
   - Register concrete values (`Stripe`, not `Arc<Stripe>`) with `#[singleton]` / `app.singleton(...)` (shared lazily) or `#[bind]` / `app.bind(...)` (fresh per resolution, reading request `context`). Keep `Arc<T>` only on fields of dependent services resolved via `app.resolve::<T>().await?`.
   - Use `#[singleton(as = dyn Trait)]` or `app.singleton_as(...)` with `#[async_trait]` for swappable contracts; write plain `pub async fn` functions for stateless domain logic instead of empty singleton structs.
4. **Propagate Task-Local Context via `laravel::task::spawn` & Memoize Per Request:**
   - `laravel::config()`, `laravel::resolve::<T>()`, `laravel::url::route(...)`, and `laravel::context::*` read a Tokio task-local context. Never spawn bare `tokio::spawn` tasks that call Laravel helpers—use `laravel::task::spawn` to carry both context and tracing spans.
   - Use `context::add` (logged + propagated to dispatched jobs) vs. `context::add_hidden` (excluded from logs), and `#[laravel::once]` / `laravel::once_for` (owned `Hash` keys, `Clone` or `Arc<T>` results) for per-request memoization.
5. **Use Framework Time, String & Lottery Primitives for Test Determinism:**
   - Always read the clock via `laravel::now()` (`ZonedDateTime` in UTC) or `laravel::time::today()` (`civil::Date`), never `SystemTime::now()` or `ZonedDateTime::now()`, so `app.travel(...)` controls time in tests. Store instants as `Timestamp`, convert with `.in_tz(...)` at display time, and pass spans via `ToSpan` (`5.minutes()`, `30.days()`).
   - Use `laravel::str::{uuid7, ulid}` for chronological DB primary keys, `Str` Unicode-char helpers from `use laravel::prelude::*`, and `Lottery::odds(wins, out_of).draw()` (with `Lottery::always_win()` / `always_lose()` in tests).

## Verification Commands

```sh
cargo pkgid laravel-rust
cargo test
cargo fmt --check
cargo clippy --workspace --all-targets -- -D warnings
```

## Reference Guides

- **[Bootstrap, Configuration, Prelude & Directory Structure](./references/bootstrap-config-prelude-and-structure.md)** — `laravel dev`, shared `build-dir` & `debug = "line-tables-only"`, `.env` & `APP_ENV`/`APP_DEBUG`/`APP_BASE_PATH`, `#[config::section]` vs `#[derive(Section)]`, `prelude` vs `testing::prelude`, and thin-handler/action layout.
- **[Request Lifecycle, Service Container, Task-Local Context & Packages](./references/lifecycle-container-context-and-packages.md)** — 4-phase startup + HTTP kernel flow, `#[singleton]`/`#[bind]`/`Inject<T>`/`dyn Trait` contracts, `context::add`/`add_hidden`/`#[laravel::once]`/`task::spawn`, and `ServiceProvider` packages (`embed!`, `discover`, `boot`).
- **[Utilities: Jiff Time, Strings, Identifiers & Lottery](./references/utilities-jiff-time-strings-and-lottery.md)** — `ZonedDateTime`/`Timestamp`/`civil::Date`, `Dates` & `ToSpan`, `ExactDuration`, `Str` Unicode methods, CSPRNG `random`/`password`/`uuid7`/`ulid`, and deterministic `Lottery` testing.
