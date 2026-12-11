# Task Scheduling, `laravel::task` Concurrency, Ticks & `laravel::process`

> Pinned to `laravel-rust 0.3.0` (commit `d1b762b2`).

## Task Scheduling (`#[schedule::tasks]`)

Define your schedule in `src/console/mod.rs` (auto-discovered when `pub mod console;` is in `src/lib.rs`). Production servers need one cron entry: `* * * * * cd /app && ./app schedule:run >> /dev/null 2>&1` (locally run `laravel schedule:work`, inspect with `laravel schedule:list`).

```rust,ignore
// src/console/mod.rs
use laravel::config::Config;
use laravel::event::Event;
use laravel::prelude::*;
use laravel::schedule::{self, Schedule, TaskResult, Weekday};

use crate::jobs::SendWeeklyDigest;

#[schedule::tasks]
fn schedule(schedule: &mut Schedule, config: &Config) {
    // WHY: shared cache store required for without_overlapping, on_one_runner & schedule:interrupt
    schedule.use_cache("database");

    // 1. Named pub async fn (testable directly in #[laravel::test]; `.name()` required for locks!)
    schedule.call(prune_recent_users)
        .name("prune-recent-users")
        .daily()
        .without_overlapping_for(10.minutes())
        .on_one_runner();

    // 2. Queued job for work taking > a few seconds
    schedule.job(SendWeeklyDigest)
        .on_queue("emails")
        .weekly_on(Weekday::Monday, "08:00")
        .environments(["production"]);

    // 3. Console command with safe dynamic args (no shell interpolation) & output capture
    schedule.command("backup:run --disk")
        .args([&config.filesystems.default])
        .daily_at("02:00")
        .send_output_to("storage/logs/backup.log")
        .on_failure(async |result: Event<TaskResult>| {
            tracing::error!(error = ?result.error, "backup failed");
        });

    // 4. Local timezone across DST (scheduler evaluates all cron times in UTC!)
    schedule.command("reports:send")
        .twice_daily(13, 14)
        .when(async || -> laravel::Result<bool> {
            Ok(laravel::now().in_tz("America/Chicago")?.hour() == 8)
        });
}

pub async fn prune_recent_users() -> laravel::Result<()> {
    laravel::db::table("recent_users").delete().await?;
    Ok(())
}
```

### Scheduling Pitfalls & Key Options

- **Concurrency & ordering:** Due tasks start in definition order and run **concurrently**. Add `.blocking()` to make subsequent tasks wait for an earlier task to finish.
- **Overlap & multi-runner locks:** `without_overlapping()` holds a 24h lock (`without_overlapping_for(span)` for shorter); `on_one_runner()` deduplicates within the same minute—combine both for tasks >1 minute. Clear stuck locks after crashes with `laravel schedule:clear-cache`.
- **Sub-minute tasks:** `.every_second()`, `.every_five_seconds()`, etc. keep `schedule:run` alive for the remainder of the minute. Run `./your-app schedule:interrupt` in deploy scripts so in-flight sub-minute runners exit cleanly before the next minute.
- **Commands vs. shell:** `schedule.command(...)` and `schedule.exec("node").args([...])` skip the shell; `schedule.shell("... | gzip ...")` invokes a shell (trusted strings only).
- **Hooks & events:** `.before(...)` (failure aborts task), `.after(...)`, `.on_success(...)`, `.on_failure(...)` receive `Event<TaskResult>` (`error`, `exit_code`, `duration`, `output: Option<TaskOutput>` with `.text()`, `.bytes()`, `.stream()`, `.path()`). Global lifecycle events live in `laravel::schedule::events`: `ScheduledTaskStarting`, `ScheduledTaskFinished`, `ScheduledTaskSkipped`, `ScheduledTaskFailed`.

## Concurrency, Background Tasks & Ticks (`laravel::task`)

Always prefer `laravel::task` over `tokio::spawn`: it propagates the current Laravel application context and `tracing` span.

| Helper | Behavior & Error Semantics | Use When |
| --- | --- | --- |
| `task::try_join!(f1, f2)?` | Runs concurrently in current task; short-circuits & cancels peers on first `Err` | Independent DB/HTTP calls in one handler (can borrow locals) |
| `task::join!(f1, f2)` | Same as `try_join!` for infallible futures | Non-`Result` concurrent work |
| `task::select! { ... }` | Races branches, cancels losers | Hedged requests / racing streams |
| `task::map(items, limit, async \|x\| ..).await?` | Bounded concurrency; preserves input order; cancels remaining on first `Err` | Rate-limited upstream API fan-out |
| `task::timeout(3.seconds(), fut).await??` | Cancels on deadline, returns `task::TimedOut` (`504 Gateway Timeout`) | Guarding external I/O calls |
| `task::sleep(500.milliseconds()).await` | Non-blocking async pause | Backoff / pacing (never in workflow `handle`!) |
| `task::background(async move { ... })?` | Fire-and-forget; auto-reports errors/panics; awaited on graceful shutdown (`SERVER_SHUTDOWN_TIMEOUT`) | Non-critical post-response work (NOT crash-durable; use queues for critical work) |
| `task::spawn(async move { ... })` | Returns `JoinHandle`; dropping does NOT cancel; NOT awaited on shutdown | Parallel sub-work joined later in the same handler |
| `task::spawn_blocking(move \|\| ...).await?` | Dedicated blocking pool; cannot be cancelled mid-flight | CPU-bound work (CSV, image resizing, sync FFI) |

### Process-Scoped Periodic Ticks (`with_ticks`)

Ticks run inside `serve` and `queue:work` (and `#[command("...", long_running, with_ticks)]`)—never overlapping, starting the next interval after the previous finishes. Scope to specific process types with `.when(|host| ...)` (`Host::Server`, `Host::Worker { queues, .. }`, `Host::Command`):

```rust,ignore
// src/app.rs
Application::configure().with_ticks(|ticks, _| {
    ticks
        .every(10.seconds(), flush_view_counts)
        .name("flush-view-counts")
        .jitter(2.seconds())
        .when(|host| host.is_server()) // WHY: queue workers don't buffer HTTP view counts
        .run_on_shutdown();            // WHY: final flush after in-flight requests drain
});

// In tests (ticks don't run on timers in tests):
app.tick("flush-view-counts").await?;
```

## External Processes (`laravel::process`)

```rust,ignore
use laravel::prelude::*;
use laravel::process::{OutputKind, Process, ProcessTimedOut};

// Safe argument array (no shell); default timeout is 60s; non-zero exit returns Ok(result) unless ensure_successful()
let result = Process::new(["ffmpeg", "-i", input_path, "thumb.jpg"])
    .path("storage/media")         // Relative to app base path, or absolute
    .timeout(2.minutes())
    .idle_timeout(30.seconds())    // Check err.downcast_ref::<ProcessTimedOut>().map(|e| e.is_idle())
    .without_inheriting_env()      // WHY: prevents leaking APP_KEY / DB secrets to untrusted binaries
    .env("PATH", "/usr/local/bin:/usr/bin:/bin")
    .quietly()                     // WHY: avoids buffering huge stdout in memory while streaming
    .on_output(|out| match out.kind() {
        OutputKind::Stdout => print!("{}", out.text()),
        OutputKind::Stderr => eprint!("{}", out.text()),
    })
    .run()
    .await?
    .ensure_successful()?;         // Converts non-zero exit into `ProcessFailed` (500 in handlers)
```

- **Interactive / long-running processes:** `.forever().start()?` returns `RunningProcess` with `.id()`, `.running()`, `.chunks()` (async `StreamExt`, callable once), `.wait_until(|out| out.text().contains("Listening")).await`, `.signal(Signal::User2)?`, `.stop(10.seconds()).await?`, and `.wait().await?`. Dropping `RunningProcess` or cancelling the future kills the child process group automatically.
- **Testing with `process::fake()`:**

```rust,ignore
use laravel::process::{self, Invocation};

let procs = process::fake()
    .with("git rev-parse *", "a1b2c3\n")
    .with("ffmpeg *", process::result().output("frame=120\n").timed_out())
    .with("rsync *", process::sequence([process::result().timed_out(), process::result()]))
    .with("wc -l", |inv: &Invocation| process::result().output(format!("{}\n", inv.input().unwrap_or_default().len())))
    .prevent_stray_processes();

procs.assert_ran("git rev-parse HEAD")
    .assert_ran_where(|p| p.program() == "ffmpeg" && p.arguments().contains(&"thumb.jpg"));
```
