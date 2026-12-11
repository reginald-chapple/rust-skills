# Subsystem Fakes, Queues, Workflows, HTTP Client & Time Travel (`laravel-rust 0.3.0`)

## 1. Subsystem Fakes Master Table

> **Critical Guard Rule:** Every `fake()` below (except `feature::fake`) returns a RAII guard that restores real behavior when dropped. **Always** bind it (`let mail = mail::fake();`); `let _ = mail::fake();` drops the guard on the same line and silently disables the fake!

| Subsystem | Activation | Key Assertions & Options | Special Behavior |
| --- | --- | --- | --- |
| Queues | `let queue = queue::fake();` (`.only::<J>()` / `.except::<J>()`) | `assert_pushed`, `assert_pushed_where`, `assert_pushed_times`, `assert_not_pushed`, `assert_nothing_pushed`, `assert_chained::<(A, B)>()`, `assert_batched`, `assert_nothing_batched` | Respects DB transactions (records after commit) and round-trips job serialization |
| Workflows | `let wf = workflow::fake();` | `assert_started::<W>()`, `assert_started_where`, `assert_started_times`, `assert_nothing_started` | Tests default to `WORKFLOW_STORE=memory` + `QUEUE_CONNECTION=sync` |
| HTTP Client | `let http = client::fake()` | `.with(pat, resp/seq/cb)`, `.prevent_stray_requests()`, `.allow_stray_requests([..])`, `assert_sent`, `assert_not_sent`, `assert_sent_count`, `assert_nothing_sent`, `recorded()` | Intercepts both shared and dedicated `Client`; runs hooks & retries with zero sleep |
| Mail | `let mail = mail::fake();` | `assert_sent`/`assert_queued`, `_where`, `_times`, `assert_not_sent`, `assert_nothing_sent`, `sent::<T>()`, `queued::<T>()` | Renders templates & reads attachments immediately; `send`/`send_background` = sent, `queue` = queued |
| Notifications | `let n = notification::fake();` | `assert_sent_to::<T>(&u)`, `assert_sent_to_where`, `assert_not_sent_to`, `assert_sent_times`, `assert_nothing_sent` | Blocks notifications from hitting `mail::fake` / `sms::fake`; inspect `sent.queued()`, `sent.mail()`, `sent.sms()`, `sent.message::<Slack>()` |
| Events | `let ev = event::fake();` (`.only::<E>()`) | `assert_dispatched::<E>()`, `assert_dispatched_where`, `assert_dispatched_times`, `assert_not_dispatched`, `assert_nothing_dispatched` | Suppresses listeners and broadcasts; use `broadcast::fake()` alone when testing broadcasts |
| Broadcasting | `let bc = broadcast::fake();` | `assert_broadcasted_where::<E>`, `assert_broadcasted_times`, `assert_nothing_broadcasted`, `broadcast_named("export.progress")` | Keeps event listeners running while recording broadcast channels & payloads |
| File Storage | `let disk = storage::fake("public")?;` | `disk.assert_exists(p).await`, `assert_missing(p).await`, `assert_contents(p, bytes).await` | Replaces any disk (including `s3`) with an isolated empty temp directory |
| Processes | `let p = process::fake()` | `.with(pat, str/result/seq/cb)`, `.prevent_stray_processes()`, `assert_ran`, `assert_ran_in_order`, `assert_ran_where`, `assert_nothing_ran` | Simulate `process::result().timed_out()` or `.failed_to_start(ErrorKind::NotFound)` |
| Feature Flags | `feature::fake(features::f, val);` | `feature::fake_using(features::f, \|u\| u.id == 1)` (no guard handle) | Prefer `feature::fake` over `Lottery::fix` (session GC & `ShareFeatures` consume lottery draws) |

## 2. Testing Jobs, Chains, Batches & Workflows Directly

```rust,ignore
use app::jobs::{ImportCsv, ImportFinished, ProcessPodcast};
use app::workflows::{ApproveExpense, Checkout, Decision, Receipt, decision};
use laravel::testing::prelude::*;

#[laravel::test]
async fn direct_job_and_batch_testing(app: Application) -> laravel::Result<()> {
    let podcast = Podcast::factory().create().await?;

    // WHY: Runs one attempt through real job middleware without retrying or calling failed().
    app.job(ProcessPodcast { podcast })
        .attempt(2)
        .await
        .assert_released_after(30.seconds());

    // Batch job adding follow-up work or cancelling its batch:
    let res = app.job(ImportCsv { rows: 1..=100 }).in_batch().await;
    res.assert_succeeded();
    assert_eq!(res.added_to_batch().len(), 1);

    // Test batch completion callbacks directly with synthetic counts:
    app.callback(ImportFinished { import_id: 7 }).total_jobs(3).then().await?;
    Ok(())
}

#[laravel::test]
async fn workflow_steps_sleeps_waits_and_stubs(app: Application) -> laravel::Result<()> {
    let token = decision(42);

    // WHY: Stubbing a named step avoids mocking its downstream service (records 0 tries).
    let run = app
        .workflow(Checkout { order_id: 1 })
        .with_step("charge card", Receipt { id: "re_1".into() })
        .await;
    run.assert_step_tries("charge card", 0).assert_completed();

    // Wait/resume + timeout testing with isolated clock travel:
    let run = app.workflow(ApproveExpense { expense_id: 42 }).await;
    run.assert_waiting_for(&token);

    run.resume(token, Decision::Approved)
        .await
        .assert_step_ran("pay out")
        .assert_completed();

    // For sleeping workflows: run.assert_sleeping(); app.travel(3.days()); run.advance().await;
    Ok(())
}
```

## 3. HTTP Client Fakes (Sequences, Callbacks, SSE & Strays)

```rust,ignore
use laravel::http::{Method, client};
use laravel::testing::prelude::*;

#[laravel::test]
async fn http_client_retries_and_sse_streaming(app: Application) {
    // WHY: Sequence tests retry logic without sleeping; prevent_stray_requests catches leaks.
    let http = client::fake()
        .with(
            "api.github.com/*",
            client::sequence()
                .push(client::failed_connection())
                .push(503)
                .push(json!({ "login": "taylorotwell" }))
                .when_empty(404),
        )
        .with(
            "api.openai.com/*",
            client::response()
                .header("content-type", "text/event-stream")
                .body("data: {\"choices\":[{\"delta\":{\"content\":\"Hi\"}}]}\n\ndata: [DONE]\n\n"),
        )
        .prevent_stray_requests();

    app.get("/sync-github").await.assert_ok();

    http.assert_sent(|req| {
        req.method() == Method::GET && req.url().contains("api.github.com")
    });
}
```

- **Note:** `client::fake()` intercepts `laravel::http::client` only; third-party SDKs with their own internal HTTP clients bypass it (wrap those in a container service and use `app.swap` instead).

## 4. Swapping Container Services, Console Commands & Time Travel

- **Container doubles (`app.swap` / `app.swap_as`):** Swap concrete services before sending requests (`let stripe = app.swap(Stripe::fake());` returns `Arc<Stripe>`). For trait contracts (`Inject<dyn Geocoder>`), keep an `Arc<FakeGeocoder>` and call `app.swap_as(Arc::clone(&fake) as Arc<dyn Geocoder>);`. Resolve directly in non-HTTP tests with `app.resolve::<Cart>().await`.
- **Console command testing:** Call `app.command("posts:publish 42")` or `app.command_args(["posts:publish", "42", "--force"])`. Assert stdout with `assert_output_contains` and stderr (status messages like `console.success`) with `assert_error_output_contains`. Script interactive prompts in order (`expects_question`, `expects_password`, `expects_confirmation`, `expects_choice`, `expects_multiselect`)—once any prompt is scripted, **every** prompt must be scripted. Simulate Ctrl+C/`SIGTERM` via `.sends_signal(Signal::Interrupt)`. Note commands execute real side effects (e.g., `key:generate` edits `.env`), and `serve` cannot run in tests.
- **Time travel:** Use `app.travel(25.hours())`, `app.travel_to(ts)`, `app.freeze_time()`, `app.freeze_second()` (truncates sub-second precision to match DB columns), and `app.travel_back()`. Always read time via `laravel::now()` in app code (never `SystemTime::now()` or `ZonedDateTime::now()`) so isolated test clocks take effect.

```rust,ignore
use std::sync::{Arc, Mutex};
use app::services::{Stripe, geocoder::{Coordinates, Geocoder}};
use laravel::console::Signal;
use laravel::testing::prelude::*;

#[laravel::test]
async fn service_swaps_commands_and_time_travel(app: Application) -> laravel::Result<()> {
    // 1. Concrete service swap (must occur before requests resolve it):
    let stripe = app.swap(Stripe::fake());
    app.post("/checkout").await.assert_redirect();
    stripe.assert_charged(2_000);

    // 2. Trait contract swap (Inject<dyn Geocoder>):
    let geocoder = Arc::new(FakeGeocoder::default());
    app.swap_as(Arc::clone(&geocoder) as Arc<dyn Geocoder>);
    app.get("/stores?address=Chicago").await.assert_ok();

    // 3. Scripted interactive console command & signal trap:
    app.command("user:create")
        .expects_question("What is the user's name?", "Taylor")
        .expects_question("What is their email address?", "taylor@laravel.com")
        .expects_password("Choose a password", "secret-password")
        .expects_confirmation("Create the user?", true)
        .await
        .assert_successful()
        .assert_error_output_contains("User created.");

    app.command("posts:prune")
        .sends_signal(Signal::Interrupt)
        .await
        .assert_exit_code(130);

    // 4. Isolated per-test clock travel:
    let invite = app.post("/invitations").await;
    let link = invite.json()["link"].as_str().unwrap().to_owned();
    app.travel(25.hours());
    app.get(&link).await.assert_forbidden();

    Ok(())
}
```
