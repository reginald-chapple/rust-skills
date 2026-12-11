# Models, Columns, Fill Structs, Hooks, Events & Factories (`laravel-rust 0.3.0`)

## 1. Declaring Models, Keys, Enums, JSON & Embedded Values

`#[model]` auto-derives `Clone`, `Debug`, and `Serialize` (do not derive them again). Conventions: default connection, snake-case plural table (`BlogPost` → `blog_posts`), `id` primary key, field name = column name, route key = primary key. Override via `#[model(table = "people", connection = "directory", route_key = "slug", hooks, searchable)]`, `#[key]`, and `#[column("is_admin")]`.

| Key type | Generation on `create!` |
| --- | --- |
| `i64` / integer types | Database auto-increment (`table.id()`) |
| `laravel::str::Uuid` | Auto-generated UUIDv7 |
| `laravel::str::Ulid` | Auto-generated ULID |
| `String` | Must be supplied explicitly |

- **Reserved field names:** Avoid naming fields `query`, `find`, `create`, `update`, or `delete` (rename the Rust field and add `#[column("query")]`).
- **Timestamps:** `created_at`/`updated_at` (`Timestamp` or `Option<Timestamp>`) auto-populate on `create!`, `update!`, `increment`, `decrement`, `Model::insert`, and `Model::upsert` (truncated to `DB_TIME_PRECISION`). Explicit values are preserved.
- **Serialization:** Sensitive types (`PasswordHash`, `RememberToken`, `Encrypted<T>`) fail to compile on a `#[model]` unless annotated `#[serde(skip)]`. Unloaded relationships and framework metadata are automatically omitted.

```rust,ignore
// src/models/order.rs
use laravel::db;
use laravel::model::model;
use laravel::prelude::*;
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, PartialEq, Serialize, Deserialize, Enum)]
#[serde(rename_all = "snake_case")]
pub enum Plan { Free, Pro }

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize, db::Json)]
pub struct Preferences { pub theme: String, pub notifications: bool }

#[derive(Clone, Debug, PartialEq, Serialize, Deserialize, db::Embed)]
pub struct Money { pub amount: i64, pub currency: String }

#[model]
pub struct Order {
    pub id: i64,
    pub plan: Plan,
    pub preferences: Preferences,
    #[embed] // Maps to total_amount, total_currency (use #[embed(prefix = "")] for unprefixed).
    pub total: Money,
    #[default]
    pub votes: i64,
}
```

- **JSON & Embed queries/writes:** Filter JSON with `Order::preferences.path("theme").eq("dark")`, update single JSON keys in place with `order.update_values(values! { "preferences->theme": "dark" }).await?`. Filter embedded sub-columns via `Order::total.amount.gt(1000)` or compare whole structs via `Order::total.eq(&price)`. Inside `create!`, wrap inline `db::Json` or `db::Embed` struct literals in parentheses `(Money { .. })` so they aren't parsed as nested related models.

## 2. Typed Queries, Scopes & Route Model Binding

`#[model]` generates typed column constants (`Post::votes`, `Post::published_at`) checked at compile time. Model queries always select all columns (no `select`/`add_select`; use `pluck`/`value` for single columns, `with_count`/aggregates for relation summaries, or `db::table` + `db::FromRow` for custom projections).

- **Lookup methods:** `all()`, `find(id)` (`Option<M>`), `find_or_fail(id)` (`404` `ModelNotFound`), `find_many([1, 2])`, `first_where(cond)`, `first()`, `first_or_fail()`, `users.keys()`, `select_column(col)` (for subqueries), `in_order_of(Ticket::priority, [Priority::Urgent, Priority::High])`, `chunk_by_id(100)` / `lazy_by_id(100)` (safe during mutations; eager-loads `with` per page, unlike `cursor()`).
- **Identity comparison:** `post.user.is(&other)` / `is_not` compares primary key + connection name (not all fields).
- **Scopes:** Return `db::Condition` (e.g. `Post::is_published()`) for composable filters (`&`, `|`, `!`), or take/return `db::Builder<Self>` and apply via `.scope(Post::trending)` when adding ordering/limits/eager loads.
- **Route model binding:** `route.get("/posts/{post}", posts::show)` injects `post: Post` (auto `404` on missing/invalid key). Override per-route with `/blog/{post:slug}`.
  - **Nested scoping:** Custom-key children (`/users/{user}/blog/{post:slug}`) auto-scope to `{user}` (opt out via `.without_scoped_bindings()`). Primary-key children (`/users/{user}/posts/{post}`) require `.scope_bindings()` on the route, `resource!`, or group. If two params share a model type, extract one directly and resolve the other with `request.model::<User>("friend").await?`.

## 3. Creating, Updating, Bulk Writes & Replication

```rust,ignore
use laravel::model::{FoundOrCreated, create, row, update};
use laravel::prelude::*;
use laravel::validation::Sometimes;

#[laravel::input(fills = Post)]
#[validate(authenticated)]
pub struct NewPost {
    #[validate(required, max_length(255))]
    pub title: String,
    #[fill(skip)]
    #[serde(default)]
    pub tag_ids: Vec<i64>,
}

#[laravel::input(fills = User)]
#[validate(authenticated)]
pub struct EditProfile {
    #[validate(required, max_length(255))]
    pub name: Sometimes<String>,          // WHY: Omitted JSON keys stay untouched instead of failing/clearing.
    pub bio: Sometimes<Option<String>>,   // Explicit `null` -> Present(None) clears column; omitted -> Missing.
}

// Create with fill struct (borrow via ..&input to keep using tag_ids afterward):
let post = create!(Post { user: &user, ..&input }).await?;
post.tags().attach(&input.tag_ids).await?;

// Atomic counter update & conditional dynamic builder:
update!(post { views += 1 }).await?;
let mut u = post.update().fill(&edit);
if draft { u = u.published_at(None::<Timestamp>); } // Annotate None::<T> on Option setters!
u.await?;

// Find-or-create (trailing `..` lets eq() lookup supply email; add unique index on email for race safety):
let res = User::first_or_create(User::email.eq(email), create!(User { name, password, .. }))
    .found_or_created().await?;
if let FoundOrCreated::Created(u) = &res { /* send welcome email once */ }

// Bulk insert & upsert (use tuple for mixed column types in upsert!):
User::upsert(row!([User { email: "a@b.com", name: "A", password: "secret" }]),
    [User::email], (User::name, User::email_verified_at)).await?;

// Replicate (fresh key & timestamps; unloaded relations):
let copy = create!(Flight { ..flight.replicate().except((Flight::last_flown_at, Flight::last_pilot_id)) }).await?;
```

- **Deletes & reloads:** `post.delete().await?` consumes `post` by value; `Post::destroy([1, 2]).await?` loads each row so hooks/events run; `Post::query().oldest(Post::created_at).limit(1000).delete().await?` deletes in SQL directly. Reload with `post.fresh().await?` or in-place `post.refresh().await?`.

## 4. Hooks & Model Events

| Write path | Runs `Hooks` (`creating`/`updating`/`deleting`)? | Dispatches `Created`/`Updated`/`Deleted`? |
| --- | --- | --- |
| `create!`, `create`, lists, nested creates, `first_or_create`, `update_or_create` | Yes | Yes |
| `update!`, `update`, `increment`, `decrement`, `delete`, `destroy` | Yes | Yes |
| `insert`, `upsert`, `update_values`, query-level `update!`/`update`/`delete` | **No** | **No** |

```rust,ignore
use laravel::model::{Changes, Draft, Hooks, model};

#[model(hooks)]
pub struct Article { pub id: i64, pub title: String, pub slug: String, pub locked: bool }

impl Hooks for Article {
    async fn creating(draft: &mut Draft<Self>) -> laravel::Result<()> {
        if let Some(t) = draft.get(Article::title) { draft.set(Article::slug, t.slug()); }
        Ok(())
    }
    async fn updating(&mut self, changes: &Changes<Self>) -> laravel::Result<()> {
        if changes.has(Article::title) { laravel::abort_if(self.locked, 409)?; self.slug = self.title.slug(); }
        Ok(())
    }
    async fn deleting(&self) -> laravel::Result<()> { laravel::abort_if(self.locked, 409) }
}
```

- **Events:** `#[listener]` handlers receive `Event<Created<M>>` / `Event<Updated<M>>` (with `event.changes.has/old/new`) / `Event<Deleted<M>>` **after** transaction commit (use `#[listener(at_dispatch)]` to run inside the transaction, or `#[listener(queued)]` for async jobs—note queued listeners reload by key, cannot subscribe to `Deleted`, and only see changed column names).
- **Muting events:** Chain `.quietly()` on `create!`/`update!`, call `delete_quietly()`, or wrap in `model::without_events(async { .. })` (hooks still execute).

## 5. Model Factories (`#[factory(Model)]`)

```rust,ignore
use laravel::model::{Faker, IntoCreate, create, factory};

#[factory(Post)]
pub struct PostFactory;

impl PostFactory {
    fn definition(fake: &mut Faker) -> impl IntoCreate<Post> {
        create!(Post { user: User::factory(), title: fake.sentence(), body: fake.paragraph() })
    }
    pub fn published(self) -> Self { self.state(|p, _| p.published_at(laravel::now())) }
}

// WHY: Call custom state methods BEFORE .count(n) (count transitions into Many<M>).
let users = User::factory().unverified().count(3)
    .sequence(|u, _, i| u.email_verified_at((i % 2 == 0).then(laravel::now)))
    .has(User::posts, Post::factory().published().count(2))
    .create().await?;

// Reuse existing parent across the entire create tree (avoids creating duplicate Users):
let comments = Comment::factory().count(3).recycle(&users).create().await?;

// High-volume seeding (bulk INSERT; skips hooks/events/after_creating; requires existing parents):
Comment::factory().count(10_000).recycle(&users).recycle(&posts).insert().await?;
```

- **Factory tips:** `Faker` caches bcrypt hashes for literal `PasswordHash` strings inside factories; `#[laravel::test]` auto-seeds `Faker` from the test name (call `Faker::seed(42)` for repeatable seeders); use `fake.unique().email()` for unique columns (in-memory tracking only); use `.after_creating(|m| async move { .. })` for extra work inside the factory transaction; assert against returned model IDs rather than hardcoded `1` because sequences increment across tests.
