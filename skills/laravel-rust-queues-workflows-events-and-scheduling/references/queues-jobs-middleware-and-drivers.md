# Queues, Jobs, Middleware, Chains, Batches & Drivers

> Pinned to `laravel-rust 0.3.0` (commit `d1b762b2`).

## Queue Drivers & Configuration Matrix

| Driver | Feature Flag | Key Env Vars / Config | Notes & Pitfalls |
| --- | --- | --- | --- |
| `database` (default) | DB feature | `DB_QUEUE_CONNECTION`, `DB_QUEUE_TABLE`, `DB_QUEUE` | Needs `laravel::queue::tables!()` migration (`jobs`, `failed_jobs`, `job_batches`, `job_batch_jobs`) |
| `redis` | `redis` | `REDIS_QUEUE_CONNECTION`, `REDIS_QUEUE` | Use a **dedicated Redis DB** separate from cache (`cache::flush` clears the whole DB); `RedisQueue::from_env(env).block_for(5.seconds())` (unsupported on Redis Cluster) |
| `sqs` | `sqs` | `SQS_PREFIX`, `SQS_SUFFIX`, `SQS_QUEUE`, `SQS_OVERFLOW_ENABLED` | Queues aren't auto-created; `*.fifo` uses `.on_group(..)` + `.deduplication_id(..)` and **rejects per-message delays**; payloads >1 MiB need `SQS_OVERFLOW_ENABLED=true` on a shared cache |
| `cloud` | `sqs` | `QUEUE_CONNECTION=cloud`, `CLOUD_QUEUE_OVERFLOW_*` | Laravel Cloud managed auto-scaling queues; failed jobs tracked in Cloud dashboard, not `failed_jobs` |
| `sync` / `discard` | built-in | `QUEUE_CONNECTION=sync\|discard` | `sync` is default in tests (ignores delays/debouncing, runs inside open tx); `discard` drops all jobs |

Define extra connections in `src/config/queue.rs` with `#[config::section] fn queue(env: &Env) -> Queue` starting from `Queue::from_env(env)` and calling `queue.add_connection(...)` (add `mod queue;` to `src/config/mod.rs`).

## Defining Jobs, Models, Retries & `Attempt` Control

```rust,ignore
// src/jobs/process_podcast.rs (declare `pub mod jobs;` in src/lib.rs!)
use laravel::container::Inject;
use laravel::model::update;
use laravel::prelude::*;
use laravel::queue::{Attempt, Queueable, job};

use crate::models::Podcast;
use crate::services::AudioProcessor;

#[derive(Queueable)]
pub struct ProcessPodcast {
    pub podcast: Podcast, // WHY: serializes only primary key; worker reloads fresh row (relationships NOT serialized)
    #[serde(default)]     // WHY: keeps previously queued payloads deserializable when adding fields
    pub normalize: bool,
}

#[job(
    name = "podcasts.process",           // WHY: stable payload identifier across module/struct refactors
    queue = "podcasts",
    retry_for = 1.hours(),               // WHY: prefer retry_for + max_errors over `tries` when job releases itself
    max_errors = 3,
    backoff = [10.seconds(), 1.minutes()],
    timeout = 2.minutes(),
)]
impl ProcessPodcast {
    async fn handle(self, attempt: &Attempt, processor: Inject<AudioProcessor>) -> laravel::Result<()> {
        if self.podcast.archived {
            attempt.delete(); // Takes effect when handle returns Ok(())
            return Ok(());
        }
        if !self.podcast.uploaded {
            attempt.release(30.seconds());
            return Ok(());
        }
        processor.process(&self.podcast).await
    }

    async fn failed(self, error: &laravel::Error) -> laravel::Result<()> {
        // WHY: `self` is freshly deserialized (mutations in `handle` are not carried over)
        let mut podcast = self.podcast;
        update!(podcast { failure: Some(error.to_string()) }).await?;
        Ok(())
    }
}
```

- **Missing models:** If a model row is deleted before execution, the worker silently deletes the job (logging info + `JobProcessed` outcome `MissingModels`). For `Vec<Model>`, deleted rows are omitted. Add `#[job(fail_when_missing_models)]` to fail permanently instead (note: `failed` hook does *not* run because models can't be loaded).
- **Debounced jobs:** `#[job(debounce_for = 30.seconds(), max_wait = 2.minutes())]` + `fn debounce_id(&self) -> impl Display`. Requires a shared cache store (`database`/`redis`).
- **Dispatching:** `.dispatch().on_connection("redis").on_queue("podcasts").delay(10.minutes()).await?` returns `JobId`. Inside `db::transaction`, waits for commit; `dispatch_sync().await?` runs immediately even inside an open transaction. Use `queue::bulk(jobs).on_queue("...").await?` for bulk pushes.
- **Rate limits:** Returning `laravel::rate_limit::TooManyAttempts` from `handle` or middleware automatically releases the job until capacity opens.

## Job Middleware (`#[laravel::queue::middleware]`)

Parameters *before* `next: Next` are DI-injected (`&Attempt`, `Inject<T>`, `Section<T>`); parameters *after* `next` are passed from the job's `middleware(&self)` method:

```rust,ignore
use laravel::queue::{Attempt, IntoMiddleware, MiddlewareGroup, Next, job, middleware};
use laravel::rate_limit::{self, Limit};

#[middleware]
pub async fn mail_rate_limit(next: Next) -> laravel::Result<()> {
    rate_limit::attempt("mail", Limit::per_second(14)).await??;
    next.run().await
}

#[middleware]
pub async fn skip_unverified(attempt: &Attempt, next: Next, user_id: i64) -> laravel::Result<()> {
    if !User::find(user_id).await?.is_some_and(|u| u.email_verified_at.is_some()) {
        attempt.delete();
        return Ok(());
    }
    next.run().await
}

pub fn mail_stack() -> MiddlewareGroup {
    MiddlewareGroup::new().with(mail_rate_limit)
}

#[job(retry_for = 1.hours())]
impl SendNewsletter {
    fn middleware(&self) -> impl IntoMiddleware {
        // WHY: Option<M> skips middleware when None; job timeout covers middleware + handle combined
        (skip_unverified(self.user_id), mail_stack())
    }
    async fn handle(self) -> laravel::Result<()> { Ok(()) }
}
```

## Job Chains, Job Batches & `#[callback]`

```rust,ignore
use laravel::queue::{self, Batch, Queueable, callback};

// Sequential chain with failure callback (design jobs to be idempotent!)
queue::chain((
    ProcessPodcast { podcast: podcast.clone(), normalize: true },
    OptimizePodcast { podcast_id: podcast.id },
))
.on_queue("podcasts")
.catch(PodcastFailed { podcast_id: podcast.id })
.await?;

// Parallel batch with then/catch/finally callbacks (can nest chains inside batches & batches inside chains)
let batch_id = queue::batch([
    ImportCsv { import_id, rows: 1..=100 },
    ImportCsv { import_id, rows: 101..=200 },
])
.name("Import CSV")
.allow_failures() // WHY: without this, first permanent failure cancels the batch & prevents queue:retry-batch
.then(ImportFinished { import_id })
.finally(log_import(import_id))
.await?;

#[callback]
async fn log_import(import_id: i64, batch: &Batch) {
    tracing::info!(import_id, total = batch.total_jobs(), failed = batch.failed_jobs(), "done");
}
```

- Inside a job, mutate chains/batches via `attempt.prepend_to_chain(...)`, `attempt.append_to_chain(...)`, `attempt.add_to_batch(...)`, and `attempt.cancel_batch()`. Outside a job, inspect/cancel with `queue::find_batch(batch_id)` (`Batch` derives `Serialize` with `progress`, `total_jobs`, `pending_jobs`, `failed_jobs`, `is_finished`, `is_cancelled`) and `queue::cancel_batch(batch_id)`.
- `#[callback]` runs inline on the worker and is **not retried**; dispatch a job from inside a callback if cleanup needs retries.

## Workers, CLI Operations, Events & Custom Drivers

- **Running workers:** `laravel queue:work [connection] --queue=high,default --concurrency=4 --sleep=3 --max-jobs=1000 --max-time=3600 --stop-when-empty`. Under systemd, set `KillSignal=SIGTERM` and `TimeoutStopSec` > `2 × longest job timeout`.
- **Operations:** `queue:restart`, `queue:pause [conn:]queue` / `queue:continue` (both coordinate via shared cache), `queue:failed`, `queue:retry {id|all}`, `queue:retry-batch {id}`, `queue:forget {id}`, `queue:flush --hours=48`, `queue:clear [conn] --queue=...`, `queue:prune-batches --hours=48`. Inspect depth via `queue::manager().sizes("database", "emails").await?`.
- **Events (`laravel::queue::events`):** `JobProcessed` (`event.job`, `event.duration`, `event.outcome`: `Succeeded | Released | Deleted | Debounced | MissingModels | Retrying | Failed`) and `JobFailed` (`event.error` downcastable to `JobTimedOut`, `MissingModels`, `TooManyAttempts`). Not fired on `sync`.
- **Custom drivers:** Implement `laravel::queue::Driver` (`push`, `reserve`, `clear`) and `ReservedJob` (`queue`, `payload`, `attempts`, `renew`, `delete`, `release` returning `Reservation::Held | Lost`), register via `app.queue().extend("name", ...)` in `ServiceProvider::register`.

## Testing Queues, Chains & Batches

```rust,ignore
use laravel::queue;
use laravel::testing::prelude::*;

#[laravel::test]
async fn queue_and_job_tests(app: Application) -> laravel::Result<()> {
    let queue = queue::fake(); // .only::<T>() or .except::<T>() supported; round-trips serialization

    app.post("/podcasts").json(json!({ "title": "Ep 1" })).await.assert_redirect();

    queue.assert_pushed_where::<ProcessPodcast>(|job| job.queue() == "podcasts");
    queue.assert_chained::<(ProcessPodcast, OptimizePodcast)>();
    queue.assert_batched(|b| b.name() == Some("Import CSV") && b.jobs().len() == 2);
    drop(queue);

    // Direct single-attempt execution (runs middleware, does not retry or call `failed`)
    app.job(ProcessPodcast { podcast, normalize: false })
        .attempt(2)
        .in_batch()
        .await
        .assert_released_after(30.seconds());

    app.callback(ImportFinished { import_id: 7 }).total_jobs(3).then().await?;
    Ok(())
}
```
