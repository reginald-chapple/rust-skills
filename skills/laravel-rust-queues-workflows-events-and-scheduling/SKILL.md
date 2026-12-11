---
name: laravel-rust-queues-workflows-events-and-scheduling
description: Guides asynchronous execution in Laravel for Rust (`laravel-rust 0.3.0` beta baseline, Rust Edition 2024): queued jobs (`#[derive(Queueable)]`, `#[job]`, `Attempt`, job middleware, `queue::chain`, `queue::batch`, debouncing, `database`/`redis`/`sqs`/`cloud` drivers), durable replayable workflows (`#[workflow]`, `Run::step`, `sleep`, `wait_for`, `inbox_for`, `Token<T>`, signed resume/webhook URLs), domain events & queued listeners (`#[derive(Event)]`, `#[listener]`, `at_dispatch`), task scheduling (`#[schedule::tasks]`, `without_overlapping`, `on_one_runner`, sub-minute tasks), `laravel::task` concurrency & ticks (`with_ticks`), and `laravel::process` child process management. Use when implementing background jobs, long-running workflows, events, cron schedules, in-process concurrency, or external process calls in a `laravel-rust` app.
---

# Laravel for Rust: Queues, Durable Workflows, Events, Scheduling & Processes

Distilled from the official **`laravel-rust 0.3.0`** docs (`queues.md`, `workflows.md`, `events.md`, `scheduling.md`, `tasks.md`, `processes.md`) and the starter `queues-and-workflows` skill.

> **Version Pin & Drift Guard:** Pinned to **`laravel-rust 0.3.0`** (commit `d1b762b2`), Rust Edition 2024 / MSRV 1.99. Because `0.x` minor releases may evolve macros or signatures, run `cargo pkgid laravel-rust` and inspect the installed crate's bundled `docs/` whenever the app's `0.x` version differs.

> **Scope Distinction:** For broadcasting events over WebSockets/Reverb and queued mail/SMS/Slack notifications, use `laravel-rust-realtime-and-communications`. For HTTP handlers and database transactions, use the HTTP/Database Laravel for Rust skills.

## Core Engineering Rules

1. **Choose the Right Primitive & Ensure Every Module Is Compiled:**
   - Use **`#[job]`** for durable, retryable background work; **`#[workflow]`** for multi-step flows spanning hours/days with sleeps or external webhooks; **`#[derive(Event)]` + `#[listener]`** to decouple side effects; **`laravel::task`** (`try_join!`, `map`, `background`, `spawn_blocking`, ticks) for ephemeral in-process concurrency; and **`laravel::process`** for external binaries.
   - Laravel auto-discovers `#[job]`, `#[workflow]`, `#[listener]`, `#[command]`, and `#[schedule::tasks]` across your `app` crate **only in compiled modules**—always declare new modules in `src/lib.rs` / `mod.rs`, or nothing in them runs.
2. **Design Queueable Structs for Schema Evolution, Transactions & Idempotency:**
   - Store owned values or IDs/models (never references) in `#[derive(Queueable)]` structs, assign explicit `#[job(name = "...")]` / `#[workflow(name = "...")]` before production deploys, and annotate new/renamed fields with `#[serde(default)]` / `#[serde(alias = "...")]`.
   - Dispatches, workflow starts/resumes, and events inside `db::transaction` wait until commit (and discard on rollback). Use `#[listener(at_dispatch)]` only for fast listeners that must participate in the transaction. Offload CPU/blocking work inside async jobs to `task::spawn_blocking` so timeouts can cancel at `.await` points.
3. **Keep Workflow `handle` Strictly Deterministic Across Replays:**
   - Add a migration with `laravel::workflow::tables!()` (new apps include `laravel::queue::tables!()`, **not** workflow tables). Schedule `workflow:recover` (every 5 minutes) and `workflow:prune` (daily).
   - Perform **all** I/O, clock reads, and randomness inside `run.step("unique-name", ...)` (never await raw futures in `handle`, never use `tokio::time::sleep` or `task::select!` around steps). Use `workflow::current_step().key()` as an external idempotency key, `.claim(token)` at start to buffer early webhooks, and typed `workflow::Token<T>`.
4. **Coordinate Multi-Server Schedules & Keep Scheduled Callbacks Thin:**
   - Use `schedule.job(...)` or named `pub async fn` callbacks (testable directly) rather than heavy inline closures. For `without_overlapping`, `on_one_runner`, `schedule:interrupt`, debounced jobs, `queue:restart`, and `queue:pause`, configure a **shared cache store** (`database` or `redis`, never `memory`), and give callbacks an explicit `.name(...)`.
   - Use `laravel::task` helpers instead of raw `tokio::spawn` so application context and tracing spans propagate; use `with_ticks` (scoped with `.when(|host| host.is_server())`) for per-process periodic flushes instead of cron.
5. **Run External Commands Safely Without Shell Injection & Fake Everything in Tests:**
   - Prefer `process::run(["prog", arg])` / `Process::new([...])` over `Process::shell(...)` (never interpolate untrusted input into `shell`), strip secrets with `.without_inheriting_env()` for untrusted binaries, and chain `.ensure_successful()?` when non-zero exits are errors.
   - Tests default to `sync` queues and `memory` workflows. Verify dispatches with `queue::fake()`, `workflow::fake()`, `event::fake()`, and `process::fake()`; test execution directly with `app.job(..)`, `app.workflow(..)` + `app.travel(..)`, `app.listener(..)`, `app.tick(..)`, and `app.command(..)`.

## Verification Commands

```sh
cargo test                                         # Job, workflow, event, tick & process fake/integration tests
laravel schedule:list                              # Verify cron expressions and next UTC run times
laravel queue:work --stop-when-empty               # Drain local queue jobs once
```

## Reference Guides

- **[Queues, Jobs, Middleware, Chains, Batches & Drivers](./references/queues-jobs-middleware-and-drivers.md)** — `database`/`redis`/`sqs`/`cloud` setup, `#[job]` options, models in jobs, `Attempt`, `#[middleware]`/`MiddlewareGroup`, `queue::chain`, `queue::batch`, `#[callback]`, worker supervision, custom `Driver`, and testing.
- **[Durable Workflows, Events & Queued Listeners](./references/durable-workflows-events-and-listeners.md)** — `workflow::tables!()`, replay determinism rules, `run.step`/`sleep`/`wait_for`/`inbox_for`, `Token<T>`, signed resume/webhook URLs, `workflow:*` CLI, `#[derive(Event)]`, `#[listener(queued)]`, `at_dispatch`, and testing.
- **[Task Scheduling, `laravel::task` Concurrency, Ticks & `laravel::process`](./references/scheduling-concurrency-tasks-and-processes.md)** — `#[schedule::tasks]`, frequencies/DST timezone pattern, `without_overlapping`/`on_one_runner`, sub-minute tasks, `task::try_join!`/`map`/`background`/`spawn_blocking`, `with_ticks`, `Process` streaming/signals, and fakes.
