# Filesystem Storage & Outgoing HTTP Client (`laravel-rust 0.3.0`)

## 1. Filesystem Storage: Disks & Configuration Matrix

| Disk Type | Config / Feature | Serving & URL Semantics | Production Notes |
| --- | --- | --- | --- |
| `local` (default) | Built-in (`storage/app/private`) | Handler `storage::download` / `response` or signed `temporary_url` | Ephemeral per-container; do not use for shared multi-instance uploads |
| `public` | Built-in (`storage/app/public`) | Publicly served at `/storage`; `disk("public")?.url(...)` | App routes matching `/storage/...` take precedence |
| Custom `LocalDisk` | `LocalDisk::new(dir).mount("/x").public()` | `.mount(...)` alone = temporary URLs only; `.public()` = direct HTTP | Register in `src/config/filesystems.rs` (`#[config::section]`) |
| `LaravelCloudDisk` | Built-in (no `s3` feature needed) | Auto-registered by Cloud dashboard; replaces `local`/`public` by name | Public bucket = public URL; private bucket = signed temp URL (up to 7d) |
| `S3Disk` (`s3`) | Cargo feature `s3` + `AWS_*` env vars | `AWS_URL` for CDN base; `path_style()` for MinIO/R2/Spaces | Never alters bucket ACLs; omits creds to use IAM role chain |
| `ReadThroughDisk` | `ReadThroughDisk::new("s3", "local")` | Reads primary → fallback; writes primary; deletes both | Promotes on fallback hit by default (`.without_promotion()` / `.throw_on_promotion_failure()`) |
| On-demand | `storage::build(LocalDisk::new(dir))?` | Local on-demand has no HTTP mount/URLs; still supports `download` | Useful for CLI commands taking dynamic paths |

### Security, Streaming & Upload Rules

- **Path traversal guard:** All paths are relative to disk root; leading `/` or `..` segments fail with `storage::InvalidPath`.
- **Missing files (`NotFound`):** `storage::get` returning `storage::NotFound` bubbles to `500` by default. When a user supplies the filename, match `Err(e) if e.is::<storage::NotFound>() => Err(laravel::abort(404))`. `storage::download` and `storage::response` return `404` automatically.
- **8 MiB memory cap:** `storage::get` and `storage::json` fail with `storage::TooLarge` above 8 MiB. Raise via `storage::get_with_limit(path, bytes)` or stream with `read_stream` / `write_stream`.
- **Safe uploads:** Validate with `#[validate(required, image, max_kilobytes(2048))]` on `UploadedFile`. Persist with `.store("avatars").disk("public").await?` (random filename + content-sniffed extension) or `.store_as("avatars", format!("{}.{ext}", user.id))` using `form.avatar.extension()`. **Never** use `client_name` as a storage path or trust `storage::mime_type` (filename-inferred) for security checks.

```rust,ignore
use laravel::http::{UploadedFile, client};
use laravel::prelude::*;
use laravel::storage::{self, FileResponse};

#[laravel::input]
#[validate(authenticated)]
pub struct UpdateAvatar {
    #[validate(required, image, max_kilobytes(2048))]
    avatar: UploadedFile,
}

pub async fn update_avatar(
    user: Authenticated<User>,
    Valid(form): Valid<UpdateAvatar>,
) -> laravel::Result<Redirect> {
    // WHY: extension() sniffs file bytes; never trust client_name in store_as.
    let ext = form.avatar.extension().unwrap_or("png");
    form.avatar
        .store_as("avatars", format!("{}.{ext}", user.id))
        .disk("public")
        .await?;
    Ok(Redirect::back())
}

pub async fn download_invoice(
    _user: Authenticated<User>,
    Params(id): Params<u64>,
) -> laravel::Result<FileResponse> {
    // WHY: Route private files through authorized handlers instead of public disks.
    Ok(storage::download(&format!("invoices/{id}.pdf"))?.name("Invoice.pdf"))
}

pub async fn mirror_remote_export() -> laravel::Result<()> {
    // WHY: Stream remote body straight to S3 to bypass the 8 MiB buffer limit.
    let export = client::get("https://partner.example.com/orders.csv")
        .ensure_successful()
        .stream()
        .await?;

    storage::disk("s3")?
        .write_stream("exports/orders.csv", export.chunks())
        .await?;
    Ok(())
}
```

- **Direct browser uploads & cross-disk ops:** Use `storage::temporary_upload_url("incoming/video.mp4", 5.minutes()).await?` (returns `upload.url`, `upload.method`, `upload.headers`) to offload large uploads straight to S3/Cloud. Use `copy`, `move_to`, `copy_to_disk`, `move_to_disk`, `move_to_disk_as` (copies first, deletes source only on success), and `storage::files(dir)?.try_collect().await?` / `all_files` / `make_directory` / `delete_directory`.

---

## 2. Outgoing HTTP Client (`laravel::http::client`)

### Client Configuration & Request Semantics

| Concern | Default / API | Key Behavior & Pitfall |
| --- | --- | --- |
| Shared `Client` | 30s `timeout`, 10s `connect_timeout`, `Laravel-Rust/<ver>` | Register custom shared client via `app.instance(Client::new()...)` in `with_services` (not lazy `singleton`, so boot hooks can use it) |
| Dedicated `Client` | Wrap `Client` in a service struct, register with `app.instance` | Never construct `Client::new()` per request (leaks connection pools); still intercepted by `client::fake()` |
| Reusable template | `client::base_url("https://api.github.com").token(...).accept_json().ensure_successful()` | Returns `PendingRequest`; call `.get("/user")` / `.post(...)` with relative paths |
| Path injection guard | `.url_parameters([("owner", owner), ("repo", repo)])` | Percent-encodes `{name}` as a single segment (`{+name}` unencoded); never `format!` untrusted input into URLs |
| Secret URLs | `.redact_url()` | Strips path from traces, logs, and errors (keeps scheme + host); `Authorization`/`Proxy-Authorization`/`Cookie` are auto-redacted |
| Body & Multipart | `.json(...)`, `.query(...)`, `.form(...)`, `.body(data, ct)`, `.body_file(path, ct)`, `.attach(name, Attachment)` | Forward `UploadedFile` with `.attach("photo", &form.photo)` inside the handler (temp uploads clean up when request ends) |
| Status handling | 4xx/5xx return `Ok(response)` by default | Chain `.ensure_successful()` or call `response.ensure_successful()?`; `response.json::<T>()` and `.text()` are **sync** (body already buffered) |
| Retries & Budget | `.retry(5, Backoff::exponential(200.milliseconds())).timeout(2.seconds()).total_timeout(5.seconds())` | Honors `429`/`503` `Retry-After` if within remaining budget, else fails immediately; filter via `.retry_when(\|err, attempt\| ...)` (1-indexed). Only retry idempotent calls! |
| Transport tuning | `.configure_transport(\|t\| t.redirect(reqwest::redirect::Policy::none()))` | Import `reqwest` from `laravel::http::client::reqwest`; per-request `configure_transport` creates an isolated pool |

### Error Variants, Concurrency & Streaming SSE

`client::Error` has four variants: `Error::Connection(e)` (`e.is_timeout()`), `Error::Status(response)` (`response.status() == 404`), `Error::Decode`, and `Error::Invalid`.

```rust,ignore
use laravel::config::Section;
use laravel::http::client::{self, Backoff, Error, PendingRequest};
use laravel::http::sse::EventStream;
use laravel::prelude::*;
use laravel::stream::{self, StreamExt, TryStreamExt};
use laravel::task;
use serde_json::json;

fn api_client(token: &str) -> PendingRequest {
    client::base_url("https://api.example.com")
        .token(token)
        .accept_json()
        .timeout(2.seconds())
        .retry(3, Backoff::exponential(100.milliseconds()))
        .total_timeout(5.seconds()) // WHY: Caps combined attempts + backoff + Retry-After.
        .retry_when(|err, _attempt| matches!(err, Error::Connection(_)))
        .ensure_successful()
}

pub async fn fetch_bounded(orgs: Vec<&str>) -> laravel::Result<Vec<client::Response>> {
    // WHY: Call .send() to get the Future for task::try_join! or stream::buffered(limit).
    let results: Vec<Result<client::Response, Error>> = stream::iter(orgs)
        .map(|org| {
            client::get("https://api.github.com/orgs/{org}")
                .url_parameters([("org", org)])
                .send()
        })
        .buffered(5)
        .collect()
        .await;

    results.into_iter().collect::<Result<Vec<_>, _>>().map_err(Into::into)
}

pub async fn proxy_ai_sse(openai: Section<OpenAi>) -> laravel::Result<EventStream> {
    // WHY: stream() resolves on headers and applies timeout per chunk, not whole stream.
    let mut events = client::post("https://api.openai.com/v1/chat/completions")
        .token(&openai.key)
        .json(json!({ "model": "gpt-6.2-sol", "stream": true, "messages": [] }))
        .ensure_successful()
        .stream()
        .await?
        .events();

    Ok(EventStream::channel(async move |sender| {
        while let Some(event) = events.try_next().await? {
            if event.data() == "[DONE]" { break; }
            let delta: serde_json::Value = event.json()?;
            if let Some(text) = delta["choices"][0]["delta"]["content"].as_str() {
                sender.send(text).await?;
            }
        }
        Ok(())
    }))
}
```

- **Context inheritance & Logging:** Inside manually spawned tasks, always use `laravel::task::spawn` (never `tokio::spawn`) so the task inherits the app's `Client` and `client::fake()`. Enable outgoing HTTP debug logs via `LOG_LEVEL=info,laravel::http::client=debug`; credentials and query strings are stripped automatically, and OpenTelemetry emits one span + W3C `traceparent` header per retry attempt.
