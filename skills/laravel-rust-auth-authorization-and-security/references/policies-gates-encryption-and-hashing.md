# Policies, `Access` Responses, Encryption & Password Hashing (`laravel-rust 0.3.0`)

## 1. Compile-Time Policies (`#[policy]`) — No String-Based Gates

In `laravel-rust 0.3.0`, **all** authorization (model-scoped and global/recordless) is expressed as compile-time-checked `#[policy]` methods on unit structs. There is no string-based `Gate::define`. Co-locate each model's policy in `src/models/<model>.rs` (ordered model → policy → factory) and re-export from `src/models/mod.rs` (or place global policies like `AdminPolicy` in `src/policies/`).

```rust,ignore
use laravel::auth::{Access, policy};
use crate::models::{Category, Comment, Post, User};

pub struct PostPolicy;

#[policy]
impl PostPolicy {
    // Runs before every ability for signed-in users (skipped for guests!).
    // Some(true) = allow, Some(false) = deny, None = fall through to the ability method.
    fn before(user: &User, ability: &str) -> Option<bool> {
        if ability == "force_delete" { return None; }
        user.is_admin.then_some(true)
    }

    // Recordless ability: call with `()` -> user.authorize(PostPolicy::create, ()).await?
    pub fn create(user: &User) -> bool { user.email_verified_at.is_some() }

    // Guest-capable ability: accept Option<&User> (methods taking &User auto-deny guests).
    pub fn view(user: Option<&User>, post: &Post) -> bool {
        post.published || user.is_some_and(|u| u.id == post.user_id)
    }

    // Custom denial message or 404 hiding for cross-tenant isolation:
    pub fn update(user: &User, post: &Post) -> Access {
        if user.id == post.user_id { Access::allow() } else { Access::deny("You do not own this post.") }
    }

    // Multi-argument ability (up to 3 extra args after user; pass as tuple `(&post, &category)`):
    pub fn move_to(user: &User, post: &Post, category: &Category) -> bool {
        user.id == post.user_id && !category.locked
    }

    // Async DB-backed check (returning Err produces 500, NOT 403):
    pub async fn delete(user: &User, post: &Post) -> laravel::Result<Access> {
        if user.id != post.user_id { return Ok(Access::deny_as_not_found()); } // 404 hides existence!
        if Comment::query().filter(Comment::post_id.eq(post.id)).exists().await? {
            return Ok(Access::deny("Cannot delete a post with comments."));
        }
        Ok(Access::allow())
    }
}

// WHY: Every fn inside #[policy] becomes an ability—put private helpers in a separate impl block!
impl PostPolicy {
    fn owns(user: &User, post: &Post) -> bool { user.id == post.user_id }
}
```

### Checking Abilities, Form Authorization & Non-User Subjects

| Caller | Signature | Behavior on Denial |
| --- | --- | --- |
| `user.authorize(P::m, args).await?` | `Authorizable` (auto on `Authenticatable`) | Aborts with `403` / `Access` status & message |
| `user.can(P::m, args).await?` | `Authorizable` | Returns `bool` |
| `auth.authorize(...)` / `request.authorize(...)` | `Auth<U>` / `Request` (guest-safe) | `403` for guests unless method takes `Option<&User>` |
| `#[validate(authorize(P::m, route("post")))]` | On `#[laravel::input]` struct | Runs **before** field validation; denies before `422` |

```rust,ignore
use laravel::auth::Authorizable;
use laravel::prelude::*;

// Non-user authorizable subject (e.g. plan limits on a Team):
impl Authorizable for Team {} // Then write #[policy] impl ProjectPolicy { pub fn create(team: &Team) -> bool { .. } }

// Declarative form authorization (checks PostPolicy::update before validating title):
#[laravel::input(fills = Post)]
#[validate(authorize(PostPolicy::update, route("post")))]
pub struct UpdatePost {
    #[validate(required, max_length(255))]
    pub title: String,
}

// Sharing abilities with Inertia/views (UI convenience only—always still authorize in mutating handlers!):
let can = serde_json::json!({
    "update": user.can(PostPolicy::update, &post).await?,
    "delete": user.can(PostPolicy::delete, &post).await?,
});
```

- **Unit-testing policies:** Policy methods are normal functions—call `PostPolicy::update(&user, &post)` directly (`before` runs on direct calls too).

## 2. Encryption (`laravel::crypt`) & `Encrypted<T>` Columns

- **Configuration:** Uses `APP_KEY` (`laravel key:generate`) and `APP_CIPHER` (`AES-256-CBC` default, `AES-128-CBC`, `AES-128-GCM`, `AES-256-GCM`). **Pick `APP_CIPHER` before generating `APP_KEY`**—changing ciphers later makes existing ciphertext unreadable even with `APP_PREVIOUS_KEYS`.
- **Direct encryption:** `crypt::encrypt_string(&s)?` / `crypt::decrypt_string(&ct)?` for strings; `crypt::encrypt(val)?` / `crypt::decrypt::<T>(&ct)?` for any `Serialize`/`Deserialize` type as JSON. Authenticated with MAC/AEAD so tampering fails decryption.
- **Model columns (`Encrypted<T>`):** Back with `table.text("col").nullable()` in migrations (ciphertext is longer than plaintext). `Encrypted<T>` redacts `Debug` as `Encrypted([redacted])`, does **not** implement `Serialize` (requires `#[serde(skip)]` on models), and derefs to `T` when loaded. Supported inner types: `String` (raw string encryption), `Vec<T>`, `HashMap<K, V>`, `serde_json::Value`, `social::Token`, and custom `#[derive(db::Json)]` structs.
- **Querying limitation:** Ciphertext is randomized per write, so `User::github_token.eq(...)` does not compile (only `is_null()` / `is_not_null()` work). To query by a secret (e.g. API key), store a separate indexed one-way hash column.

### Zero-Downtime Key Rotation & Re-Encryption

1. Copy the current `APP_KEY` into comma-separated `APP_PREVIOUS_KEYS` in `.env`.
2. Run `laravel key:generate --force` to write a new `APP_KEY`. (New writes/cookies encrypt with `APP_KEY`; reads/decrypts try `APP_KEY` then each entry in `APP_PREVIOUS_KEYS`.)
3. Re-encrypt database rows via a console command checking `uses_previous_key()`, then retire the old key from `APP_PREVIOUS_KEYS`:

```rust,ignore
use laravel::console::{Console, command};
use laravel::model::update;
use laravel::stream::TryStreamExt;

#[command("users:reencrypt-tokens")]
pub async fn reencrypt_tokens(console: &mut Console) -> laravel::Result<()> {
    let mut users = User::query().filter(!User::github_token.is_null()).lazy_by_id(100);
    while let Some(mut user) = users.try_next().await? {
        if let Some(token) = user.github_token.clone().filter(|t| t.uses_previous_key()) {
            // WHY: Reassigning forces re-encryption under current APP_KEY; unchanged fields are skipped.
            update!(user { github_token: token.into_inner() }).await?;
        }
    }
    console.success("Tokens re-encrypted.");
    Ok(())
}
```

## 3. Password Hashing (`laravel::hash`)

- **Algorithm & cost:** Bcrypt with default `BCRYPT_ROUNDS=12` (each +1 doubles work; `for_testing` lowers rounds automatically).
- **Form & model types:** Use `laravel::hash::Password` on `#[laravel::input]` forms (redacts `Debug` as `Password([redacted])` and validates bcrypt's 72-byte limit as a field error rather than a `422` in `hash::make`). Store hashes in `PasswordHash` (`#[serde(skip)]`, `Debug` redacted). `create!` and `update!` automatically hash plain `Password`/`&str` assigned to `PasswordHash` columns.
- **Manual API:**
  - `let hash: PasswordHash = hash::make(&form.password).await?;`
  - `let ok: bool = hash::check(&form.password, &user.password).await;` (prefer `Auth::attempt` for login so non-existent accounts don't leak timing)
  - `if hash::needs_rehash(&user.password) { ... }` (called automatically by `Auth::attempt`; note that upgrading a user's hash logs out their other devices once).
