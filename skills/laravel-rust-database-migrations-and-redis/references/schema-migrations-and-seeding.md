# Schema Builder, Forward-Only Migrations & Seeding (`laravel-rust 0.3.0`)

## 1. Migration Lifecycle, Registration & Forward-Only Rule

- **Forward-only:** `laravel-rust` migrations have **no `down` function or rollback command**. Once a migration has run in any shared or production environment, **never edit or rename it** (edited files will not re-run; renamed files will run a second time). Undo or modify deployed schema changes with a new forward migration.
- **Compile-time embedding:** Migrations live directly in `database/migrations/` (subdirectories are not scanned) and compile into the binary. Always watch both `database/migrations` and `database/schema` in `build.rs` so Cargo recompiles when files are added or deleted.

```rust,ignore
// src/app.rs
use laravel::Application;
use laravel::foundation::ApplicationBuilder;

laravel::db::migrations!(fn migrations = "database/migrations");

pub fn configure() -> ApplicationBuilder {
    Application::configure()
        .with_migrations(migrations())
        .with_schema(laravel::db::schema!("database/schema"))
}

// build.rs
fn main() {
    println!("cargo::rerun-if-changed=database/migrations");
    println!("cargo::rerun-if-changed=database/schema");
}
```

- **Package migrations:** Register inside a `ServiceProvider::register` via `app.migrations().add(migrations());` (path relative to the package's `Cargo.toml`, with its own `build.rs`).
- **Transactional vs. non-transactional:**
  - `pub async fn migrate(tx: &mut Transaction<'_>) -> laravel::Result<()>` wraps DDL + the `migrations` table insert in a single transaction (clean rollback on Postgres/SQLite; MySQL/MariaDB implicitly commit on DDL, so keep one table change per migration on MySQL/MariaDB).
  - `pub async fn migrate(db: &Connection) -> laravel::Result<()>` opts out of transactions—required for PostgreSQL `.online()` (`CREATE INDEX CONCURRENTLY`) and batched data backfills. Make non-transactional migrations **idempotent** (`DROP INDEX CONCURRENTLY IF EXISTS ...`) because retries re-run from the top.
- **Framework table macros:** Use single-line migrations for framework tables instead of hand-writing DDL:

| Macro | Creates |
| --- | --- |
| `laravel::cache::tables!()` | `cache`, `cache_locks` |
| `laravel::feature::table!()` | `features` |
| `laravel::queue::tables!()` | `jobs`, `failed_jobs`, `job_batches`, `job_batch_jobs` |
| `laravel::session::table!()` | `sessions` |
| `laravel::workflow::tables!()` | Five `workflow_*` tables |

## 2. Schema Builder Blueprint Reference

Each `tx.schema()` call runs when awaited; call `tx.schema()` again per statement, or `.to_sql()` to inspect DDL without running it.

### Column Types & Rust Mapping

| Blueprint method | Rust type (`Option<T>` if `.nullable()`) | Notes |
| --- | --- | --- |
| `id()`, `foreign_id`, `*integer` | `i64` (or smaller int) | `id()` = auto-incrementing big int PK named `id` |
| `float`, `double` | `f64` | `.precision(n)` sets float bits |
| `decimal(name, total, places)` | `laravel::numeric::Decimal` | On SQLite, high-precision decimals should use text |
| `boolean` | `bool` | Columns are `NOT NULL` by default |
| `char`, `string`, `*text`, `enumeration(n, [...])` | `String` | `string` defaults to 255 chars; customize via `.length(n)` |
| `json`, `jsonb` | `serde_json::Value` / `db::Json` | Only Postgres distinguishes `jsonb` |
| `date`, `time`, `time_tz` | `civil::Date`, `civil::Time` | Only Postgres stores TZ on `time_tz` |
| `date_time` | `civil::DateTime` | Wall-clock time without TZ |
| `timestamp`, `timestamps()`, `soft_deletes()`, `*_tz` | `laravel::time::Timestamp` | Laravel writes UTC; `.precision(n)` must be `>=` connection `DB_TIME_PRECISION` |
| `uuid`/`foreign_uuid`, `ulid`/`foreign_ulid` | `str::Uuid`, `str::Ulid` | `morphs`/`uuid_morphs`/`ulid_morphs` + `nullable_*` add `{n}_type`+`{n}_id`+index |
| `binary`, `ip_address`, `vector(name, dims)` | `Vec<u8>`, `IpAddr`, `db::Vector` | `remember_token()` = nullable 100-char `remember_token` |

### Modifiers, Indexes, Foreign Keys & Constraints

```rust,ignore
// database/migrations/2026_10_27_143000_create_posts_table.rs
use laravel::db::{Driver, Transaction, col};

pub async fn migrate(tx: &mut Transaction<'_>) -> laravel::Result<()> {
    if tx.driver() == Driver::Postgres {
        tx.schema().ensure_vector_extension().await?; // WHY: pgvector extension; MariaDB 11.7+ is built-in.
    }

    tx.schema()
        .create("posts", |table| {
            table.id();
            // WHY: Chain column modifiers (.nullable()) BEFORE .constrained() / .references().
            table.foreign_id("user_id").constrained().cascade_on_delete();
            table.foreign_id("reviewer_id").nullable().references("users").null_on_delete();
            table.string("title");
            table.string("slug").unique();
            table.integer("price");
            table.integer("quantity");
            table.integer("total").stored_as(col("price") * col("quantity"));
            table.vector("embedding", 1536).index(); // Creates cosine-distance HNSW / MariaDB VECTOR INDEX.
            table.timestamp("published_at").nullable();
            table.timestamps();

            table.index(["user_id", "published_at"]);
            table.full_text(["title"]).language("english");
            table.check("posts_price_check", col("price").ge(0));
        })
        .await
}
```

- **Modifying columns (`.change()`):** Redefine the column with **every modifier it should retain**—omitting `.nullable()` reverts it to `NOT NULL`. On Postgres, chain `.using(db::raw!("col::date"))` when an explicit type cast is needed. On SQLite, Laravel automatically rebuilds the table for in-place-unsupported alterations.
- **Online & low-lock changes on large tables:**
  - PostgreSQL: `table.index("slug").online()` inside a `&Connection` migration (`CREATE INDEX CONCURRENTLY`).
  - MySQL/MariaDB: `.instant()` (metadata-only add/modify/drop) and `.lock(Lock::None)` / `.lock(Lock::Shared)` (`laravel::db::schema::Lock`).
- **Naming conventions:** Indexes default to `{table}_{cols}_{kind}` (`drop_index`, `drop_unique`, `drop_full_text`, `drop_vector_index`, `drop_primary()`); foreign keys default to `{table}_{cols}_foreign` (`drop_foreign`, `drop_constrained_foreign_id`). Renaming a table does **not** rename existing indexes or FKs.
- **Disabling FK checks:** `db::default_connection()?.schema().without_foreign_key_constraints(async |_| { .. }).await?` (on Postgres, only defers FKs created with `.deferrable()`).
- **Schema inspection:** `has_table`, `has_column`, `has_columns`, `has_index`, `has_unique`, `has_view`, `tables()`, `columns(t)`, `indexes(t)`, `foreign_keys(t)`.

## 3. CLI Operations & Migration Squashing

```sh
laravel make:migration create_posts_table          # Infers create/alter from name, or --create= / --table=
laravel migrate                                    # Runs pending migrations (prompts to create missing DB)
laravel migrate --database reporting               # Targets a named connection
./app migrate --force                              # Production: run compiled binary from ONE server/step only!
laravel migrate:status                             # Shows batch, ran, pending, pending out of order, ran not registered
laravel migrate:fresh --seed                       # Drops ALL tables/views/types & rebuilds (local dev only!)
laravel schema:dump --prune                        # Writes database/schema/<conn>-schema.sql & deletes app .rs migrations
```

- **Squashing warning:** `schema:dump` and loading schema files require the native DB CLI (`pg_dump`/`psql`, `mysqldump`/`mysql`, or `sqlite3`) installed in CI and production (in-memory SQLite tests load directly without `sqlite3`). If tests use a separate connection, dump it too (`laravel schema:dump --database=testing --prune`).
- **Multi-server deploys:** `migrate` does **not** acquire a distributed lock—execute `./app migrate --force` from a single deployment step.

## 4. Seeding (`#[seeder]`)

Mount `database/seeders/mod.rs` in `src/lib.rs` with `#[path = "../database/seeders/mod.rs"] pub mod seeders;`. Every `#[seeder]` async fn compiled into the crate is discovered automatically by its function name.

```rust,ignore
// database/seeders/mod.rs
mod roles;
pub use roles::roles;

use laravel::db::seeder;
use laravel::model::create;
use crate::models::User;

// WHY: without_events mutes model event listeners (e.g. welcome emails) for this seeder
// and all seeders it calls, while still running model hooks (like slug generation).
#[seeder(default, without_events)]
pub async fn database() -> laravel::Result<()> {
    roles().await?; // Runs at most once per db:seed invocation even if called by multiple seeders.

    // WHY: Include lookup columns in the factory override so repeated runs stay idempotent.
    User::first_or_create(
        User::email.eq("test@example.com"),
        create!(User::factory() { name: "Test User", email: "test@example.com" }),
    )
    .await?;
    Ok(())
}
```

- **Idempotency & bulk speed:** Use `upsert`, `first_or_create`, or `update_or_create` for seeders that may run in production (`./app db:seed roles --force`). Put mandatory reference data required before boot in a **migration**, not a seeder. For thousands of rows, use `Model::factory().count(1000).insert().await?` instead of `.create()`.
- **Transactions:** `db:seed` wraps the entire run in one transaction (rolls back on error, except MySQL/MariaDB implicit commits on `TRUNCATE`/DDL). Use regular `async fn` helpers (not `#[seeder]`) when you need to call a helper multiple times with different arguments.
