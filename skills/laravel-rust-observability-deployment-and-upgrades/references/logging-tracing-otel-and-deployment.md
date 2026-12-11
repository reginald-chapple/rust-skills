# Logging, OpenTelemetry Tracing, Sentry & Production Deployment (`laravel-rust 0.3.0`)

## 1. Structured Logging & Channels

| Env Variable | Default | Production Guidance |
| --- | --- | --- |
| `LOG_LEVEL` / `RUST_LOG` | `info` | `RUST_LOG` overrides `LOG_LEVEL`; supports module filters (`info,app=debug,hyper=warn`) |
| `LOG_FORMAT` | `text` | Set `LOG_FORMAT=json` in production (single-line JSON with `time`, `level`, `message`, `target`, `request`/`job`/`workflow`, `fields`, `context`, and `trace_id`/`span_id` when OTel is on) |
| `LOG_CHANNEL` | `stderr` | Comma-separated: `stderr`, `stdout`, `daily` (`storage/logs/laravel.YYYY-MM-DD.log`, `LOG_DAILY_DAYS=14`); `laravel-cloud-socket` auto-streams on Laravel Cloud |
| `LOG_<CHANNEL>_LEVEL` | `LOG_LEVEL` | Per-channel threshold (`LOG_DAILY_LEVEL=warn`); ignored if channels are configured in `src/config/logging.rs` |

- **Framework targets (quiet at `info`):** `laravel::request` (`info` only in `APP_ENV=local`, `debug` in prod—enable `laravel::request=debug` if no proxy keeps access logs; logs `499` on client disconnect), `laravel::console`, `laravel::queue`, `laravel::http::client`, `laravel::cache`, `laravel::redis`, `laravel::mail`, `laravel::view` (all `debug`), `laravel::workflow` (`warn` on retried step failures).
- **Context & `RequestId`:** Every request runs in a `request` span (`id`, `method`, `path`, `route`) and echoes/generates `X-Request-Id` (extract via `id: RequestId`). Add shared fields via `laravel::context::add` (or `add_hidden` to keep out of logs). Only `5xx` failures and panics log at `error` (`laravel::errors`); `4xx`/validation errors do not.

```rust,ignore
// src/config/logging.rs — per-channel format & level in code
use laravel::config::logging::{LogChannel, LogFormat, Logging};
use laravel::config::{self, Env};

#[config::section]
fn logging(env: &Env) -> Logging {
    Logging {
        channels: vec![
            LogChannel::stderr(),
            LogChannel::daily().level("warn").format(LogFormat::Json),
        ],
        ..Logging::from_env(env)
    }
}
```

## 2. OpenTelemetry Tracing & Sentry Integration

- **OTLP setup:** Add `features = ["opentelemetry"]` to `laravel-rust` in `Cargo.toml` and set:
  - `OTEL_SERVICE_NAME` (defaults to `APP_NAME`), `OTEL_EXPORTER_OTLP_ENDPOINT` (appends `/v1/traces`) or `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` (exact URL), `OTEL_EXPORTER_OTLP_HEADERS` / `OTEL_EXPORTER_OTLP_TRACES_HEADERS`, `OTEL_RESOURCE_ATTRIBUTES`, `OTEL_SDK_DISABLED=true`.
  - **Sampling:** `OTEL_TRACES_SAMPLER=parentbased_traceidratio` + `OTEL_TRACES_SAMPLER_ARG=0.1` (default is `parentbased_always_on`). Always use `parentbased_*` so upstream traces are never split in half.
- **Auto-traced spans & PII redaction:** Laravel auto-traces HTTP requests (excluding `/up`), non-`long_running` commands, jobs, scheduled tasks, ticks, `task::background`, workflow runs/steps, outgoing HTTP attempts (`http.request.resend_count`), SQL queries (literals replaced with `?`), transactions, cache, Redis, mail, and SMS. Failed framework spans export short summaries + `error.type` (never quoting user data), whereas request **paths**, **cache keys**, and your own **log messages** are exported verbatim—never put secrets in them!
- **Custom spans & Context propagation:** Always pass `skip_all` on `#[tracing::instrument(skip_all, fields(user.id = user.id))]` (only `debug` spans and above export; `trace_span!` stays local). W3C `traceparent` / `TRACESTATE` propagates automatically across incoming/outgoing HTTP, queued jobs, scheduled commands, and child processes (`exec`/`shell`). Use `laravel::task::spawn` (never `tokio::spawn`) so spawned tasks inherit the active span.
- **Custom `SdkTracerProvider` caveat:** Registering `logging.tracer_provider(provider)` in `with_logging` replaces `OTEL_*` and runs **before** the Tokio runtime starts—exporters requiring a live Tokio runtime during init (such as OTLP over gRPC) will panic!

```rust,ignore
use laravel::http::RequestId;
use laravel::prelude::*;
use tracing::Instrument;

// WHY: skip_all prevents leaking PII (like user.email) into exported OTel span attributes.
#[tracing::instrument(skip_all, fields(user.id = user.id))]
pub async fn popular_posts(user: &User) -> laravel::Result<Vec<Post>> {
    Post::query()
        .filter(Post::user_id.eq(user.id) & Post::votes.gt(100))
        .order_by(Post::votes.desc())
        .limit(5)
        .get()
        .await
}

pub async fn show(id: RequestId, user: Authenticated<User>) -> laravel::Result<String> {
    // WHY: context::add attaches structured fields to every subsequent log and reported error.
    laravel::context::add("tenant", "acme");
    tracing::info!(user.id = user.id, %user.email, "Loading popular posts");

    let posts = popular_posts(&user)
        .instrument(tracing::info_span!("load_digest", request.id = %id))
        .await?;

    Ok(format!("Request {id}: {} posts", posts.len()))
}
```

```rust,ignore
// src/app.rs — Native Sentry SDK (alternative to OTLP Sentry endpoint)
use laravel::prelude::*;
use sentry::integrations::tracing::{ErrorLayer, LogLayer, SpanLayer};
use tracing_subscriber::Layer;
use tracing_subscriber::filter::LevelFilter;

Application::configure()
    .with_logging(|logging, _| {
        logging
            .layer(SpanLayer::new().with_filter(LevelFilter::DEBUG)) // WHY: Includes DB/cache/Redis child spans.
            .layer(LogLayer::new().with_filter(LevelFilter::INFO))
            .layer(ErrorLayer::new().with_filter(LevelFilter::ERROR));
    })
    .with_services(|app| {
        app.singleton(|_| async {
            Ok(sentry::init(sentry::ClientOptions::new().traces_sample_rate(0.1)))
        });
    })
    // WHY: Boot hook runs after .env loads (picking up SENTRY_DSN); container keeps guard alive to flush on exit.
    .booted(|app| async move { app.resolve::<sentry::ClientInitGuard>().await.map(drop) })
```

## 3. Production Deployment & Runtime Hardening

### Build Artifacts & Required Server Layout

```sh
cargo build --release
npm run build        # or `npm run build:ssr` + INERTIA_SSR=true (+ `node bootstrap/ssr/app.js`)
```

Place next to the release binary (or point `APP_BASE_PATH` at the directory containing them):
- `public/` (including `public/build/` from Vite), `resources/views/`, `storage/` (use Laravel Cloud Object Storage or `s3` for durable uploads across deploys/instances), and `bootstrap/ssr/` (when using SSR).

### Server Tuning, Proxies, Migrations & Background Processes

| Setting / Command | Default / Value | Production Rule |
| --- | --- | --- |
| `APP_ENV`, `APP_DEBUG`, `APP_KEY` | `production`, `false`, unique `base64:...` | **Never** leave `APP_DEBUG=true` (leaks full error/request debug page); generate key via `./app key:generate --show` |
| `SERVER_HOST`, `SERVER_PORT` | `127.0.0.1`, `8000` | Set `SERVER_HOST=0.0.0.0` in containers/VMs (omitted on Laravel Cloud) |
| `SERVER_SHUTDOWN_TIMEOUT` | `20` (seconds) | Must be **shorter** than systemd/K8s kill grace period; in-flight timeouts return `503`, SSE closes immediately, `run_on_shutdown` ticks run last |
| `SERVER_IDLE_TIMEOUT` | `75` (seconds; `0` disables) | Must be **greater** than reverse proxy/LB upstream idle timeout so the proxy never reuses a closing socket |
| `SERVER_MAX_CONNECTIONS` | `8192` (`0` disables) | Includes idle keep-alive + SSE; lower (e.g. `2048`) on 512 MB containers |
| `SERVER_BODY_TIMEOUT` | `60` (seconds; `0` disables) | Slow/stalled request bodies fail with `408`; raise (e.g. `120`) for slow mobile uploads |
| `middleware.trust_proxies(["10.0.0.0/8"])` | Untrusted | Required behind HTTPS load balancers so `request.ip()` and generated `https://` URLs are accurate; point LB health check at `/up` (`200`) |
| `./app migrate --force` | Interactive in prod | Run from **one** instance per deploy before serving traffic |
| `./app queue:work` | Compiled binary | Run under systemd/container supervisor and restart on every deploy |
| `./app schedule:run` & `schedule:interrupt` | Cron `* * * * *` | Use `on_one_runner` + shared `CACHE_STORE` across replicas; run `schedule:interrupt` after deploy if using sub-minute tasks |

- **Laravel Cloud specifics:** Add `cargo build --release` + `npm ci && npm run build` to Build commands and `app migrate --force` to Deploy commands. Enable Cargo feature `sqs` + `QUEUE_CONNECTION=cloud` for managed queues, use Cloud managed Reverb instead of `reverb:start`, and enable the Cloud Scheduler toggle instead of cron.

### Production `.env` Baseline & Proxy Trust

```ini
APP_ENV=production
APP_DEBUG=false
APP_KEY=base64:...
APP_URL=https://example.com
DATABASE_URL=postgres://app:secret@db.internal/example

LOG_CHANNEL=stderr
LOG_FORMAT=json
LOG_LEVEL=info

SERVER_HOST=0.0.0.0
SERVER_PORT=8000
SERVER_SHUTDOWN_TIMEOUT=20
SERVER_IDLE_TIMEOUT=75
SERVER_MAX_CONNECTIONS=8192
SERVER_BODY_TIMEOUT=60

OTEL_SERVICE_NAME=example-app
OTEL_EXPORTER_OTLP_ENDPOINT=http://otel-collector.internal:4318
OTEL_TRACES_SAMPLER=parentbased_traceidratio
OTEL_TRACES_SAMPLER_ARG=0.1
```

```rust,ignore
// src/app.rs — Trusting load balancer / reverse proxy headers
Application::configure()
    .with_middleware(|middleware, _| {
        // WHY: Enables accurate request.ip() and https:// URL generation behind TLS-terminating LBs.
        middleware.trust_proxies(["10.0.0.0/8"]);
    })
```
