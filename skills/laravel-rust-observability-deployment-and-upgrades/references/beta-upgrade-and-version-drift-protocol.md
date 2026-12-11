# `0.x` Beta Upgrade & Version-Drift Protocol (`laravel-rust 0.3.0`)

## 1. Authoritative Upgrade Workflow (`upgrading-laravel-rust`)

Because `laravel-rust` is a `0.x` beta crate, Cargo's semver rules treat every `0.x` minor bump (`0.1` → `0.2` → `0.3`) as breaking and will not cross minor versions automatically. Always follow this exact sequence:

1. **Record the starting version & detect local patches:**
   ```sh
   cargo pkgid laravel-rust
   ```
   Check whether `laravel-rust` resolves to a `path+file://...` override (`.cargo/config.local.toml`, `.cargo/config.toml`, or `[patch.crates-io]`). Never overwrite an active local patch unless explicitly asked.
2. **Bump `Cargo.toml` and `Cargo.lock`:**
   - Check latest published version: `cargo info laravel-rust`.
   - Same `0.x` minor (e.g. `0.3.0` → `0.3.1`): `cargo update -p laravel-rust`.
   - Across `0.x` minors (e.g. `0.2` → `0.3`): update `version = "0.3"` in `Cargo.toml` **preserving all `features = [...]` and `default-features`**, then run `cargo update -p laravel-rust` and re-confirm with `cargo pkgid laravel-rust`.
3. **Read the newly installed crate's bundled `docs/upgrade.md`:**
   ```sh
   node .agents/skills/writing-laravel-rust-apps/scripts/docs-path.mjs
   ```
   Read `<docs>/upgrade.md` **after** updating `Cargo.lock` so you read the target release's guide, not the old one.
4. **Apply every version section strictly newer than the starting version, oldest to newest:**
   - Search `src/`, `database/`, `tests/`, and `Cargo.toml` using each item's search patterns.
   - Audit behavioral/default changes against `src/app.rs`, `src/config/`, `.env` / `.env.example`, and production settings.
   - Update any local `.agents/skills/` examples that reference changed APIs.
5. **Verify & summarize:**
   ```sh
   cargo fmt
   cargo clippy --all-targets
   cargo test
   cargo run -- route:list
   ```

---

## 2. Verified Release Breaking Changes (`v0.2.0` → `v0.3.0` → `Unreleased`)

### `v0.2.0`: Module-Level `laravel::db::migrations!`

- **Search for:** `migrations!(` across `src/` (especially `src/app.rs` and `ServiceProvider::register`).
- **Change:** Move `migrations!` from expression position to module level so `rust-analyzer` indexes migration files without `E0583` path errors (`laravel::db::schema!("database/schema")` did not change):

```rust,ignore
// Before (v0.1.x)
pub fn configure() -> ApplicationBuilder {
    Application::configure()
        .with_migrations(laravel::db::migrations!("database/migrations"))
}

// After (v0.2.0+)
laravel::db::migrations!(fn migrations = "database/migrations");

pub fn configure() -> ApplicationBuilder {
    Application::configure().with_migrations(migrations())
}
```

- **Behavioral defaults (`v0.2.0`):** Sticky DB connections default to `true` (`DB_STICKY=false` to opt out); zero `Decimal` preserves scale (`"0.00"` vs `"0"`); JSON key byte budget caps at `10 * LimitBody` (`413`); validation error payload caps at 256 KB + 1,000 fields; `laravel::queue::tables!()` indexes `jobs (queue, id)`.

### `v0.3.0`: CSRF `403 TokenMismatch` & Unified `laravel::db` (No `sqlx`)

1. **CSRF mismatch is now `403` + `TokenMismatch` + `X-CSRF-Error: token-mismatch` (not `419 Page Expired`):**
   - **Search for:** `419`, `Page Expired` across `src/`, `tests/`, and frontend JS/TS (`httpException` / `fetch`).
   - Match `TokenMismatch` in `errors.render` (not `status == 419`) so other `403` responses (authorization denials) are not redirected:

```rust,ignore
use laravel::http::middleware::TokenMismatch;
use laravel::prelude::*;

Application::configure().with_errors(|errors, _| {
    errors.render(|_: &TokenMismatch, request, _| {
        // WHY: Limit 303 redirect to Inertia visits so JSON/API clients still get 403.
        if request.header("X-Inertia").is_some() {
            return Some(
                Redirect::back()
                    .status(303)
                    .with("status", "The page expired. Please try again."),
            );
        }
        None
    });
})
```

2. **Unified `laravel::db` replaces `laravel::db::sqlx` and `Any*` / `Backend` types:**
   - **Search for:** `AnyConnection`, `AnyTransaction`, `AnyQuery`, `AnyRow`, `AnyQueryResult`, `AnyResultSet`, `connection_for`, `default_connection_for`, `db::sqlx`, `sqlx::`, `PgConnectOptions`, `MySqlConnectOptions`, `SqliteConnectOptions`, `Backend`.

| Removed (`<= 0.2.x`) | Replacement (`0.3.0+`) |
| --- | --- |
| `AnyConnection` / `AnyTransaction<'_>` / `AnyQuery<'_>` | `laravel::db::Connection` / `Transaction<'_>` / `Query<'_>` |
| `AnyRow` / `AnyQueryResult` / `AnyResultSet` | `laravel::db::Row` / `QueryResult` / `ResultSet` |
| `db::connection_for::<DB>(name)` / `default_connection_for::<DB>()` | `db::connection(name)` / `db::default_connection()` |
| `laravel::db::sqlx::AssertSqlSafe` / `sqlx::Error` | `laravel::db::AssertSqlSafe` / `laravel::db::DatabaseError` (`as_server_error()`) |
| `PgConnectOptions` / `MySqlConnectOptions` / `SqliteConnectOptions` | `laravel::config::database::{PostgresOptions, MySqlOptions, SqliteOptions}` (`SslMode`) |

```rust,ignore
// v0.3.0 Unified DB Migration Pattern (migrations, raw queries, errors & options)
use laravel::config::database::{ConnectionConfig, PostgresOptions, SslMode};
use laravel::db::{self, AssertSqlSafe, DatabaseError, FromRow, Row, Transaction};

pub async fn migrate(tx: &mut Transaction<'_>) -> laravel::Result<()> {
    tx.schema().create("users", |table| {
        table.id();
        table.string("email").unique();
    }).await
}

impl FromRow for Summary {
    fn from_row(row: &Row) -> laravel::Result<Self> {
        Ok(Self { id: row.try_get("id")? })
    }
}

pub async fn query_and_inspect(table: &str) -> laravel::Result<Vec<Row>> {
    let conn = db::default_connection()?;
    // WHY: Raw SQL parameters without type hints need explicit casts (e.g. $1::text) in v0.3.0.
    match conn.query(AssertSqlSafe(format!("SELECT id FROM {table}"))).select().await {
        Ok(rows) => Ok(rows),
        Err(err) => {
            if let Some(db_err) = err.downcast_ref::<DatabaseError>()
                && let Some(server) = db_err.as_server_error()
            {
                tracing::warn!(code = ?server.code, "Database server error");
            }
            Err(err)
        }
    }
}

pub fn pg_config() -> ConnectionConfig {
    ConnectionConfig::postgres(
        PostgresOptions::new()
            .host("db.internal")
            .database("app")
            .ssl_mode(SslMode::VerifyFull)
            .statement_cache_capacity(0), // WHY: Required for transaction-mode poolers like PgBouncer.
    )
}
```

- **Behavioral defaults (`v0.3.0`):**
  - **PostgreSQL prepared statements & raw SQL casts:** Type-aware statement caching retries once on DDL invalidation (`0A000`/`26000`); use `statement_cache_capacity=0` for PgBouncer transaction pooling; raw SQL without type hints (`concat('%', $1, '%')`) needs explicit `$1::text`.
  - **Fallbacks & API 404/405:** `route.fallback(...)` handles only `GET`/`HEAD` (remove `.without_middleware::<PreventRequestForgery>()` workarounds); API routes get automatic JSON `404` and JSON `405`.
  - **Idle connections:** `SERVER_IDLE_TIMEOUT` closes idle sockets after 75s (keep above proxy upstream idle timeout).

### `Unreleased` (Post-`0.3.0` Watchlist): `laravel::str::Ulid` → `ulid` 3

- **Search for:** `Ulid::new(`, `.to_str(`, `.increment()`, `with_source`, `ulid =` in `Cargo.toml`.
- **Changes:** `Ulid::new()` → `Ulid::generate()`; `ulid.to_str(&mut buf)` → `ulid.array_to_str(&mut buf)` (`[u8; 26]`, infallible); `increment()` returns `Result<Ulid, Ulid>`; `with_source` expects `rand` 0.10; direct `ulid` dependency must bump to `"3"` to satisfy `ModelKey`.

---

## 3. Skills-Repo Drift Verification (`check_laravel_drift.sh`)

When maintaining or updating this skills repository against upstream `refs/laravel/rust-framework/docs/`:
1. Run `./scripts/check_laravel_drift.sh` to compare the current upstream docs commit and per-file hashes in `refs/laravel/rust-framework/docs/` against the recorded baseline in `skills/laravel-rust-versions.json`.
2. Any modified or added doc files flag which `skills/laravel-rust-*` guides must be re-verified against the new `0.x` API surface before updating `skills/laravel-rust-versions.json` and the `Version Pin & Drift Guard` banners.
