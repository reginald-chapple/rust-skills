# Relationships, Eager Loading, Join Rows, Polymorphism & Search (`laravel-rust 0.3.0`)

## 1. Relationship Matrix & Declaration Conventions

Relationships are **never lazy-loaded**. Reading an unloaded field panics with the exact `.with(...)` call needed; check `is_loaded()` or `try_loaded()` when unsure.

| Attribute & Field Type | Default Keys / Table | Key Overrides / Options |
| --- | --- | --- |
| `#[has_one]` `HasOne<Option<P>>` | Child `{parent}_id` → `id` | `foreign_key`, `local_key`, `filter = ...`, `latest_of_many [= col]`, `oldest_of_many`, `of_many(col, max\|min)` |
| `#[has_many]` `HasMany<C>` | Child `{parent}_id` → `id` | `foreign_key`, `local_key`, `filter = ...` |
| `#[belongs_to]` `BelongsTo<[Option<]P[>]>` | Self `{field}_id` → `id` | `foreign_key`, `owner_key`, `filter = ...` |
| `#[belongs_to_many]` `BelongsToMany<R[, J]>` | Alphabetical `a_b` (`a_id`, `b_id`) | `table`, `foreign_join_key`, `related_join_key`, `filter = ...` |
| `#[has_one_through(A::b, B::c)]` `HasOneThrough<Option<T>>` | Inherited from 2 steps | `latest_of_many` / `of_many(...)`, `filter = ...` (read-only!) |
| `#[has_many_through(A::b, B::c)]` `HasManyThrough<T>` | Inherited from 2 steps | `filter = ...` (read-only—create via intermediate relation) |
| `#[morph_to]` `MorphTo<[Option<]Enum[>]>` | `{field}_type`, `{field}_id` | Enum marked `#[morph]`; `MorphType<E>` column |
| `#[morph_one(C::m)]` / `#[morph_many(C::m)]` | Points to child `#[morph_to]` | `local_key`, `filter = ...`, `latest_of_many` (on `morph_one`) |
| `#[morph_to_many(J::k)]` / `#[morphed_by_many(J::k)]` | Inherits table from `#[join_row]` | `related_join_key` / `foreign_join_key`, `MorphKey<E>` on join row |

- **Optionality rule:** Always wrap `HasOne`, `BelongsTo`, `HasOneThrough`, and `MorphTo` in `Option<T>` when the FK is nullable or the target row may be absent—loading a non-optional singular relation fails if missing.
- **Filtered relationships:** `#[has_many(filter = !Post::published_at.is_null())]` scopes queries, eager loads, `has`/`with_count`, and nested route bindings. Creating through a filtered relation auto-populates `eq(...)` columns (and join-row `eq(...)` columns on `attach`), and `sync`/`detach`/`toggle` only touch matching join rows.

## 2. Eager Loading, Aggregates & Existence Queries

```rust,ignore
// Eager loading: single, tuple, nested, and per-parent constrained limit (ALWAYS include order_by!):
let users = User::query()
    .with((
        User::profile,
        User::posts
            .query(|p| p.filter(Post::published_at.is_not_null()).order_by(Post::published_at.desc()).limit(3))
            .with(Post::comments.query(|c| c.filter(Comment::approved.eq(true)))),
    ))
    .with_count(User::posts)
    .with_sum(User::posts, Post::votes)
    .with_max(User::posts, Post::published_at)
    .with_exists(User::profile)
    .get()
    .await?;

for user in &users {
    let _c = user.posts.count();             // Works from with_count OR loaded posts.
    let _s: i64 = user.posts.sum(Post::votes); // 0 when no related rows exist; avg/min/max return Option<T>.
}

// Filtering parents by related rows or counts (composable Conditions):
let active = User::query()
    .has_where(User::posts, Post::comments.count().ge(5))
    .filter(User::posts.exists_where(Post::votes.gt(10)) | User::email.ends_with("@laravel.com"))
    .order_by(User::posts.count().desc())
    .get()
    .await?;

// Loading onto already-fetched models (use load_missing to avoid redundant queries):
posts.load_missing(Post::user).await?;
user.load_count(User::posts).await?;
```

- **Serialization:** Unloaded relations are omitted from JSON. Aggregates serialize as `{rel}_count`, `{rel}_exists`, `{rel}_sum_{col}`, `{rel}_max_{col}` (respecting `#[serde(rename_all)]`). Strip loaded relations before serializing with `user.without_relations()`.

## 3. Many-to-Many Writes & Typed Join Rows (`#[join_row]`)

```rust,ignore
use laravel::model::{BelongsToMany, join_row, joined, model};
use laravel::time::Timestamp;

#[join_row(table = "role_user")]
pub struct Membership {
    pub level: String,
    pub expires_at: Option<Timestamp>,
    pub created_at: Timestamp,
    pub updated_at: Timestamp,
}

#[model]
pub struct User {
    pub id: i64,
    #[belongs_to_many]
    pub roles: BelongsToMany<Role, Membership>, // Items load as Joined<Role, Membership> (derefs to Role, .join -> Membership).
}

// Attach, detach, sync, toggle, and update_join_row (sync/toggle return SyncChanges { attached, detached, updated }):
user.roles().attach((&role, joined!(Membership { level: "owner", expires_at: None }))).await?;
user.roles().sync([(1, joined!(Membership { level: "owner", expires_at: None }))]).await?;
user.roles().update_join_row(&role, joined!(Membership { expires_at: None })).await?;

// Querying join rows directly without hydrating onto user (e.g. pagination):
let page = user.roles().joined().query(|r| r.order_by(Membership::created_at.desc())).paginate(15).await?;
```

- **Pitfall:** `post.tags().delete()` deletes the `Tag` rows themselves! Call `post.tags().detach(...)` to unlink join rows. On `BelongsToMany`, call `.query()` before chaining `.filter(...)`/`.order_by(...)`.

## 4. Polymorphic Relationships (`#[morph]` & `MorphKey`)

```rust,ignore
use laravel::model::{MorphKey, MorphTo, MorphToMany, MorphType, MorphedByMany, join_row, model, morph};

#[morph]
pub enum Commentable { Post(Post), Video(Video) } // All variants must share the same PK type & unique morph names.

#[model]
pub struct Comment {
    pub id: i64,
    pub body: String,
    pub commentable_type: MorphType<Commentable>, // Override stored string via #[model(morph = "clip")] on Video.
    pub commentable_id: i64,
    #[morph_to]
    pub commentable: MorphTo<Commentable>,
}

// Eager-load per-variant relations & filter by specific parent type:
let comments = Comment::query()
    .with(Comment::commentable.morph_with(Post::user).morph_with((Video::channel, Video::tags)))
    .has_where(Comment::commentable.of::<Post>(), Post::title.contains("Rust"))
    .get().await?;

// Filter to a specific parent instance (checks both type + id) or parent type:
let _ = Comment::query().filter(Comment::commentable.is(&post)).get().await?;
let _ = Comment::query().filter(Comment::commentable_type.eq(MorphType::of::<Video>())).get().await?;
```

- **Polymorphic M2M:** Put `pub taggable: MorphKey<Taggable>` on `#[join_row(table = "taggables")] pub struct Tagging`, then point `#[morph_to_many(Tagging::taggable)]` on `Post`/`Video` and `#[morphed_by_many(Tagging::taggable)]` on `Tag`. `#[morph_to]` serializes directly as the underlying model without an enum wrapper tag; `MorphKey` serializes as `{ "type": "post", "id": 1 }`.

## 5. Full-Text, Semantic & Hybrid Search (`features = ["search"]`)

Configure via `SEARCH_ENGINE` (`database` default, `meilisearch`, `typesense`, `turbopuffer`, `discard`), `SEARCH_QUEUE=true` (recommended in prod), and `SEARCH_PREFIX`.

```rust,ignore
use laravel::db::Builder;
use laravel::model::{Changes, model};
use laravel::search::{self, Searchable};

#[model(searchable(embedding(dimensions = 1536)))]
pub struct Post {
    pub id: i64,
    #[search(weight = 3)]
    pub title: String,
    #[search(full_text)] // Requires table.full_text(["body"]) on database engine.
    pub body: String,
    #[search(text, filterable)]
    pub category: String,
    #[search(filterable)]
    pub published: bool,
    #[search(filterable, sortable)]
    pub created_at: Timestamp,
}

impl Searchable for Post {
    fn indexed(query: Builder<Self>) -> Builder<Self> { query.filter(Post::published.eq(true)) }
    // WHY: Implementing indexed() or embedding_input() syncs on every update unless needs_reindex() narrows it.
    fn needs_reindex(&self, c: &Changes<Self>) -> bool {
        c.has(Post::title) || c.has(Post::body) || c.has(Post::published) || c.has(Post::category)
    }
}

// Querying (supports filter, when/when_some, order_by/latest/oldest, with, paginate/simple_paginate, keys, raw):
let posts = Post::search(&q)
    .filter(Post::category.is_in(["rust", "go"]))
    .with(Post::user)
    .paginate(15).await?;

// Semantic & hybrid search (fail if terms are blank or combined with order_by/latest/oldest):
let semantic = Post::search("pasta recipes").semantic().min_similarity(0.5).limit(10).get().await?;
let hybrid = Post::search("carbonara").hybrid().weights(1.0, 2.0).paginate(15).await?;
```

- **Engine caveats:**
  - `database`: `#[search]` = `%terms%`, `#[search(prefix)]` = `terms%`, `#[search(full_text)]` = FTS index; embeddings live in `table.vector("embedding", 1536).nullable().index()` (Postgres pgvector / MariaDB 11.7+); `options()`/`raw()` fail; MySQL/MariaDB FTS cannot see uncommitted `refresh_database` test rows (test FTS on Postgres).
  - `meilisearch`: Must run `laravel search:index` before filtering/sorting/embedders; async writes; `min_similarity` is ranking-score cutoff (~0.5 baseline).
  - `typesense`: PKs stored as text (no PK sort or `lt`/`gt` filters).
  - `turbopuffer`: No `order_by` with non-blank search terms; no `min_similarity`.
  - **Engine-managed embeddings:** Omit `embedding(dimensions = ...)` and `app.search().embed_with(...)` and set `TYPESENSE_EMBEDDING_MODEL`, `TURBOPUFFER_EMBEDDING_MODEL`, or `MEILISEARCH_EMBEDDING_SOURCE` + `MEILISEARCH_EMBEDDING_MODEL`.
- **Sync & bulk ops:** Single-model writes sync after commit (reporting errors without failing the DB write). After bulk `update`/`insert`/`upsert`, call `search::sync(query).await?` (for bulk `delete`, load models before deleting, then pass `&deleted` to `search::sync`). Pause syncing during seeders with `search::without_syncing(async || { .. })`, then run `laravel search:import Post` (`--fresh` to clear first, `search:flush`, `search:delete-index`).
