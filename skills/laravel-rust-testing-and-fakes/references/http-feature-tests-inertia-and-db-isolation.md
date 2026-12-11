# HTTP Feature Tests, Inertia Pages & Database Isolation (`laravel-rust 0.3.0`)

## 1. Test Anatomy & Environment Configuration (`src/testing.rs`)

- **`#[laravel::test]` parameter dispatch:**
  - No parameters (`fn foo()`): lightweight unit test; does **not** boot an `Application`.
  - `app: Application` (or `_app: Application` when only calling `laravel::config()`, `crypt::*`, models, etc.): boots an isolated `Application` with its own services, clock, fakes, and memoized values.
  - Custom env/seeder per test: `#[laravel::test(app = my_factory_fn)]` where `fn my_factory_fn() -> Application { app::testing::configure().with_env("BILLING_CURRENCY", "eur").create() }`.
- **Default `src/testing.rs` overrides:** `for_testing(env!("CARGO_MANIFEST_DIR"))` loads `.env.testing` (if present) or `.env`, applies shell env precedence, fills missing `APP_KEY`, and defaults to `APP_ENV=testing`, `BCRYPT_ROUNDS=4`, `CACHE_STORE=memory`, `FEATURE_STORE=memory`, `INERTIA_SSR=false`, `MAIL_MAILER=log`, `OTEL_SDK_DISABLED=true`, `QUEUE_CONNECTION=sync`, `SESSION_DRIVER=memory`, `WORKFLOW_STORE=memory`, plus `.refresh_database()`.
- **Testing environment queue rule:** In `APP_ENV=testing`, **all** jobs route to the default queue connection (even jobs specifying `.on_connection("redis")`) so queued work runs synchronously unless `queue::fake()` is active.

```rust,ignore
// src/testing.rs — Standard test application factory with isolated DB & fast drivers
use laravel::Application;
use laravel::foundation::ApplicationBuilder;

pub fn create() -> Application {
    configure().create()
}

pub fn configure() -> ApplicationBuilder {
    crate::configure()
        .for_testing(env!("CARGO_MANIFEST_DIR"))
        .with_envs([
            ("APP_ENV", "testing"),
            ("APP_DEBUG", "true"),
            ("BCRYPT_ROUNDS", "4"),
            ("BROADCAST_CONNECTION", "discard"),
            ("CACHE_STORE", "memory"),
            ("FEATURE_STORE", "memory"),
            ("INERTIA_SSR", "false"),
            ("MAIL_MAILER", "log"),
            ("OTEL_SDK_DISABLED", "true"),
            ("QUEUE_CONNECTION", "sync"),
            ("SESSION_DRIVER", "memory"),
            ("SMS_SENDER", "log"),
            ("WORKFLOW_STORE", "memory"),
        ])
        .refresh_database()
        // .seed_once(crate::seeders::roles) // WHY: Runs once per DB copy right after migrations.
}
```

## 2. HTTP Request Builder & Response Assertion Matrix

| Category | Key `laravel-rust 0.3.0` Methods | Pitfalls & Notes |
| --- | --- | --- |
| Request setup | `app.get`/`post`/`put`/`patch`/`delete(url)`, `.header(k, v)`, `.token(t)`, `.with_ip([203,0,113,7])` | Requests are marked same-origin (CSRF passes); use `route!(posts::show, &post)?` instead of hardcoded paths |
| Payloads & Uploads | `.form([("k", "v")])`, `.json(json!({..}))`, `.body(raw)`, `.attach("f", Attachment::fake_image("a.png", 640, 480))` | `.json(...)` sets `Accept: application/json`; `Attachment::fake(name, kb)` is zero-filled and fails `image`/`mimes` rules |
| Auth, Cookies, Session | `.acting_as(&user)`, `.with_cookies_from(&prev_resp)`, `.cookie("k", "v")`, `.with_session(json!({..}))` | Each request starts with an empty cookie jar; `.cookie(...)` handles `EncryptCookies` transparently |
| Redirects & Referer | `.follow_redirects()`, `.from("/sign-up")` | `follow_redirects` stops on external hosts; `.from(...)` sets `Referer` for `assert_redirect_back_with_errors(&["email"])` |
| Status & Redirects | `assert_ok`, `assert_created`, `assert_no_content`, `assert_forbidden`, `assert_not_found`, `assert_unprocessable`, `assert_status(418)`, `assert_redirect_to`, `assert_redirect_to_signed_route` | Every `assert_*` borrows `&self` and returns `&TestResponse`; bind `let resp = app.get(...).await;` to reuse cookies or inspect `.text()`/`.json()` |
| Validation & Session | `assert_invalid(&["email"])`, `assert_valid(&["name"])`, `assert_invalid_messages(&[("email", "valid")])`, `assert_invalid_in("bag", &[..])`, `assert_session_has`, `assert_session_where`, `assert_session_has_input`, `assert_session_missing_input` | Validation helpers work identically for both JSON `422` and session-flashed web redirects; password fields are never flashed |
| Views, Head & Errors | `assert_view_is("users.index")`, `assert_view_has("users.0.name", "Taylor")`, `assert_head().title(...).meta(...).missing(...)`, `assert_error::<MyErr>()`, `assert_error_where`, `assert_reported::<E>()`, `assert_nothing_reported()` | Prefer typed `assert_error::<E>()` over fragile HTML string matching |

### JSON & Inertia Exhaustive Assertions

- **`assert_json(json!({...}))`** does partial root matching (ignores extra keys and trailing array elements); **`assert_exact_json`** / **`assert_similar_json`** match everything; **`assert_json_fragment`** / **`assert_json_missing`** match anywhere; **`assert_json_structure`** validates schema shapes (`"*"` for arrays).
- **`assert_json_matches(|json| ...)`** fails if **any** key in the object is left unchecked unless `.etc()` is called—ideal for catching accidental leaks of sensitive model fields!

```rust,ignore
use app::models::{Post, User};
use laravel::testing::prelude::*;

#[laravel::test]
async fn inertia_posts_index_and_partial_reload(app: Application) -> laravel::Result<()> {
    let user = User::factory().create().await?;
    let post = Post::factory().for_(Post::user, &user).create().await?;

    let page = app
        .get(route!(posts::show, &post)?)
        .acting_as(&user)
        .await
        .assert_ok()
        .assert_inertia();

    // WHY: component() also verifies resources/js/pages/Posts/Show exists on disk.
    page.component("Posts/Show")
        .scope("post", |p| {
            p.equals("id", post.id)
                .equals("title", &post.title)
                .missing("author.password")
                .etc() // WHY: Scoped closures fail on any unasserted prop unless etc() is called.
        })
        .missing("reviews")
        .deferred("default", &["stats"]);

    // WHY: reload_only / load_deferred_props reuse the original auth, cookies, and headers.
    page.reload_only(&["reviews"]).await.has_count("reviews", 0);
    page.load_deferred_props().await.has("stats.views");

    Ok(())
}
```

## 3. Database Isolation, Factories, Seeders & DB Assertions

- **How `refresh_database()` works:** Each test borrows a numbered copy of the test database (`laravel_test_1`, `laravel_test_2`, ...) and wraps the test in an **uncommitted transaction** that rolls back on exit. Postgres/MySQL DB users need `CREATE DATABASE` permission.
- **Rebuilding cached DB copies:** Copies persist across runs; editing app code or migrations triggers a rebuild, whereas editing only `tests/` does not. Force a rebuild after editing fixture files read by migrations via `touch src/app.rs && cargo test`.
- **Transaction rollback traps:**
  1. **Sequences never reset:** Auto-increment IDs increment across tests—never assert `id == 1`; always use `user.id` / `post.id`.
  2. **No DDL in tests:** Never run `CREATE TABLE` inside tests (MySQL implicitly commits the open transaction).
  3. **Cross-process invisibility:** Uncommitted test rows are invisible to external processes (such as a separately spawned queue worker).
- **Factories vs. Seeders:** Prefer inline factories with named states (`User::factory().unverified().create().await?`) so each test documents its own data. Use `app.seed(seeders::posts).await` for large per-test fixtures, or `.seed_once(crate::seeders::roles)` in `src/testing.rs` for baseline reference rows shared across all tests (requires `refresh_database()`).
- **Database assertions:** `app.assert_database_has("imports", json!({ "id": import.id, "status": "failed" })).await`, `assert_database_missing`, `assert_database_count`, `assert_database_empty`, `assert_model_exists(&model)`, `assert_model_missing(&model)`. Chain `.connection("reporting")` for non-default connections. For enums/timestamps/computed values, querying `Model::find_or_fail(id).await?` + `assert_eq!` is cleaner than text-matching DB timestamp formats.

```rust,ignore
use app::errors::PaymentFailed;
use app::models::User;
use laravel::testing::prelude::*;

#[laravel::test]
async fn api_json_matches_and_typed_error_assertions(app: Application) -> laravel::Result<()> {
    let user = User::factory().create().await?;

    // WHY: assert_json_matches fails if any unasserted key slips into the JSON response.
    app.get(format!("/api/users/{}", user.id))
        .token("valid-api-token")
        .await
        .assert_ok()
        .assert_json_matches(|json| {
            json.equals("id", user.id)
                .equals("name", &user.name)
                .missing("password")
                .scope("team", |team| team.has("id").etc())
        });

    // WHY: Assert the exact Rust error type and fields instead of matching HTML strings.
    app.post("/checkout")
        .acting_as(&user)
        .await
        .assert_payment_required()
        .assert_error::<PaymentFailed>()
        .assert_error_where(|err: &PaymentFailed| err.reason == "insufficient funds");

    // WHY: Reference created model IDs; never hardcode id == 1 across rolled-back tests.
    app.assert_model_exists(&user).await;
    app.assert_database_has("users", json!({ "id": user.id, "email": user.email })).await;

    Ok(())
}
```

### Endpoint Coverage Checklist

For every route added or modified, verify all four boundary behaviors:
1. **Unauthenticated:** Web routes redirect to `/login`; API routes return `401 Unauthorized`.
2. **Unauthorized / Cross-tenant:** Return `403 Forbidden` (or `404 Not Found` when another tenant must not discover record existence).
3. **Invalid input:** Use `.from("/form").form([...])` + `.assert_redirect_back_with_errors(&["field"])` for web/Inertia, or `.json(...)` + `.assert_unprocessable().assert_invalid(&["field"])` for APIs.
4. **Valid happy path:** Assert response/redirect, persisted DB rows, and faked side effects (queued jobs, mail, events, storage).
