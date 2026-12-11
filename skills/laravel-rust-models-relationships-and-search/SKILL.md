---
name: laravel-rust-models-relationships-and-search
description: Guides `#[model]` entities, typed column queries, fill structs (`#[laravel::input(fills = M)]`), `Sometimes<T>` partial updates, `#[embed]`/`db::Json`/`Enum` columns, `Hooks`, model events, `#[factory(M)]` factories, relationships (`BelongsTo`, `HasMany`, `HasOne`, `BelongsToMany` + `#[join_row]`, `HasManyThrough`, `#[morph]` polymorphic relations), eager loading (`with`, `load_missing`, `with_count`), and `#[model(searchable)]` / `Searchable` full-text & semantic search on the `laravel-rust 0.3.0` beta baseline (Rust Edition 2024). Use when defining models, relationships, factories, or search indexes in a `laravel-rust` application.
---

# Laravel for Rust (`0.3.0`): Models, Relationships, Factories & Search

Distilled from the official **`laravel-rust 0.3.0`** documentation (`models.md`, `model-relationships.md`, `factories.md`, `search.md`) and starter skill (`database-and-models/SKILL.md`).

> **Version Pin & Drift Guard:** Grounded in **`laravel-rust 0.3.0`** (commit `d1b762b2`, Rust Edition 2024 / MSRV 1.99). `laravel-rust` is a `0.x` beta crate whose APIs may evolve between minor releases—run `cargo pkgid laravel-rust` first and verify against the installed crate's bundled `docs/` if your app's `0.x` minor version differs.

> **Scope Distinction:** For raw SQL (`db::query!`), `db::table`, migrations, schema blueprints, seeders, cache, and Redis, use `laravel-rust-database-migrations-and-redis`. For `Authenticatable`, policies, gates, encryption, and password hashing, use `laravel-rust-auth-authorization-and-security`.

## Core Engineering Rules

1. **Co-Locate Model, Enums, Policy & Factory in `src/models/<model>.rs` & Let `#[model]` Derive Boilerplate:**
   - Annotate structs with `#[model]` (which auto-derives `Clone`, `Debug`, and `Serialize`—never re-derive them). Mark DB-default columns with `#[default]`, nullable columns as `Option<T>`, and sensitive columns (`PasswordHash`, `RememberToken`, `Encrypted<T>`) with `#[serde(skip)]` (enforced at compile time).
   - Keep each model, its model-specific `Enum`/`db::Json`/`db::Embed` types, its authorization policy, and its `#[factory(Model)]` in the same file (ordered model → policy → factory) and re-export from `src/models/mod.rs`.
2. **Prevent Mass Assignment & Silent `NULL` Overwrites via Fill Structs & `Sometimes<T>`:**
   - Write models with `create!` and `update!` using dedicated `#[laravel::input(fills = Model)]` structs (or `#[derive(Validate, Fill)] #[fills(Model)]` outside HTTP). Use `#[fill(skip)]` for auxiliary inputs (like `tag_ids`) and spread `..&input` when you need `input` afterward.
   - On `PATCH` / partial-update endpoints, wrap fields in `Sometimes<T>` (or `Sometimes<Option<T>>` for nullable columns) so omitted fields stay untouched instead of writing `NULL`.
3. **Never Expect Lazy Loading—Eager-Load Explicitly & Guard Optional Relations:**
   - `laravel-rust` **never** lazy-loads relationships; dereferencing an unloaded relation panics with the exact `.with(...)` call to add. Use `.with(...)`, `.load(...)`, or `.load_missing(...)`, and wrap nullable/optional relations in `Option` (`BelongsTo<Option<User>>`, `HasOne<Option<Profile>>`, `MorphTo<Option<Commentable>>`).
   - Use `.with_count(...)` / `.with_sum(...)` / `.with_exists(...)` for aggregates instead of hydrating full child collections, and `scope_bindings()` on nested routes bound by primary key.
4. **Distinguish Single-Model Writes from Bulk SQL Writes for Hooks, Events & Search Sync:**
   - `create!`, `update!`, `first_or_create`, `update_or_create`, `delete`, and `destroy` run `Hooks`, dispatch `Created`/`Updated`/`Deleted` events (deferred until transaction commit), and auto-sync `Searchable` models.
   - Bulk `insert(row!(..))`, `upsert`, `update_values`, and query-level `update!`/`delete` skip hooks, events, and automatic search sync—always call `search::sync(...)` afterward when needed.
5. **Declare `#[search]` Field Marks Explicitly & Queue Index Syncs in Production:**
   - Enable `features = ["search"]`, add `#[model(searchable)]`, mark only indexable fields (`#[search]`, `prefix`, `full_text`, `filterable`, `sortable`, `weight = n`), and implement `Searchable`. Set `SEARCH_QUEUE=true` in production (requires a shared `database`/`redis` cache for debouncing and row locks) and run `laravel search:index` before `laravel search:import` on Meilisearch/Typesense.

## Verification Commands

```sh
cargo pkgid laravel-rust
cargo clippy --workspace --all-targets -- -D warnings
cargo test
laravel search:index && laravel search:import Post
```

## Reference Guides

- **[Models, Columns, Fill Structs, Hooks, Events & Factories](./references/models-attributes-casts-and-factories.md)** — `#[model]` conventions/keys, `Enum`/`db::Json`/`db::Embed`, typed queries/scopes/route binding, `create!`/`update!`/`row!`/`upsert`/`replicate`, `Hooks` & `Events`, and `#[factory(M)]` states/sequences/`has`/`for_`/`recycle`/`insert`.
- **[Relationships, Eager Loading, Join Rows, Polymorphism & Search](./references/relationships-eager-loading-and-search.md)** — All relation types (`BelongsTo`, `HasOne`/`HasMany`, `latest_of_many`, `HasManyThrough`, `BelongsToMany` + `#[join_row]`, `#[morph]`/`MorphKey`), eager loading/aggregates, and `Searchable` full-text/semantic/hybrid search & sync lifecycle.
