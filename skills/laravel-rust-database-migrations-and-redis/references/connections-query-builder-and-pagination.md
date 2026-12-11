# Connections, Raw Queries, Query Builder & Pagination (`laravel-rust 0.3.0`)

## 1. Driver Features, Connections & Read Replicas

| Cargo feature | Schemes | Notes |
| --- | --- | --- |
| `database-postgres` | `postgres://` | Native `Uuid`, `jsonb`, `pgvector`, `RETURNING` on `INSERT`/`UPDATE`/`DELETE` |
| `database-mysql` | `mysql://`, `mariadb://` | Use `mariadb://` for MariaDB dialect (`RETURNING` on `INSERT`/`DELETE`, native vectors in 11.7+) |
| `database-sqlite` | `sqlite://path?mode=rwc` | Supports `journal_mode=wal`, `synchronous=normal`, `busy_timeout`; no row-level locks |

Default pool: 10 max connections (`DB_MAX_CONNECTIONS`), 30s acquire timeout, lazy connect on first query, microsecond `DB_TIME_PRECISION=6` (Laravel truncates before sending so `laravel::now()` never rounds into the future). For PgBouncer transaction pooling, add `statement_cache_capacity=0` to the URL or `.statement_cache_capacity(0)` on `PostgresOptions`.

```rust,ignore
// src/config/database.rs
use laravel::config::database::{ConnectionConfig, Database, Endpoint};
use laravel::config::{self, Env};
use laravel::time::ToSpan;

#[config::section]
fn database(env: &Env) -> Database {
    let mut database = Database::from_env(env);
    database.add_connection(
        "reporting",
        ConnectionConfig::new(env.get::<String>("REPORTING_DATABASE_URL").unwrap_or_default())
            .max_connections(20)
            .acquire_timeout(5.seconds())
            .time_precision(0)
            .initialize("SET search_path TO app, public")
            // WHY: Endpoint::hosts reuses credentials/options from the base URL; Endpoint::new(url) overrides them.
            .read(Endpoint::hosts(["reporting-replica-1", "reporting-replica-2"])),
    );
    database
}
```

- **Read/write routing:** `DB_READ_HOSTS` (comma-separated hosts or full URLs) routes `select`/`select_one`/`scalar`/cursors to random replicas; writes, `*_returning*`, locking queries, and transactions use `DB_WRITE_URL` (or `DATABASE_URL`). `DB_STICKY=true` (default) pins reads to the writer after a write within the same request/job/command.
- **Cross-request read-after-write:** Append `PreventStaleDatabaseReads::new(5.seconds())` (default 2s) to `web` middleware after `StartSession`. Force a single read onto the writer with `.use_write_connection()`, or the rest of the request with `conn.use_write_connection_when_reading(true)`.
- **Scoped & dynamic connections:** `db::using_connection("tenant_42", async { .. })` overrides the default connection for the future and `task::spawn` children (not raw `tokio::spawn`). Inject `DatabaseManager` for `add_connection`/`remove_connection` (keep bounded) or `database.connect(cfg)` for ephemeral unregistered pools that close on drop.

## 2. Raw Queries (`db::query!`), Types & Error Classification

`db::query!` binds `{var}` / `{struct.field}` as parameters (no compile-time schema check), spreads slices with `{...ids}` (errors on empty slice—check first!), and expands bulk rows with `{...users(name, email)}` directly after `VALUES`.

```rust,ignore
use laravel::db::{self, Driver};
use laravel::numeric::Decimal;
use laravel::prelude::*;
use serde::{Deserialize, Serialize};

#[derive(Serialize, Deserialize, db::Json)]
struct Prefs { theme: String }

#[derive(Debug, Newtype)]
struct Email(String);

#[derive(Debug, db::FromRow)]
struct Subscriber {
    id: i64,
    #[db(rename = "email_address")]
    email: Email,
    #[db(json)]
    prefs: Option<Prefs>, // WHY: Both SQL NULL and JSON null decode as None.
}

pub async fn upsert_and_fetch(search: &str, id: i64) -> laravel::Result<Vec<Subscriber>> {
    // WHY: Postgres cannot infer untyped string placeholders inside concat()/IS NULL; add explicit ::text cast.
    let rows = db::query!(
        "SELECT id, email_address, prefs FROM subscribers WHERE email_address ILIKE concat('%', {search}::text, '%')"
    )
    .select_as::<Subscriber>()
    .await?;

    // RETURNING variants: insert_returning_id(), {insert,update,delete}_returning[_all][_as]
    let _updated = db::query!("UPDATE subscribers SET votes = votes + 1 WHERE id = {id} RETURNING id")
        .update_returning_as::<i64>()
        .await?;

    let price: Decimal = "149.99".parse()?; // Parse from string, never float; SQLite NUMERIC is ~15-digit float.
    let _total = (&price * &Decimal::from(2)).round(2);
    Ok(rows)
}
```

- **Custom types:** Derive `Enum` (prelude) for unit enums stored as Serde-named text; derive `db::Json` for data-bearing enums/structs; implement `db::Decode` for custom decoding; use `laravel::str::{Uuid, Ulid}`, `std::net::IpAddr`, and `laravel::time::{Timestamp, civil::{Date, Time, DateTime}}`.
- **Execution methods:** `select`, `select_one`, `select_as`, `select_one_as`, `scalar::<T>`, `select_result_sets`, `insert`, `update`, `delete`, `statement` (DDL), `unprepared` (multi-statement, forbids bindings), `each(async |row| ..)` (holds pool conn), `cursor()` / `cursor_as::<T>()` (`laravel::stream::TryStreamExt`).
- **Error helpers (cross-driver):** `db::is_unique_violation(&err)`, `db::is_foreign_key_violation(&err)`, `db::is_check_violation(&err)`, `db::is_lost_connection(&err)`. Register slow-query logging in `.booted(...)` via `db::listen(|query| ..)` (`QueryInfo` hides binding values by default).

## 3. Transactions, Savepoints & After-Commit Hooks

```rust,ignore
use laravel::db;

pub async fn transfer(from: i64, to: i64, amount: i64) -> laravel::Result<()> {
    // WHY: Retries deadlocks & MySQL/SQLite lock timeouts; closure must be Clone and borrow-only.
    db::transaction_with_attempts(3, async |tx| {
        db::query!(tx, "UPDATE accounts SET balance = balance - {amount} WHERE id = {from}").update().await?;
        db::query!(tx, "UPDATE accounts SET balance = balance + {amount} WHERE id = {to}").update().await?;

        // WHY: Runs after outermost commit & connection release; discarded on rollback.
        // Use a queued job instead if durability across process crashes is required.
        db::after_commit(async move || {
            tracing::info!(from, to, amount, "Transfer committed");
            Ok(())
        })
        .await
    })
    .await
}
```

- Nested `db::transaction` calls create **savepoints**; inner errors roll back only to the savepoint.
- **Transaction hazards:** (1) Queries inside `task::spawn` fail while a transaction is active; (2) write rollback-surviving audit rows on `db::default_connection()?.outside_transaction()`; (3) on MySQL/SQLite, never run queries inside an `each` closure in a transaction (use `select` first); (4) MySQL implicitly commits on DDL; (5) manual `db::begin()` joins ambient queries only inside `tx.scope(async |tx| { .. })`.

## 4. Fluent Query Builder (`db::table`)

Queries are cloneable, reusable values (`active.count().await?` then `active.limit(20).get::<User>().await?`).

| Category | Key Methods | Notes / Pitfalls |
| --- | --- | --- |
| **Reads** | `get`, `first`, `find(id)`, `sole`, `value(col)`, `pluck(col)`, `exists` | `sole` aborts `404` on 0 rows, `500` on >1; tuples decode selected columns in order |
| **Aggregates** | `count()` (`u64`), `avg` (`Option<f64>`), `min`/`max`/`sum` (`Option<T>`) | Repeat aggregate in `having` (Postgres forbids aliases in `HAVING`) |
| **Conditions** | `col("x").eq/ne/lt/le/gt/ge/between/is_in/is_null/is_distinct_from` | Combine with `&`, `|`, `!`; each `.filter(...)` is parenthesized & skips `None` |
| **Text / JSON** | `starts_with`/`ends_with`/`contains`, `like_case_sensitive`, `col("j->a[0]")` | `json_contains` on SQLite rejects JSON objects; `db::any([])` matches 0 rows (`db::all([])` matches all) |
| **Dates** | `date`/`time`/`year`/`month`/`day`, `is_past`/`is_future`/`is_today` | Evaluates in UTC; for user TZ "today", query `[start_of_day, start + 1.day())` |
| **FTS / Vector** | `db::search(["t","b"], q).websearch()`, `.similar_to("emb", &v, 0.4)` | Never pass untrusted input to MySQL `.boolean()`; vector needs `pgvector` or MariaDB 11.7+ |
| **Writes** | `insert(values!{..})`, `insert_get_id`, `insert_or_ignore`, `upsert`, `update`, `increment`/`decrement`, `delete`, `truncate` | Prefer `upsert` over racy `update_or_insert`; `upsert` requires unique index on Postgres/SQLite; use `db::excluded("col")` for computed updates |
| **Locking** | `lock_for_update()`, `shared_lock()`, `skip_locked()`, `no_wait()` | Runs on writer; SQLite ignores row locks—use `transaction_with_attempts` |
| **Streaming** | `chunk_by_id(n, "id")`, `lazy_by_id(n, col("id").desc())`, `chunk(n)`, `cursor()` | Use `chunk_by_id`/`lazy_by_id` when mutating rows in the loop (must select key col) |

```rust,ignore
use laravel::db::{self, AssertSqlSafe, col, values};

// Upsert with computed increment + JSON field update + pessimistic skip-locked claim
db::table("page_views")
    .upsert(
        values! { path: "/", views: 1 },
        ["path"],
        values! { views: col("page_views.views") + db::excluded("views") },
    )
    .await?;

db::table("users").filter(col("id").eq(1)).update(values! { "options->theme": "dark" }).await?;

let job_id: Option<i64> = db::table("exports")
    .filter(col("started_at").is_null())
    .order_by("id")
    .skip_locked()
    .value("id")
    .await?;

// Inspect generated SQL without executing:
let sql = db::table("users").filter(col("votes").gt(100)).to_sql()?;
let _ = AssertSqlSafe("max(created_at)"); // Only for static allowlisted SQL fragments!
```

## 5. Pagination & Inertia Infinite Scroll

| Method | Return type | Queries | Best for |
| --- | --- | --- | --- |
| `paginate(n)` | `Paginator<T>` | Data + `COUNT(*)` | Numbered page links (`total()`, `last_page()`, `on_each_side(k)`) |
| `simple_paginate(n)` | `SimplePaginator<T>` | Data (`LIMIT n+1`) | Large tables needing only Prev/Next |
| `cursor_paginate(n)` | `CursorPaginator<T>` | Indexed seek (`LIMIT n+1`) | Feeds, infinite scroll, deep pages (no drift/duplicates) |

- Always pair `paginate` with an explicit `order_by`. For `cursor_paginate`, order by a unique non-nullable column tuple (e.g. `created_at DESC, id DESC`), and select those columns on `db::table` queries.
- Preserve filters with `.with_query_string()` or `.appends(&filters)` (pair with `#[laravel::query]` so invalid query params are ignored). Use `.page_name("posts")` / `.cursor_name("posts")` when multiple paginators share a page, `.page(opt)` / `.cursor(opt)` for JSON-body paging, and `Paginator::new(items, total, per_page, pagination::current_page())` for manual raw-SQL pagination.

```rust,ignore
use laravel::inertia::{self, Page, props};

pub async fn index() -> Page {
    // WHY: scroll_with defers execution so partial Inertia scroll requests skip unrelated lazy props.
    inertia::render("Posts/Index", props! {
        posts => inertia::scroll_with(async || {
            Post::query()
                .order_by(Post::created_at.desc())
                .order_by(Post::id.desc())
                .cursor_paginate(15)
                .await
        }),
        authors => inertia::lazy(async || User::query().order_by(User::name).get().await),
    })
}
```
