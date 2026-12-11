---
name: laravel-rust-testing-and-fakes
description: Guides testing `laravel-rust 0.3.0` (beta baseline, Rust Edition 2024) applications with `#[laravel::test]`, HTTP feature tests (`app.get`/`post`, `acting_as`, `form`/`json`, `assert_json_matches`, `assert_inertia`, `assert_head`, `assert_error`), parallel rolled-back `refresh_database()` isolation & factories, subsystem fakes (`queue::fake`, `workflow::fake`, `client::fake`, `mail::fake`, `event::fake`, `notification::fake`, `storage::fake`, `broadcast::fake`, `process::fake`, `feature::fake`), `app.swap` container doubles, direct `app.job`/`app.workflow`/`app.command` runners, and `app.travel` time travel. Use when writing or debugging tests under `tests/` or `src/testing.rs`.
---

# Laravel for Rust (`0.3.0`): Testing & Subsystem Fakes

Distilled from official **`laravel-rust 0.3.0`** documentation (`testing.md`, `inertia.md`, `queues.md`, `workflows.md`, `http-client.md`, `mail.md`, `events.md`, `notifications.md`, `filesystem.md`, `broadcasting.md`, `processes.md`) and the official `testing-laravel-rust-apps` starter skill.

> **Version Pin & Drift Guard:** Grounded in **`laravel-rust 0.3.0`** (commit `d1b762b2`, Rust Edition 2024 / MSRV 1.99). `laravel-rust` is a `0.x` beta crate whose testing helpers can change across minor releases. Run `cargo pkgid laravel-rust` and, if the app's resolved `0.x` minor version differs from `0.3.0`, verify method signatures in the installed crate's bundled `docs/testing.md` (`node .agents/skills/writing-laravel-rust-apps/scripts/docs-path.mjs`).

> **Scope Distinction:** For authoring console commands, storage disks, HTTP clients, and feature flags, use `laravel-rust-console-storage-http-client-and-flags`. For logging, OpenTelemetry tracing, production deployment, and `0.x` upgrades, use `laravel-rust-observability-deployment-and-upgrades`.

## Core Engineering Rules

1. **Test Application Behavior via Feature Tests, Never Framework Internals or SQL Mocks:**
   - Lead with `#[laravel::test]` feature tests in `tests/` using `laravel::testing::prelude::*`, exercising real routes, middleware, validation, auth, and DB persistence via `app.get`/`post`/`put`/`patch`/`delete` and `route!(...)`.
   - Cover every endpoint's four boundaries: unauthenticated (`redirect`/`401`), unauthorized/cross-tenant (`403`/`404`), invalid input (`assert_invalid`), and happy path (HTTP response + DB state + faked side effects). Never invoke `schedule:run` in tests—test the underlying job (`app.job(...)`) or async function directly.
2. **Isolate Every Test with `refresh_database()` Rollbacks & Never Hardcode Sequence IDs:**
   - Keep `.refresh_database()` enabled in `src/testing.rs` so each test borrows an isolated numbered DB copy inside an uncommitted transaction (`cargo test` and `cargo nextest run` execute safely in parallel).
   - Never hardcode auto-increment IDs like `1` (rollbacks do not reset DB sequences—reference `model.id`), never run `CREATE TABLE` inside tests (commits MySQL transactions), and build per-test records inline with model factories (`User::factory().create().await?`) or `seed_once(...)` for shared baseline rows.
3. **Bind Every Fake Guard to a Named Variable & Prevent Stray External Calls:**
   - Every subsystem `fake()` (except `feature::fake`) returns a RAII guard that disables the fake when dropped: **always** write `let mail = mail::fake();`, **never** `let _ = mail::fake();` (drops immediately!).
   - Chain `.prevent_stray_requests()` on `client::fake()` and `.prevent_stray_processes()` on `process::fake()` so unexpected external I/O fails loudly. Fake `notification::fake()` as a whole rather than faking mail/SMS channels individually, and use `app.swap(...)` / `app.swap_as(...)` for custom container services.
4. **Prevent Schema & Prop Leaks with Exhaustive Scopes (`assert_json_matches` & `assert_inertia`):**
   - Use `assert_json_matches(|json| ...)` and `assert_inertia().scope(...)` / `.first(...)` / `.each(...)` to fail if unexpected or sensitive fields (like `password`) slip into responses, opting out explicitly with `.etc()`.
   - Test Inertia partial reloads and deferred props directly on the page handle with `reload_only`, `reload_except`, `load_deferred_props`, and `load_deferred_groups`.
5. **Drive Jobs, Workflows, Commands & Time Deterministically Without Sleeping:**
   - Execute single job attempts via `app.job(MyJob { ... }).attempt(n).await` (`assert_succeeded`, `assert_released_after`, `assert_failed_with::<E>()`), workflows via `app.workflow(...).with_step(...).await` + `run.advance()` / `run.resume(token, val)`, and commands via `app.command(...)` with `expects_*` scripted prompts.
   - Advance isolated per-test clocks with `app.travel(25.hours())`, `app.travel_to(...)`, `app.freeze_time()`, or `app.freeze_second()` (reading `laravel::now()` in app code)—never `tokio::time::sleep`.

## Verification Commands

```sh
cargo pkgid laravel-rust
cargo test
cargo clippy --workspace --all-targets -- -D warnings
```

## Reference Guides

- **[HTTP Feature Tests, Inertia Pages & Database Isolation](./references/http-feature-tests-inertia-and-db-isolation.md)** — `#[laravel::test]` & custom `app = ...` factories, `src/testing.rs` overrides, request builders (`form`, `json`, `attach`, `acting_as`, `with_cookies_from`, `from`), full `TestResponse` / `assert_json_matches` / `assert_inertia` / `assert_head` / `assert_error` matrices, `refresh_database` + `seed_once`, and DB assertions.
- **[Subsystem Fakes, Queues, Workflows, HTTP Client & Time Travel](./references/subsystem-fakes-queues-workflows-and-http-client.md)** — Complete fake guard table (`queue`, `workflow`, `client`, `mail`, `event`, `notification`, `storage`, `broadcast`, `process`, `feature`), `app.job` / chains / batches, `app.workflow` / `with_step` / `resume`, `client::fake` sequences/SSE/strays, `app.swap`/`swap_as`, `app.command`, and `app.travel`.
