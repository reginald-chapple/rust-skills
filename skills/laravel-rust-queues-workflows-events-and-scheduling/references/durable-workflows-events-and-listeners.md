# Durable Workflows, Events & Queued Listeners

> Pinned to `laravel-rust 0.3.0` (commit `d1b762b2`).

## Durable Workflows (`laravel::workflow`)

Workflows run on existing queue workers (requiring a connection supporting delayed jobs: `database`, `redis`, or `sqs` standard—**not** SQS FIFO or `sync`). Each advance replays `handle` from the top, returning recorded results for completed steps and executing the next unrecorded step.

### Setup & Migrations

New apps do **not** include workflow tables by default. Add a migration containing only:

```rust,ignore
// database/migrations/2026_01_01_000000_create_workflow_tables.rs
laravel::workflow::tables!();
```

Creates `workflow_runs`, `workflow_steps`, `workflow_waits`, `workflow_resumes`, and `workflow_attributes` (override connection with `DB_WORKFLOW_CONNECTION`, store with `WORKFLOW_STORE`; tests default to `memory`). Schedule recovery and pruning in `src/console/mod.rs`:

```rust,ignore
schedule.command("workflow:recover").every_five_minutes();
schedule.command("workflow:prune").daily();
```

### Defining Workflows, Steps, Retries, Idempotency & Compensation

```rust,ignore
// src/workflows/checkout.rs
use laravel::http::client;
use laravel::prelude::*;
use laravel::queue::Queueable;
use laravel::workflow::{self, Run, workflow};

#[derive(Queueable)]
pub struct Checkout {
    pub order_id: i64, // WHY: prefer IDs over models when rows may mutate while a run sleeps
}

#[workflow(name = "orders.checkout", queue = "workflows")] // WHY: explicit `name` prevents orphaning in-flight runs on refactor
impl Checkout {
    async fn handle(self, run: &Run) -> laravel::Result<()> {
        let receipt = run
            .step("charge card", self.charge_card()) // Pass future WITHOUT `.await`
            .tries(5)
            .backoff([10.seconds(), 1.minutes(), 10.minutes()])
            .timeout(30.seconds())
            .await?;

        run.set_attribute("phase", "fulfillment");

        // Compensating transaction in plain Rust
        if let Err(err) = run.step("book shipping", self.book_shipping(&receipt)).await {
            run.step("refund card", self.refund_card(&receipt)).await?;
            return Err(err);
        }
        Ok(())
    }

    async fn charge_card(&self) -> laravel::Result<Receipt> {
        let step = workflow::current_step(); // Deterministic `step.key()` + 1-based `step.attempt()`
        let res = client::post("https://payments.example.com/charges")
            .header("Idempotency-Key", step.key()) // WHY: guards external APIs if worker crashes before recording
            .await?;
        if res.status() == StatusCode::TOO_MANY_REQUESTS {
            return Err(workflow::retry_after(60.seconds(), CrmBusy));
        }
        if res.status() == StatusCode::PAYMENT_REQUIRED {
            return Err(workflow::fatal(CardDeclined)); // Fails immediately without retrying
        }
        res.json()
    }

    async fn failed(self, error: &laravel::Error) {
        tracing::error!(order_id = self.order_id, %error, "checkout permanently failed");
    }
}
```

### Strict Replay Determinism Rules for `handle`

| Rule | Violation Consequence / Fix |
| --- | --- |
| All I/O inside `run.step(...)` | Awaiting any non-`&Run` future in `handle` fails the run reporting the last step |
| Branch only on inputs & recorded results | Read `laravel::now()` and randomness inside steps (`run.id()` / `run.started_at()` are safe anywhere) |
| Unique step names & wait tokens | Include loop indices (`format!("remind {day}")`); reusing names/tokens fails the run |
| No `task::select!` or `task::spawn` around steps | Use `task::try_join!` for parallel local steps, or `.timeout(span)` on `wait_for`/`inbox.next()` |
| Evolving in-flight workflows | Add/remove steps safely; never rename side-effecting steps; use `#[serde(default)]` / `#[serde(alias)]` on outputs |

### Starting, Uniqueness, Attributes, Purging, Sleeping & Resuming

- **Start options:** `.start().on_connection("redis").on_queue("workflows").delay(1.hours()).unique(key).claim(token).attribute("tenant", "acme").purge_when_finished().await?`.
  - `.unique(key)` returns `Started::New(run_id)` | `Started::Existing(run_id)` | `Started::Pending` (inside `db::transaction`). Key releases on completion/failure/cancel.
  - `.claim(token)` claims ownership at start so early webhooks/batches are buffered instead of returning `Resumed::NotFound`.
  - `.purge_when_finished()` wipes sensitive input/step/final payloads immediately on finish (purged failed runs cannot be retried).
- **Sleeping:** `run.sleep(3.days()).named("grace").await?` or `run.sleep_until(timestamp).await?`.
- **Single wait (`wait_for`) vs. Multi-message (`inbox_for`):**
  - Define typed tokens: `pub fn decision(id: i64) -> workflow::Token<Decision> { Token::new(format!("expenses.{id}.decision")) }`.
  - Wait with timeout: `let d: Option<Decision> = run.wait_for(decision(id)).timeout(3.days()).await?;`.
  - Resume from handler: `workflow::resume(decision(id), Decision::Approved).await?` returns `Resumed::Delivered | NotFound | Pending`. Inspect waiting run via `workflow::waiting_for(token).await?`.
  - **Signed URLs:** `workflow::resume_url(&token, Decision::Approved)?.expires(3.days()).respond(expenses::decided, 42)?` (handler extracts `Resume<Decision>` as final param; invalid/expired signature returns `403`). `workflow::webhook_url(&token)?` accepts JSON POSTs (`202` delivered, `404` not found, `400` invalid JSON). Protect sensitive approvals with `Authenticate` against email link scanners!
  - **Inboxes:** `let mut votes = run.inbox_for::<Vote>(token); while let Some(v) = votes.next().timeout(5.days()).await? { ... }` (max 1,000 reads per inbox; deduplicate by sender ID).
- **Fan-out across workers:** `.claim(token)` at start → `run.step("dispatch", ...)` dispatching `queue::batch(jobs).finally(batch_finished(token))` → `run.wait_for::<bool>(&token).await?`.
- **Inspection & CLI:** `workflow::find(run_id)` (`RunInfo` derives `Serialize`), `workflow::cancel(run_id).reason("...").await?`, `RunId` binds directly to `table.uuid(...)`. CLI: `workflow:list`, `workflow:show {id}`, `workflow:retry {id}`, `workflow:cancel {id}`, `workflow:recover`, `workflow:prune`. Events (`laravel::workflow::events`): `RunCompleted`, `RunFailed`, `RunCancelled`.

## Events & Queued Listeners (`laravel::event`)

```rust,ignore
use laravel::event::{Event, listener};
use laravel::queue::Queueable;

#[derive(Event, Queueable)] // WHY: `Queueable` required when any listener is `#[listener(queued)]`
pub struct OrderPlaced { pub order_id: i64, pub email: String, pub total: i64 }

// Auto-discovered in `app` crate (do NOT also pass to `events.listen(...)` or it runs twice!)
#[listener(queued, queue = "emails", tries = 3, backoff = 1.minutes())]
pub async fn send_receipt(event: Event<OrderPlaced>) -> laravel::Result<()> {
    mail::to(&event.email).send(OrderReceipt { order_id: event.order_id }).await
}

// Listener struct for conditional queueing, failure hooks, middleware, or debouncing
pub struct RewardGiftCard;
#[listener(queued, queue = "rewards", tries = 3)]
impl RewardGiftCard {
    fn should_queue(event: &OrderPlaced) -> bool { event.total >= 5000 }
    async fn handle(event: Event<OrderPlaced>) -> laravel::Result<()> { /* ... */ Ok(()) }
    async fn failed(event: Event<OrderPlaced>, error: &laravel::Error) { tracing::warn!(%error); }
}

// Runs inline INSIDE an enclosing `db::transaction` so errors roll back the transaction
#[listener(at_dispatch)]
pub async fn reserve_stock(event: Event<OrderPlaced>) -> laravel::Result<()> { /* ... */ Ok(()) }
```

- **Dispatching:** `event.dispatch().await?` runs listeners sequentially (first error aborts remaining listeners); `event.dispatch_background()?` spawns an in-process task (no `.await`, errors auto-reported, not crash-durable). Inside `db::transaction`, non-`at_dispatch` listeners wait for commit (failures become `AfterCommitError`).
- **Debounced listeners:** `#[listener(queued, debounce_for = 1.minutes(), max_wait = 5.minutes())]` + `fn debounce_id(event: &Updated<User>) -> i64 { event.model.id }`.
- **Packages / non-`app` crates:** Call `app.events().discover(env!("CARGO_CRATE_NAME"))` in `ServiceProvider::register` (or `with_events`).

## Testing Workflows & Events

```rust,ignore
use laravel::{event::{self, Queued}, queue, testing::prelude::*, workflow};

#[laravel::test]
async fn workflow_and_event_tests(app: Application) -> laravel::Result<()> {
    // 1. Fake workflow starts
    let wf = workflow::fake();
    app.post("/register").json(json!({ "email": "a@b.com" })).await.assert_redirect();
    wf.assert_started_where::<OnboardUser>(|r| r.user_id == 1);
    drop(wf);

    // 2. Drive workflow execution with time travel, stubs & resumes
    let run = app.workflow(ApproveExpense { expense_id: 42 })
        .with_step("ask the manager", ()) // Stubbed step records 0 tries
        .claim("expenses.42.decision")
        .await;
    run.assert_waiting_for("expenses.42.decision");
    run.resume("expenses.42.decision", Decision::Approved).await
        .assert_step_ran("pay out")
        .assert_completed();

    // 3. Test events & queued listeners (do NOT combine event::fake() + queue::fake() when asserting queued listeners!)
    let events = event::fake().only::<OrderPlaced>();
    OrderPlaced { order_id: 1, email: "a@b.com".into(), total: 5000 }.dispatch().await?;
    events.assert_dispatched_times::<OrderPlaced>(1);
    drop(events);

    let q = queue::fake();
    OrderPlaced { order_id: 1, email: "a@b.com".into(), total: 5000 }.dispatch().await?;
    q.assert_pushed_where::<Queued<send_receipt>>(|job| job.queue() == "emails");

    app.listener(send_receipt, OrderPlaced { order_id: 1, email: "a@b.com".into(), total: 5000 }).await?;
    Ok(())
}
```
