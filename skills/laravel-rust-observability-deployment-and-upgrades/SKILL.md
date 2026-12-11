---
name: laravel-rust-observability-deployment-and-upgrades
description: Guides `laravel-rust 0.3.0` (beta baseline, Rust Edition 2024) structured logging (`tracing`, `LOG_CHANNEL`/`LOG_FORMAT`, `RequestId`, `context::add`, Sentry layers), OpenTelemetry distributed tracing (`opentelemetry` feature, OTLP env vars, `parentbased_traceidratio`, `#[tracing::instrument(skip_all)]`, W3C `traceparent` across HTTP/queues/scheduler), production deployment (`cargo build --release`, `APP_DEBUG=false`, `SERVER_SHUTDOWN_TIMEOUT`/`SERVER_IDLE_TIMEOUT`/`SERVER_MAX_CONNECTIONS`, `trust_proxies`, `/up`, `migrate --force`, `queue:work`, `schedule:run`, Laravel Cloud), and `0.x` beta upgrades (`cargo pkgid`, bundled `docs/upgrade.md`, `v0.2.0`/`v0.3.0` migrations). Use when configuring telemetry, shipping to production, or upgrading `laravel-rust`.
---

# Laravel for Rust (`0.3.0`): Observability, Deployment & Beta Upgrades

Distilled from official **`laravel-rust 0.3.0`** documentation (`logging.md`, `tracing.md`, `deployment.md`, `upgrading.md`, `upgrade.md`) and the official `upgrading-laravel-rust` starter skill.

> **Version Pin & Drift Guard:** Grounded in **`laravel-rust 0.3.0`** (commit `d1b762b2`, Rust Edition 2024 / MSRV 1.99). `laravel-rust` is a `0.x` beta crate with breaking changes across minor releases. Always run `cargo pkgid laravel-rust` and read the installed crate's bundled `docs/upgrade.md` (`node .agents/skills/writing-laravel-rust-apps/scripts/docs-path.mjs`). In this skills repository, run `./scripts/check_laravel_drift.sh` to diff `refs/laravel/rust-framework/docs/` against `skills/laravel-rust-versions.json` before trusting pinned APIs.

> **Scope Distinction:** For console commands, file storage, outgoing HTTP clients, and feature flags, use `laravel-rust-console-storage-http-client-and-flags`. For HTTP feature tests, DB isolation, and subsystem fakes, use `laravel-rust-testing-and-fakes`.

## Core Engineering Rules

1. **Emit Structured `tracing` Logs with `context::add` & Never Leak Secrets in Paths or Spans:**
   - Log via `tracing::{trace,debug,info,warn,error}!` with structured fields (`post.id = post.id`, `%` for `Display`, `?` for `Debug`) and attach request-wide metadata via `laravel::context::add` (`add_hidden` for non-logged context). Use `LOG_FORMAT=json` in production and tune framework targets (`LOG_LEVEL=info,laravel::request=debug`).
   - Always use `#[tracing::instrument(skip_all, fields(user.id = user.id))]` on custom spans so PII/credentials are never auto-recorded, and spawn background tasks via `laravel::task::spawn` (never raw `tokio::spawn`) so spans and W3C `traceparent` context propagate.
2. **Export OTel Traces via `opentelemetry` Feature with `parentbased_traceidratio` Sampling:**
   - Enable `features = ["opentelemetry"]` and configure `OTEL_EXPORTER_OTLP_ENDPOINT` + `OTEL_SERVICE_NAME` + `OTEL_TRACES_SAMPLER=parentbased_traceidratio` (`OTEL_TRACES_SAMPLER_ARG=0.1`) in production.
   - If using Sentry's native `tracing` layers (`SpanLayer`/`LogLayer`/`ErrorLayer`), initialize `sentry::init` inside `.with_services` + `.booted` (after `.env` loads) and retain `ClientInitGuard` in the container so short-lived CLI commands flush before exit. Never use a Tokio-dependent custom `SdkTracerProvider` (like OTLP-gRPC) in `with_logging`, as logging initializes before the Tokio runtime starts.
3. **Ship Release Binaries with Required Runtime Directories & Hardened Server Settings:**
   - Deploy `cargo build --release` + `npm run build` (`npm run build:ssr` + `INERTIA_SSR=true` for SSR) alongside `public/`, `resources/views/`, `storage/` (and `bootstrap/ssr/` if SSR). Set `APP_BASE_PATH` if started outside the app directory, and store uploads in Laravel Cloud Object Storage or S3 instead of ephemeral local `storage/`.
   - Always set `APP_ENV=production`, `APP_DEBUG=false`, a unique `APP_KEY` (`./app key:generate --show`), `SERVER_HOST=0.0.0.0`, `middleware.trust_proxies([...])` behind load balancers, and point health checks at `/up`.
4. **Align Shutdown/Idle Timeouts, Single-Runner Migrations & Worker Restarts:**
   - Keep `SERVER_SHUTDOWN_TIMEOUT` (20s default) shorter than the orchestrator's kill grace period, keep `SERVER_IDLE_TIMEOUT` (75s default) **above** your reverse proxy's upstream idle timeout, and tune `SERVER_MAX_CONNECTIONS` (8,192 default) / `SERVER_BODY_TIMEOUT` (60s default).
   - Run `./app migrate --force` from **one** instance per deploy before serving, restart `queue:work` workers on every deploy, run `schedule:run` every minute (`on_one_runner` + shared `CACHE_STORE` across replicas), and run `./app schedule:interrupt` after deploys if using sub-minute tasks.
5. **Follow the Strict `0.x` Upgrade & Drift Protocol from Bundled `docs/upgrade.md`:**
   - Record the starting version with `cargo pkgid laravel-rust`, bump `Cargo.toml` across `0.x` minors (preserving `features`), run `cargo update -p laravel-rust`, then locate and read the **newly installed** crate's `docs/upgrade.md` and apply every section strictly newer than the starting version **oldest-to-newest** (e.g., `v0.2.0` module-level `migrations!`, `v0.3.0` `403 TokenMismatch` + unified `laravel::db` replacing `sqlx`).

## Verification Commands

```sh
cargo pkgid laravel-rust
./scripts/check_laravel_drift.sh
cargo fmt && cargo clippy --all-targets -- -D warnings && cargo test
cargo run -- route:list
```

## Reference Guides

- **[Logging, OpenTelemetry Tracing, Sentry & Production Deployment](./references/logging-tracing-otel-and-deployment.md)** — `LOG_*`/`RUST_LOG` channels & JSON schema, `RequestId`, framework targets, Sentry vs OTLP `tracing` integration, W3C `traceparent` propagation, `SERVER_*` tuning, `trust_proxies`, migrations, workers, scheduler, and Laravel Cloud.
- **[`0.x` Beta Upgrade & Version-Drift Protocol](./references/beta-upgrade-and-version-drift-protocol.md)** — Step-by-step `upgrading-laravel-rust` workflow, `v0.2.0` → `v0.3.0` → `Unreleased` (`ulid 3`) breaking-change checklists and code migrations, behavioral defaults to audit before deploy, and `./scripts/check_laravel_drift.sh` / `skills/laravel-rust-versions.json` maintenance.
