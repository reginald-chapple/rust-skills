# Responses, Streaming & Error Handling (`laravel-rust 0.3.0`)

## Standard & Custom Responses (`IntoResponse`)

| Return Type | Status / Content-Type | Notes |
| --- | --- | --- |
| `&str` / `String` | `200` `text/plain` | Simplest response |
| `Json<T>` | `200` `application/json` | Models implement `Serialize`; `#[serde(skip)]` hides secrets (`password`, `remember_token`) |
| `Created<T>` / `NoContent` | `201` JSON / `204` empty | From `laravel::http::{Created, NoContent}`; chain `.with_header("location", route!(...)?)` (returns `Response`) |
| `View` / `Html::raw(...)` / `Page` | `200` HTML / Inertia | `view("about", data! { ... })`, `inertia::render("Posts/Show", props! { post })` |
| `(StatusCode, body)` / `.with_status(s)` | Custom status | `.with_status` preserves concrete type on `View` and `Page` |
| `.with_header(k, v)` / `.with_headers([...])` | Replaces existing header | Works on any `IntoResponse` (including custom types) |
| `Redirect` | `302` (`303` on Inertia `PUT`/`PATCH`/`DELETE`) | `Redirect::to(url)`, `Redirect::back()`, `redirect!(posts::show, &post)`, `Redirect::intended(dash::show, ())` |

### Redirect Modifiers

```rust,ignore
// Query params, fragment, flashed session data, custom status
redirect!(posts::show, &post)
    .with_query([("tab", "comments")])
    .with_fragment("reply")
    .with("status", "Post published!") // Session flash (`web` only; for Inertia use `inertia::flash`)
    .status(303)                       // Or `.permanent()` for 301
```

### Files, Generated Downloads & Streaming

- **Private files on disk (`laravel::http::File`):** `File::download("storage/reports/q3.pdf").name("Q3 Report.pdf")` or inline `File::new(...)`. Supports conditional & range requests, resolves relative paths against `APP_BASE_PATH`, returns `404` if missing. Chain `.content_type(...)` when extensionless and `.delete_after_send()` for one-off temp exports.
  - **Path Traversal Guard:** Never construct a `File` path from raw user input—always resolve via typed ID / DB record or filesystem disk.
- **Generated downloads (`laravel::http::Download`):** `Download::new("users.csv", csv)` for small payloads; `Download::try_stream("users.csv", rows)` (with `User::query().cursor().map(...)`) or `Download::stream(...)` for large exports.
- **Chunked text/binary stream (`laravel::http::Streamed`):** `Streamed::channel(async |sender| { sender.send(...).await?; Ok(()) }).content_type("text/markdown")` or `Streamed::new(stream)`. Client disconnect drops closure cleanly; non-disconnect errors report and abort the stream.
- **Streamed JSON (`laravel::http::JsonStream`):** `JsonStream::try_new(User::query().cursor())` (emits `[...]`) or `.key("users")` (emits `{"users":[...]}`). Pairs with `@laravel/stream-react` `useJsonStream`.
- **Server-Sent Events (`laravel::http::sse::{EventStream, Event}`):**

```rust,ignore
use laravel::http::sse::{Event, EventStream};
use laravel::prelude::*;
use serde_json::json;

pub async fn progress(export: Export) -> EventStream {
    // WHY: Make any Session changes BEFORE returning EventStream/Streamed — session saves before body streams.
    EventStream::channel(async move |sender| {
        sender.send(Json(json!({ "percent": export.percent }))).await?;           // Default "update" event
        sender.send(Event::new("export-progress", "done")).await?;                // Named SSE event
        Ok(())
    })
    // Emits final `update` event with `</stream>` by default (override with `.end_with(...)` / `.without_end_event()`).
    // Sends keep-alive comment every 15s while idle.
}
```

- **Custom response types:** Implement `IntoResponse` on a wrapper struct (e.g., `pub struct Accepted<T>(pub T);`) to automatically gain `.with_header`, `.with_headers`, `.with_cookie`, and `.without_cookie`.

---

## Error Handling (`laravel::Error`, `#[derive(Status)]`, `with_errors`)

### Failures (`5xx`) vs. Expected Outcomes (`4xx`)

| Category | Status | Logged / Reported? | Production Client Output (`APP_DEBUG=false`) |
| --- | --- | --- | --- |
| **Failure** | `5xx` (default for unannotated errors & panics) | Yes (`tracing::error!` + `with_errors` reporters) | `"Server Error"` (JSON) / status page (HTML); only `laravel::abort_with(503, "...")` exposes its message |
| **Expected Outcome** | Non-`5xx` (`404`, `403`, `409`, `422`, `429`) | No (skipped by `laravel::report` too) | Error's `#[error(...)]` / `abort!` message in JSON; status phrase in HTML (except `403`, which shows policy denial message) |

### Defining Typed Domain Errors, Context & Aborts

```rust,ignore
use laravel::errors::Status;
use laravel::prelude::*;
use laravel::validation::invalid;

#[derive(Debug, thiserror::Error, Status)]
pub enum PaymentError {
    #[error("The card was declined: {reason}")]
    #[status(402)]
    Declined { reason: String },

    #[error("The receipt couldn't be saved")] // No #[status] -> defaults to 500 Failure
    Receipt(#[from] std::io::Error),
}

// Developer-only context: preserves original type, location, and HTTP status; never shown in prod responses!
let post = Post::find_or_fail(id)
    .await
    .with_context(|| format!("failed loading post `{id}`"))?;

// Ad-hoc aborts, option unwrapping, headers, and post-validation field errors
let user = User::find(id).await?.or_abort(404)?;
laravel::abort_if(post.user_id != user.id, 403)?;
laravel::abort_unless(user.is_admin, 403)?;
return Err(laravel::abort(429).with_header("retry-after", "60"));
invalid!(email => "That email is already invited."); // -> 422 JSON / web redirect with errors + old input
```

- One-off `500` failure (message logged, hidden from prod clients): `laravel::Error::msg("missing header row")`.
- Assign status at return site: `laravel::Error::new(409, BookingConflict)`.
- **Log-and-continue:** `laravel::report(error);` logs with request context and runs reporters without failing the response (no-op for `4xx`).

### Customizing `with_errors` in `src/app.rs`

```rust,ignore
use laravel::http::client;
use laravel::prelude::*;

Application::configure().with_errors(|errors, _config| {
    errors.status::<laravel::db::DatabaseError>(503);       // Map/override foreign crate error status
    errors.dont_report::<client::Error>();                  // Suppress logging/reporters (still renders)
    errors.dont_flash(["ssn", "card.number", "card.cvc"]);  // Keep out of session old input (passwords auto-excluded)
    errors.capture_backtraces(true);                        // Capture 5xx backtraces in prod for error.frames()

    errors.report(|err: &PaymentError| { /* typed reporter */ });
    errors.report_all(|err| { let _frames = err.frames(); });

    // Custom renderer: return Some(Response) WITH status code (otherwise defaults to 200!), or None to fall back.
    errors.render(|err: &PaymentError, request, status| {
        let PaymentError::Declined { reason } = err else { return None };
        if request.wants_json() {
            return Some((status, Json(serde_json::json!({ "message": err.to_string(), "reason": reason }))).into_response());
        }
        Some((status, request.inertia()?.render("Billing/CardDeclined", laravel::inertia::props! { reason => reason })).into_response())
    });

    // Post-process every error response
    errors.respond(|res, _err, _req| res.with_header("cache-control", "no-store"));
})
```

- **Custom Error Pages:** Views at `resources/views/errors/404.html`, `4xx.html`, `5xx.html` (receive `status`, `message`), or Inertia `HandleInertiaRequests::error_page(&self) -> Option<&str> { Some("Error") }`.
- **Inspecting `laravel::Error`:** `.status()`, `.is::<T>()`, `.downcast_ref::<T>()`, `.chain()`, `.location()`, `.frames()`.
- **Testing:** Chain `.assert_error::<PaymentError>()`, `.assert_reported::<client::Error>()`, `.assert_not_reported::<T>()`, and `.assert_nothing_reported()` directly on test responses.
