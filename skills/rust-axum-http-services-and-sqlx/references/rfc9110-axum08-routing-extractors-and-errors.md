# RFC 9110 HTTP Semantics, `axum 0.8` Routing, Extractors, `IntoResponse` & Middleware

Distilled from **IETF RFC 9110 (STD 97)**, **`axum-quickstart` (`axum 0.8`)**, and **Launchbadge's `realworld-axum-sqlx` (`http/error.rs`)**.

## 1. IETF RFC 9110 HTTP Contract Matrix for Rust APIs

| Situation | RFC 9110 Status & Section | Mandatory / Companion Headers | Common Rust API Mistake to Avoid |
| :--- | :--- | :--- | :--- |
| **Resource created (`POST`)** | **`201 Created`** (`§15.3.2`) | **`Location: /v1/orders/{id}`** + `ETag` | Returning `200 OK` without canonical URI |
| **Async job accepted** | **`202 Accepted`** (`§15.3.3`) | `Location: /v1/jobs/{job_id}` | Blocking HTTP connection for 60s background work |
| **Delete / empty update** | **`204 No Content`** (`§15.3.5`) | Zero-byte body | Returning `200` with `""` and `Content-Type: application/json` (invalid JSON!) |
| **Missing / invalid credentials** | **`401 Unauthorized`** (`§15.5.2`, `§11.6.1`) | **`WWW-Authenticate: Bearer`** | Omitting `WWW-Authenticate` or returning `403` for unauthenticated callers |
| **Authenticated but lacking permission** | **`403 Forbidden`** (`§15.5.4`) | *(Or `404` when hiding tenant resource existence!)* | Returning `401` (triggers infinite client re-login loops!) |
| **Uniqueness / state conflict** | **`409 Conflict`** (`§15.5.10`) | Current version hint / problem JSON | Returning `500` on Postgres `23505` unique violation |
| **Stale optimistic-lock write (`PUT`/`PATCH`)** | **`412 Precondition Failed`** (`§13.1.1`, `§15.5.13`) | Client sent `If-Match: "v3"`, server at `"v4"` | Blindly overwriting concurrent edits ("lost update" bug!) |
| **Syntactic JSON ok, domain validation failed** | **`422 Unprocessable Content`** (`§15.5.21`) | Structured field-level problem details | Returning `400` without telling client which field failed |
| **Rate limit / overload shedding** | **`429`** / **`503`** (`§15.5.22`, `§15.6.4`) | **`Retry-After: <seconds>`** (`§10.2.3`) | Dropping sockets silently without backoff guidance |

---

## 2. `axum 0.8` Router, `FromRef` `AppState`, Body-Last Extractors & `SIGTERM` Shutdown

```rust,ignore
// Production `axum 0.8` router + `tower::ServiceBuilder` + dual `SIGINT`/`SIGTERM` shutdown:
use std::{sync::Arc, time::Duration};
use axum::{
    Json, Router,
    extract::{FromRef, Path, State},
    http::{HeaderMap, StatusCode, header::LOCATION},
    response::IntoResponse,
    routing::{get, post},
};
use sqlx::PgPool;
use tower::ServiceBuilder;
use tower_http::{limit::RequestBodyLimitLayer, timeout::TimeoutLayer, trace::TraceLayer};

/// Cheaply `Clone`able DI container (`PgPool` is already an `Arc` internally!).
#[derive(Clone)]
pub struct AppState {
    pub db: PgPool,
    pub config: Arc<ServiceConfig>,
}

/// `FromRef` lets handlers extract `State(db): State<PgPool>` without coupling to all of `AppState`!
impl FromRef<AppState> for PgPool {
    fn from_ref(state: &AppState) -> Self {
        state.db.clone()
    }
}

pub fn build_router(state: AppState) -> Router {
    Router::new()
        .route("/healthz", get(|| async { StatusCode::NO_CONTENT }))
        // Axum 0.8 route syntax: `{id}` and `{*wildcard}` (NEVER `:id` or `*wildcard`!)
        .route("/v1/items", post(create_item))
        .route("/v1/items/{id}", get(get_item).put(replace_item))
        .layer(
            // `ServiceBuilder` runs requests TOP-TO-BOTTOM:
            ServiceBuilder::new()
                .layer(TraceLayer::new_for_http())
                .layer(TimeoutLayer::new(Duration::from_secs(15)))
                .layer(RequestBodyLimitLayer::new(1024 * 1024)), // 1 MiB cap (`SVC-4`)
        )
        .with_state(state)
}

/// Notice extractor order: `FromRequestParts` (`State`, `Path`, `HeaderMap`) FIRST, body `Json` LAST!
async fn replace_item(
    State(db): State<PgPool>,
    Path(id): Path<uuid::Uuid>,
    headers: HeaderMap,
    Json(payload): Json<UpdateItemDto>,
) -> Result<impl IntoResponse, ApiError> {
    // ... validate `If-Match`, update row in `db`, return `(StatusCode::OK, [("etag", new_etag)], Json(dto))`
    todo!()
}

/// Drains in-flight requests cleanly on both local Ctrl-C and Kubernetes/systemd `SIGTERM`.
pub async fn shutdown_signal() {
    let ctrl_c = async {
        let _ = tokio::signal::ctrl_c().await;
    };
    #[cfg(unix)]
    let terminate = async {
        if let Ok(mut sig) = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::terminate()) {
            sig.recv().await;
        }
    };
    #[cfg(not(unix))]
    let terminate = core::future::pending::<()>();

    tokio::select! {
        () = ctrl_c => tracing::info!("SIGINT received, draining in-flight HTTP requests"),
        () = terminate => tracing::info!("SIGTERM received, draining in-flight HTTP requests"),
    }
}
```

---

## 3. Verifiable RFC 9110 Strong `ETag` / `If-Match` Guard & Redacted `ApiProblem` Envelope

Per **RFC 9110 §8.8.3 & §13.1.1**, `If-Match` **must** use the **strong comparison** function: two entity-tags match **only** if neither is weak (`W/"..."`) and their opaque-tags match character-for-character! And per `SVC-14`, `500` responses must redact internal database errors while preserving `WWW-Authenticate` on `401`:

```rust
//! RFC 9110 §8.8.3 / §13.1.1 strong `ETag` `If-Match` precondition evaluator and redacted HTTP error mapper.

/// Strong or weak RFC 9110 entity-tag parsed from an `ETag` or `If-Match` header.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EntityTag<'a> {
    weak: bool,
    opaque_tag: &'a str,
}

impl<'a> EntityTag<'a> {
    /// Parses `"opaque"` (strong) or `W/"opaque"` (weak) per RFC 9110 §8.8.3.
    #[must_use]
    pub fn parse(raw: &'a str) -> Option<Self> {
        let trimmed = raw.trim();
        let (weak, quoted) = if let Some(rest) = trimmed.strip_prefix("W/") {
            (true, rest)
        } else {
            (false, trimmed)
        };
        let inner = quoted.strip_prefix('"')?.strip_suffix('"')?;
        // RFC 9110 `etagc` forbids embedded `"` inside the opaque tag:
        if inner.contains('"') {
            return None;
        }
        Some(Self {
            weak,
            opaque_tag: inner,
        })
    }

    /// RFC 9110 §8.8.3.2 **Strong Comparison**: both tags MUST NOT be weak and MUST match byte-for-byte.
    #[must_use]
    pub fn strong_eq(&self, other: &Self) -> bool {
        !self.weak && !other.weak && self.opaque_tag == other.opaque_tag
    }
}

/// Evaluates an RFC 9110 §13.1.1 `If-Match` precondition header against `current_strong_etag`.
///
/// Returns `Ok(())` when the write may proceed, or `Err(412)` (`Precondition Failed`) when stale/weak!
///
/// # Errors
///
/// Returns `Err(412)` when `if_match_header` fails strong comparison against `current_strong_etag`.
///
/// # Examples
///
/// ```
/// # use tier5_http_sqlx_demo::verify_if_match_strong;
/// assert_eq!(verify_if_match_strong(r#""rev-7""#, r#""rev-7""#), Ok(()));
/// assert_eq!(verify_if_match_strong(r#""rev-6", "rev-7""#, r#""rev-7""#), Ok(()));
/// // Stale revision -> HTTP 412 Precondition Failed (prevents lost updates!):
/// assert_eq!(verify_if_match_strong(r#""rev-6""#, r#""rev-7""#), Err(412));
/// // Weak tag `W/"rev-7"` MUST fail `If-Match` strong comparison per RFC 9110 §13.1.1!
/// assert_eq!(verify_if_match_strong(r#"W/"rev-7""#, r#""rev-7""#), Err(412));
/// ```
pub fn verify_if_match_strong(
    if_match_header: &str,
    current_strong_etag: &str,
) -> Result<(), u16> {
    let current = EntityTag::parse(current_strong_etag).ok_or(412_u16)?;
    if if_match_header.trim() == "*" {
        return if current.weak { Err(412) } else { Ok(()) };
    }
    let matched = if_match_header
        .split(',')
        .filter_map(EntityTag::parse)
        .any(|candidate| candidate.strong_eq(&current));
    if matched { Ok(()) } else { Err(412) }
}

/// Redacted HTTP response envelope constructed by `IntoResponse` (`RFC 9110` + `SVC-14`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RedactedHttpEnvelope {
    /// Numeric RFC 9110 status code.
    pub status: u16,
    /// Mandatory protocol headers (`("www-authenticate", "Bearer")`, `("retry-after", "5")`).
    pub headers: Vec<(&'static str, String)>,
    /// Client-safe message (NEVER contains raw SQL, stack traces, or internal hostnames!).
    pub public_message: &'static str,
}

/// Application error hierarchy demonstrating strict internal-vs-public separation for `IntoResponse`.
#[derive(Debug)]
pub enum ServiceHttpError {
    /// Missing or invalid bearer credentials (`401` + `WWW-Authenticate`).
    Unauthorized,
    /// Resource version conflict (`409`).
    Conflict(&'static str),
    /// Downstream overload (`503` + `Retry-After`).
    Overloaded {
        /// Recommended client backoff in seconds.
        retry_after_secs: u32,
    },
    /// Internal SQL / infrastructure failure (logged internally, redacted to generic `500`!).
    InternalDatabaseError(String),
}

impl ServiceHttpError {
    /// Maps domain/infrastructure failures into a client-safe [`RedactedHttpEnvelope`].
    ///
    /// # Examples
    ///
    /// ```
    /// # use tier5_http_sqlx_demo::ServiceHttpError;
    /// let auth_env = ServiceHttpError::Unauthorized.to_public_envelope();
    /// assert_eq!(auth_env.status, 401);
    /// assert_eq!(auth_env.headers, vec![("www-authenticate", String::from("Bearer"))]);
    ///
    /// let db_env = ServiceHttpError::InternalDatabaseError(
    ///     String::from("ERROR: relation \"secret_payroll_v2\" violates constraint")
    /// ).to_public_envelope();
    /// assert_eq!(db_env.status, 500);
    /// assert_eq!(db_env.public_message, "internal server error"); // Zero schema leak!
    /// ```
    #[must_use]
    pub fn to_public_envelope(&self) -> RedactedHttpEnvelope {
        match self {
            Self::Unauthorized => RedactedHttpEnvelope {
                status: 401,
                headers: vec![("www-authenticate", String::from("Bearer"))],
                public_message: "authentication required",
            },
            Self::Conflict(msg) => RedactedHttpEnvelope {
                status: 409,
                headers: Vec::new(),
                public_message: msg,
            },
            Self::Overloaded { retry_after_secs } => RedactedHttpEnvelope {
                status: 503,
                headers: vec![("retry-after", retry_after_secs.to_string())],
                public_message: "service temporarily overloaded",
            },
            Self::InternalDatabaseError(_sensitive_sql_detail) => {
                // In Axum `IntoResponse`: `tracing::error!(error = %_sensitive_sql_detail, "database failure");`
                RedactedHttpEnvelope {
                    status: 500,
                    headers: Vec::new(),
                    public_message: "internal server error",
                }
            }
        }
    }
}
```
