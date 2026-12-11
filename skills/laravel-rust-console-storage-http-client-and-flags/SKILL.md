---
name: laravel-rust-console-storage-http-client-and-flags
description: Guides `laravel-rust 0.3.0` (beta baseline, Rust Edition 2024) console commands (`#[command]`, clap derive, prompts, progress, `trap_shutdown`, `long_running`), unified filesystem storage (`laravel::storage`, local/public/Laravel Cloud/S3/read-through disks, streaming, `UploadedFile`), outgoing HTTP client (`laravel::http::client`, `PendingRequest`, retries, `total_timeout`, SSE streaming, `redact_url`), and feature flags (`#[flag]`, `HasFeatures`, rich values, `RequireFeature`, `feature::load`). Use when building CLI commands, file storage/uploads, external API clients, or progressive feature rollouts in a Laravel for Rust app.
---

# Laravel for Rust (`0.3.0`): Console, Storage, HTTP Client & Feature Flags

Distilled from official **`laravel-rust 0.3.0`** documentation (`console.md`, `filesystem.md`, `http-client.md`, `feature-flags.md`).

> **Version Pin & Drift Guard:** Grounded in **`laravel-rust 0.3.0`** (commit `d1b762b2`, Rust Edition 2024 / MSRV 1.99). `laravel-rust` is a `0.x` beta crate whose APIs evolve across minor versions. Before applying any rule, run `cargo pkgid laravel-rust` and, if the resolved `0.x` minor version differs from `0.3.0`, inspect the installed crate's bundled `docs/` (`node .agents/skills/writing-laravel-rust-apps/scripts/docs-path.mjs`).

> **Scope Distinction:** For HTTP routing, controllers, validation, Inertia, and views, use the web/HTTP Laravel for Rust skill. For testing commands, storage fakes, HTTP client fakes, and feature flag fakes in `tests/`, use `laravel-rust-testing-and-fakes`. For logging, OpenTelemetry tracing, deployment, and `0.x` upgrades, use `laravel-rust-observability-deployment-and-upgrades`.

## Core Engineering Rules

1. **Write Auto-Discovered `#[command]` Functions, Separate stdout/stderr, & Guard Unattended/Long-Running CLIs:**
   - Annotate `async fn` commands with `#[command("namespace:name")]` (auto-discovered in `app` via `mod`), importing `clap` from `laravel::console::clap` rather than adding a duplicate `clap` crate. Mark indefinite workers/pollers `#[command("...", long_running)]` (and optional `with_ticks`) so they do not hold a single unfinished `command` trace span forever.
   - Keep piped stdout clean (`console.line`, `console.table`) while sending status/prompts/progress to stderr (`console.info`/`warn`/`error`/`success`), escape untrusted text with `escape_markup`, define `.default(..)` on every prompt for `--no-interaction` (`-n`), and use `console.trap_shutdown()?` for graceful `SIGINT`/`SIGTERM` checkpoints (`Ok(130)`).
2. **Use `laravel::storage` Streams for Large Files & Never Trust Client Upload Filenames:**
   - Top-level `laravel::storage` targets `FILESYSTEM_DISK` (`local` at `storage/app/private`, `public` mounted at `/storage`, `s3` with Cargo feature `s3`, or auto-registered Laravel Cloud buckets). Convert `storage::NotFound` to `laravel::abort(404)` when the path comes from user input.
   - Because `storage::get`/`json` cap at **8 MiB** (`storage::TooLarge`), use `get_with_limit` or `read_stream` / `write_stream` for large payloads. Save uploads via `form.file.store("dir").disk("public")` or `store_as` with content-sniffed `form.file.extension()`—never pass `client_name`.
3. **Reuse `PendingRequest` Templates, Cap Retries with `total_timeout`, & Sanitize URLs:**
   - Share the app-managed `Client` (or register dedicated `Client` services via `app.instance(...)` in `with_services`), build API templates via `client::base_url(...)`, use `.url_parameters(...)` with `{param}` placeholders instead of `format!`, and call `.redact_url()` for secret-in-path webhooks (Slack/Discord).
   - Remember 4xx/5xx return `Ok(response)` unless `.ensure_successful()` or `.retry(...)` is chained; pair `.retry(n, Backoff::exponential(...))` with `.total_timeout(...)` so per-attempt timeouts and `Retry-After` headers cannot blow handler latency budgets, and only retry idempotent requests.
4. **Prevent Spawn-Context Leaks & Buffer Exhaustion on Outgoing Streams:**
   - Spawn concurrent background work via `laravel::task::spawn` / `task::try_join!` (never raw `tokio::spawn`) so tasks inherit the app's HTTP `Client`, fakes, and trace context. Use `.stream().await?.chunks()` or `.events()` for large downloads and AI SSE proxies (per-chunk timeout instead of whole-stream timeout).
5. **Pin `#[flag]` Stored Names, Eager-Load Scopes, & Enforce Flags Server-Side:**
   - Define flags with `#[flag]` (generating a unit struct—import `features::my_flag`, never `let my_flag = ...` shadowing it) and keep `#[flag(name = "...")]` stable across refactors so DB rows in `laravel::feature::table!()` are never orphaned.
   - Use `feature::load(features::flag, &scopes).await?` before loops to prevent N+1 store lookups, guard routes server-side with `RequireFeature::new(features::flag)` (not just UI hiding via `ShareFeatures` / Inertia `user.features().all()`), and remember `feature::everyone().activate(...)` only updates already-stored rows.

## Verification Commands

```sh
cargo pkgid laravel-rust
cargo clippy --workspace --all-targets -- -D warnings
cargo run -- list
cargo test
```

## Reference Guides

- **[Console Commands & Feature Flags](./references/console-commands-and-feature-flags.md)** — `#[command]` vs `clap::Parser` structs, stdout/stderr & verbosity levels, interactive prompts/menus/validation, progress bars & `trap_shutdown`, `#[flag]` scopes (`&User`, `Option<&User>`, `HasFeatures`, app-wide), rich values, `RequireFeature`, `feature::load`, `AnyFlag`, and `FeatureStore`.
- **[Filesystem Storage & Outgoing HTTP Client](./references/filesystem-storage-and-http-client.md)** — Disk configuration (`LocalDisk`, `LaravelCloudDisk`, `S3Disk`, `ReadThroughDisk`), streaming (`read_stream`/`write_stream`), signed temporary URLs, `UploadedFile`, `laravel::http::client` `PendingRequest`, retries + `total_timeout`, concurrency, SSE streaming, dedicated `Client` services, and `reqwest` transport hooks.
