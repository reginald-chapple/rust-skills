# `sqlx 0.8` Pool Tuning, `.sqlx/` Offline CI, `on_constraint`, Idempotency & `#[sqlx::test]`

Distilled from **Palmieri's *Zero To Production In Rust* (`idempotency/`, `telemetry.rs`, `tests/api/helpers.rs`)**, **`axum-quickstart`**, and **Launchbadge's `realworld-axum-sqlx` (`ResultExt::on_constraint`)**.

## 1. Hardened `PgPoolOptions`, `.sqlx/` Offline Cache & `on_constraint` Mapping

### Production `PgPoolOptions` & `rustls` Configuration

```toml
# Cargo.toml — pure-Rust `rustls` TLS (`openssl-sys`-free!) + compile-time macros + migrations
sqlx = { version = "0.8", default-features = false, features = [
    "runtime-tokio-rustls", "postgres", "macros", "migrate", "uuid", "time"
] }
```

```rust,ignore
use std::time::Duration;
use sqlx::{PgPool, postgres::{PgConnectOptions, PgPoolOptions, PgSslMode}};

pub fn build_pg_pool(opts: PgConnectOptions) -> PgPool {
    let hardened_opts = opts
        .ssl_mode(PgSslMode::VerifyFull)
        .application_name("orders-api");

    PgPoolOptions::new()
        .max_connections(25)                      // Size to `(PG max_connections - superuser_reserved) / replicas`
        .min_connections(2)
        .acquire_timeout(Duration::from_secs(3))  // Fail fast -> HTTP 503 + `Retry-After` instead of 30s pileups!
        .idle_timeout(Duration::from_secs(300))
        .max_lifetime(Duration::from_secs(1800))
        .connect_lazy_with(hardened_opts)
}
```

### Offline `.sqlx/` Query Verification & Named Constraint Translation

1. **Offline CI (`SQLX_OFFLINE=true`):** Run `cargo sqlx prepare --workspace` locally whenever SQL queries or `migrations/` change, commit `.sqlx/`, and gate PRs with `cargo sqlx prepare --check --workspace` so `sqlx::query!` / `query_as!` remain 100% type-checked in DB-less lint containers.
2. **Named Constraint Extension (`realworld-axum-sqlx` pattern):** Translate specific unique/FK constraints cleanly without turning unexpected connection errors into `409`s:

```rust,ignore
pub trait SqlxResultExt<T> {
    fn on_constraint(
        self,
        constraint_name: &str,
        map_conflict: impl FnOnce() -> ApiError,
    ) -> Result<T, ApiError>;
}

impl<T> SqlxResultExt<T> for Result<T, sqlx::Error> {
    fn on_constraint(
        self,
        constraint_name: &str,
        map_conflict: impl FnOnce() -> ApiError,
    ) -> Result<T, ApiError> {
        self.map_err(|err| match &err {
            sqlx::Error::Database(db_err) if db_err.constraint() == Some(constraint_name) => {
                map_conflict()
            }
            _ => ApiError::Sqlx(err),
        })
    }
}
```

---

## 2. Transactional `Idempotency-Key` Protocol (`zero2prod` Ch. 11)

Retrying a timed-out `POST /v1/payments` or `POST /v1/orders` **must not charge or create twice**. Pair a validated `IdempotencyKey` Value Object with an atomic PostgreSQL claim:

```sql
CREATE TABLE idempotency_records (
    actor_id             UUID        NOT NULL,
    idempotency_key      TEXT        NOT NULL,
    request_sha256       BYTEA       NOT NULL, -- Detects key reuse across different request payloads (`422`)!
    response_status_code SMALLINT    NULL,     -- NULL while initial request transaction is in flight
    response_body        BYTEA       NULL,
    created_at           TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    PRIMARY KEY (actor_id, idempotency_key)
);
```

- **Claim inside `tx = pool.begin().await?`:**
  `INSERT INTO idempotency_records (actor_id, idempotency_key, request_sha256) VALUES ($1, $2, $3) ON CONFLICT DO NOTHING`:
  - `rows_affected() == 1` → **`StartProcessing(tx)`**: execute domain writes on `&mut *tx`, `UPDATE idempotency_records SET response_status_code = $4, response_body = $5`, and `tx.commit().await?`!
  - `rows_affected() == 0` → Roll back empty `tx` and read existing row:
    - If `request_sha256 != current_sha256` → **`422 Unprocessable Content`** (client reused same key for a different payload!).
    - If `response_status_code IS NULL` → **`409 Conflict`** (concurrent duplicate still in flight!).
    - Otherwise → replay saved `(response_status_code, response_body)` verbatim!

```rust
//! Validated `IdempotencyKey` Value Object and deterministic duplicate/payload-mismatch classifier.

/// Bounded, printable-ASCII `Idempotency-Key` Value Object (`1..=64` visible ASCII chars, `zero2prod` pattern).
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct IdempotencyKey(String);

impl IdempotencyKey {
    /// Parses a non-empty visible-ASCII `Idempotency-Key` (`<= 64` bytes to prevent index/header abuse).
    ///
    /// # Errors
    ///
    /// Returns `Err` if `raw` is empty, exceeds `64` bytes, or contains control/non-ASCII characters.
    ///
    /// # Examples
    ///
    /// ```
    /// # use tier5_http_sqlx_demo::IdempotencyKey;
    /// let key = IdempotencyKey::parse("ord_2026_9f81c3a0")?;
    /// assert_eq!(key.as_str(), "ord_2026_9f81c3a0");
    /// assert!(IdempotencyKey::parse("").is_err());
    /// assert!(IdempotencyKey::parse("bad\nheader").is_err());
    /// # Ok::<(), &'static str>(())
    /// ```
    pub fn parse(raw: &str) -> Result<Self, &'static str> {
        if raw.is_empty() || raw.len() > 64 {
            return Err("idempotency key must be 1..=64 ASCII bytes");
        }
        if !raw.bytes().all(|b| (0x21..=0x7E).contains(&b)) {
            return Err("idempotency key must contain visible printable ASCII without whitespace");
        }
        Ok(Self(String::from(raw)))
    }

    /// Returns the validated key slice.
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

/// Stored row snapshot used to decide how a duplicate `Idempotency-Key` request must be answered.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StoredIdempotencyRow {
    /// SHA-256 digest of the original request body bound to this key.
    pub request_sha256: [u8; 32],
    /// Saved `(status_code, body)` once committed, or `None` if an earlier request is still in flight.
    pub saved_response: Option<(u16, Vec<u8>)>,
}

/// Resolution for an `ON CONFLICT DO NOTHING` hit on `(actor_id, idempotency_key)`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DuplicateKeyResolution {
    /// Replays the exact committed HTTP status and body.
    Replay {
        /// Saved HTTP status code.
        status: u16,
        /// Saved HTTP payload bytes.
        body: Vec<u8>,
    },
    /// Concurrent request with identical key + body is still executing (`409 Conflict` + retry).
    ConcurrentInFlight,
    /// Client illegally reused the same `Idempotency-Key` with a different request payload (`422`)!
    PayloadMismatch,
}

/// Resolves an existing [`StoredIdempotencyRow`] against `incoming_request_sha256`.
///
/// # Examples
///
/// ```
/// # use tier5_http_sqlx_demo::{DuplicateKeyResolution, StoredIdempotencyRow, resolve_duplicate_idempotency};
/// let row = StoredIdempotencyRow {
///     request_sha256: [0x11; 32],
///     saved_response: Some((201, b"{\"id\":42}".to_vec())),
/// };
/// assert!(matches!(
///     resolve_duplicate_idempotency(&row, &[0x11; 32]),
///     DuplicateKeyResolution::Replay { status: 201, .. }
/// ));
/// assert_eq!(
///     resolve_duplicate_idempotency(&row, &[0x99; 32]),
///     DuplicateKeyResolution::PayloadMismatch
/// );
/// ```
#[must_use]
pub fn resolve_duplicate_idempotency(
    existing: &StoredIdempotencyRow,
    incoming_request_sha256: &[u8; 32],
) -> DuplicateKeyResolution {
    if &existing.request_sha256 != incoming_request_sha256 {
        return DuplicateKeyResolution::PayloadMismatch;
    }
    match &existing.saved_response {
        Some((status, body)) => DuplicateKeyResolution::Replay {
            status: *status,
            body: body.clone(),
        },
        None => DuplicateKeyResolution::ConcurrentInFlight,
    }
}
```

---

## 3. Propagating `tracing::Span` Across `spawn_blocking` & Ephemeral-DB Tests

1. **`spawn_blocking_with_tracing` (`zero2prod` `telemetry.rs`):** `tokio::task::spawn_blocking` runs on a separate OS thread pool that **loses the active thread-local `tracing::Span`** unless explicitly captured! Always wrap blocking CPU work (Argon2id hashing, PDF/image codecs):
   ```rust,ignore
   pub fn spawn_blocking_with_tracing<F, R>(f: F) -> tokio::task::JoinHandle<R>
   where
       F: FnOnce() -> R + Send + 'static,
       R: Send + 'static,
   {
       let current_span = tracing::Span::current();
       tokio::task::spawn_blocking(move || current_span.in_scope(f))
   }
   ```
2. **Ephemeral Database Integration Tests (`#[sqlx::test]` + `tower::ServiceExt::oneshot`):**
   - `#[sqlx::test(migrations = "./migrations")] async fn create_order_is_idempotent(pool: PgPool)` provisions an isolated temporary database, runs all migrations, passes a fresh `PgPool` into `build_router(AppState { db: pool, .. })`, exercises full HTTP requests via `router.clone().oneshot(req).await?`, and drops the database on completion—zero port collisions and zero shared-state flakiness across parallel `cargo test` threads!
