---
name: laravel-rust-database-migrations-and-redis
description: Guides database connections, raw `db::query!` macros, fluent `db::table` query builder, pagination (`Paginator`, `SimplePaginator`, `CursorPaginator`), forward-only schema migrations (`tx.schema()`, `migrations!`, `schema:dump`), `#[seeder]` seeding, `laravel::cache` stores/locks, and `laravel::redis` commands/pipelines/Lua/PubSub on the `laravel-rust 0.3.0` beta baseline (Rust Edition 2024). Use when configuring SQL/Redis connections, writing queries, authoring migrations or seeders, or implementing caching and distributed locks in a `laravel-rust` application.
---

# Laravel for Rust (`0.3.0`): Database, Migrations, Cache & Redis

Distilled from the official **`laravel-rust 0.3.0`** documentation (`database.md`, `queries.md`, `pagination.md`, `schema.md`, `migrations.md`, `seeding.md`, `cache.md`, `redis.md`).

> **Version Pin & Drift Guard:** Grounded in **`laravel-rust 0.3.0`** (commit `d1b762b2`, Rust Edition 2024 / MSRV 1.99). `laravel-rust` is a `0.x` beta crate whose APIs may evolve between minor releases—run `cargo pkgid laravel-rust` first and verify against the installed crate's bundled `docs/` if your app's `0.x` minor version differs.

> **Scope Distinction:** For `#[model]` entities, casts, factories, relationships, eager loading, and `Searchable` full-text indexes, use `laravel-rust-models-relationships-and-search`. For standalone `axum 0.8` + `sqlx 0.8` services without `laravel-rust`, use `rust-axum-http-services-and-sqlx`.

## Core Engineering Rules

1. **Enable Explicit Driver Features & Parameterize All SQL via `db::query!` / `db::table`:**
   - Database drivers (`database-postgres`, `database-mysql`, `database-sqlite`) and `redis` are Cargo features on `laravel-rust`; without them `laravel::db` / `laravel::redis` do not compile. Use `mariadb://` (not `mysql://`) for MariaDB so SQL generation matches MariaDB dialect differences.
   - Bind Rust locals via `{var}` and spread slices via `{...list}` (checking for empty lists first) or bulk rows via `{...items(a, b)}` (staying under 65,535 params on Postgres/MySQL and 32,766 on SQLite). Validate any user-supplied column/sort names against an explicit allowlist; use `AssertSqlSafe` only for vetted static fragments.
2. **Design Transactions for Automatic Propagation, Deadlock Retries & After-Commit Side Effects:**
   - Inside `db::transaction(async |tx| { .. })`, all queries on that connection—including helper functions, model queries, and database cache/queue/session stores—automatically join the active transaction (nested calls create savepoints). Never query from `task::spawn` inside a transaction; use `db::after_commit(async move || { .. })` (or a queued job for durability) for post-commit side effects and `db::transaction_with_attempts(n, ..)` for deadlock/lock-timeout retries.
   - Guard read-after-write consistency across read replicas with `DB_STICKY` (default `true`), `.use_write_connection()`, and `PreventStaleDatabaseReads` middleware after `StartSession`.
3. **Keep Migrations Forward-Only, Transactional by Default & Embedded via `build.rs`:**
   - `laravel-rust` migrations have **no `down` function**; undo deployed schema changes with a new forward migration and never edit or rename an already-run file. Accept `&mut Transaction<'_>` by default, or `&Connection` for non-transactional idempotent operations like PostgreSQL `.online()` (`CREATE INDEX CONCURRENTLY`) builds.
   - Always pair `laravel::db::migrations!(fn migrations = "database/migrations")` and `laravel::db::schema!("database/schema")` in `src/app.rs` with `cargo::rerun-if-changed` lines in `build.rs`, and pass `--force` in production deploy scripts.
4. **Choose the Right Pagination & Streaming Strategy for Table Size:**
   - Prefer `cursor_paginate` (ordered by unique non-nullable columns, e.g. `created_at DESC, id DESC`) for feeds, infinite scroll (`inertia::scroll_with`), and deep pages; use `simple_paginate` when totals are unnecessary, and `paginate` only for numbered page UIs. Stream large batch updates with `chunk_by_id` / `lazy_by_id` rather than `select` or offset `chunk`.
5. **Isolate Cache/Redis Keyspaces, Use `cache::lock().get(...)` & Separate Blocking Redis Commands:**
   - Give Redis `default` (`REDIS_DB=0`) and `cache` (`REDIS_CACHE_DB=1`) distinct databases because `cache::flush()` / `cache:clear` wipes the entire Redis DB or `cache` table ignoring `CACHE_PREFIX`. Use `cache::flexible` for stale-while-revalidate and `cache::lock(name, ttl)?.get(async || { .. })` so locks release on error/cancellation (never rely on `Drop`).
   - Run blocking Redis commands (`BLPOP`) or `WATCH` on `redis::default_connection()?.dedicated().await?` so you never stall the shared multiplexed connection.

## Verification Commands

```sh
cargo pkgid laravel-rust
cargo clippy --workspace --all-targets -- -D warnings
laravel migrate:status
laravel migrate:fresh --seed
```

## Reference Guides

- **[Connections, Raw Queries, Query Builder & Pagination](./references/connections-query-builder-and-pagination.md)** — Driver features, `ConnectionConfig`, `db::query!` bindings/types, transactions/savepoints, read replicas, `db::table` conditions/JSON/FTS/vectors/upserts/locks, and `Paginator`/`CursorPaginator`/`inertia::scroll_with`.
- **[Schema Builder, Forward-Only Migrations & Seeding](./references/schema-migrations-and-seeding.md)** — `Blueprint` column/modifier/index/FK/vector matrices, `.change()`/`.online()`/`.instant()`, framework table macros, `schema:dump --prune`, and idempotent `#[seeder]` patterns.
- **[Cache Stores, Atomic Locks & Redis](./references/cache-stores-and-redis.md)** — `database`/`redis`/`failover`/`memory` stores, `remember`/`flexible`/`memo`, distributed `cache::lock` & cross-process `restore_lock`, custom `cache::Store`, and Redis commands/pipelines/transactions/Lua/PubSub/dedicated connections.
