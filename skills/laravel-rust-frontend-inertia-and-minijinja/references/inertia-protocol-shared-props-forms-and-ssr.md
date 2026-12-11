# Inertia v3 Protocol, Shared Props, Forms, Live Props & SSR

> Pinned to `laravel-rust 0.3.0` (commit `d1b762b2`) and `inertia-laravel-rust 0.1.2` (commit `8a893eb`).

## Middleware & Root View Setup

Inertia is enabled by default via the `inertia` Cargo feature. Register `HandleInertiaRequests` on the `web` middleware group in `src/app.rs` and end `src/routes/web.rs` with a fallback so 404s render your Inertia `Error` page:

```rust,ignore
// src/http/middleware/handle_inertia_requests.rs
use laravel::inertia::{self, Props, RootPage, props};
use laravel::prelude::*;
use laravel::view::Html;
use serde_json::json;

use crate::models::User;

pub struct HandleInertiaRequests;

impl inertia::Middleware for HandleInertiaRequests {
    async fn share(&self, request: &Request) -> laravel::Result<Props> {
        let user: Option<User> = request.user().await?;
        let session = request.session()?.clone(); // WHY: lazy closure runs after handler; cannot borrow `request`

        Ok(props! {
            name => laravel::config().app.name.clone(),
            auth => json!({ "user": user }),
            // WHY: lazy evaluates AFTER handler returns, reflecting cart mutations from the handler
            cartCount => inertia::lazy(async move || {
                session.get::<Vec<String>>("cart").unwrap_or_default().len()
            }),
            // WHY: session flash from pre-middleware redirects (e.g., TokenMismatch) lands in `props.status`
            status => request.session()?.get::<String>("status"),
        })
    }

    fn error_page(&self) -> Option<&str> {
        Some("Error") // Receives `error: { status, message }` + optional shared props
    }

    fn configure(&self, config: inertia::Config) -> inertia::Config {
        config.encrypt_history(true) // Requires HTTPS or localhost (Web Crypto API)
    }

    // Optional overrides:
    // fn version(&self) -> Option<String> { Some(env!("CARGO_PKG_VERSION").to_owned()) }
    // fn root_view(&self, page: &RootPage<'_>) -> laravel::Result<Html> { page.view("layouts.inertia").render() }
}
```

```rust,ignore
// src/app.rs
.with_middleware(|middleware, _| {
    middleware.web(|web| {
        web.append(inertia::middleware(HandleInertiaRequests));
    });
})

// src/routes/web.rs — unmatched URLs skip route middleware unless caught by fallback
route.fallback(async || laravel::abort(404));
```

Root view (`resources/views/app.html`) tags:
- `{{ vite_react_refresh() }}` before `{{ vite("resources/js/app.tsx", "resources/js/pages/" ~ page.component ~ ".tsx") }}`
- `{{ inertia_head }}` in `<head>`, `{{ inertia }}` in `<body>`
- Pass root-view-only data (not sent as Inertia props) via `.with_view_data("theme", "dark")`.

## Prop Helpers & Evaluation Matrix

| Helper | Initial Load | Partial Reload (`only`) | Client Behavior / Notes |
| --- | --- | --- | --- |
| Plain value / `props! { x }` | Sent | Only if requested | Exact key casing preserved; `x` borrows, `k => v` moves |
| `inertia::lazy(async \|\| ..)` | Evaluated & sent | Evaluated only if requested | Avoids work when excluded; runs *after* handler |
| `inertia::defer(async \|\| ..)` | Omitted; auto-fetched after mount | Evaluated if requested | Pair with `<Deferred data="..">`; chain `.group("g").rescue()` |
| `inertia::optional(async \|\| ..)` | Omitted | Evaluated only when requested | Pair with `<WhenVisible data=".." buffer={500}>` |
| `inertia::always(val)` | Sent | Always sent | Included even when omitted from `only` |
| `inertia::merge(val)` | Sent | Appended client-side | "Load more" lists; **cannot** be `.live(...)` |
| `inertia::once(async \|\| ..)` | Resolved once & cached | Skipped unless stale | Chain `.until(7.days())` or `.fresh_if(cond)` |
| `inertia::scroll(p)` / `scroll_with` | Paginator metadata | Appended on scroll | Pair with Inertia `<InfiniteScroll>` |
| `inertia::null()` | Sends `null` | Sends `null` | Unifies `Prop` type across `if/else` with `inertia::once(...)` |

Conditional `props!` blocks (`if`, `else if`, `else`, `if let`) **omit** keys when false (unlike `Option::None`, which serializes as `null`). Any prop supports `.when(cond, |p| ...)` and `?` / `or_abort` inside async callbacks.

```rust,ignore
use laravel::inertia::{self, Page, props};

pub async fn show(user: User) -> Page {
    let user_id = user.id; // WHY: Copy ID before `user` is borrowed/moved; callbacks require `async move`

    inertia::render("Users/Show", props! {
        user,
        if user.is_admin { canEdit => true }
        posts => inertia::defer(async move || {
            Post::query().filter(Post::user_id.eq(user_id)).get().await
        }).group("posts").rescue(),
        recent => inertia::optional(async move || {
            Activity::recent_for(user_id).await
        }),
    })
}
```

## Forms, Validation, Flash Data & Redirects

- **Validation:** Extract `Valid<T>` (or `request.validate::<T>().await?`). Failures auto-redirect back and populate Inertia's `errors` prop. For manual domain errors, call `laravel::validation::invalid!(name => "Already taken.");`.
- **Flash vs. Session Flash:** Use `inertia::flash("toast", "Saved!")?` (or `inertia::render(...).flash(...)`, or `inertia.flash(...).back()` with `Inertia` extractor). Delivered in `usePage().flash` (typed `unknown`—narrow with `typeof toast === 'string'`) so browser Back does not re-trigger toasts.
- **Redirects:** `PUT`/`PATCH`/`DELETE` `302` redirects auto-convert to `303` when `HandleInertiaRequests` ran. For external domains (e.g., Stripe Checkout) or full-page reloads, return `inertia::location("https://...")`.
- **Prefetch guard:** Check `request.prefetch()` in handlers to skip side effects (view counters) on `<Link prefetch>` hovers.

### Handling `TokenMismatch` (Expired CSRF Pages) & Custom Error Pages

Because CSRF middleware runs *before* `HandleInertiaRequests`, `TokenMismatch` bypasses Inertia's `302 → 303` rewrite and `inertia::flash`. Register a renderer in `src/app.rs`:

```rust,ignore
use laravel::http::middleware::TokenMismatch;
use laravel::prelude::*;

Application::configure().with_errors(|errors, _| {
    errors.render(|_: &TokenMismatch, request, _| {
        if request.header("X-Inertia").is_some() {
            // WHY: 303 forces GET after PUT/PATCH/DELETE; Redirect::with uses session flash -> props.status
            return Some(Redirect::back().status(303).with("status", "The page expired. Please try again."));
        }
        None
    });
});
```

For domain-specific error pages, call `request.inertia()?.render("Billing/CardDeclined", props! { ... })` inside `errors.render(...)` and return `Some((status, page).into_response())`.

## Live Props (Inertia Client >= 3.11 + Reverb)

Attach `.live(inertia::on(&event)?)` (all event channels) or `.live(inertia::on_channel::<E>(Channel::private("orders")?))` (single channel; uses `#[derive(Event)]` default name—use `inertia::on` if overriding `broadcast_as`). Chain `.throttle(5.seconds())` (default 1s) to coalesce bursts:

```rust,ignore
order => inertia::lazy(async move || Order::find(order_id).await)
    .live(inertia::on(&OrderUpdated { order_id })?)
    .throttle(2.seconds()),
```

To avoid thundering-herd partial reloads, implement `Broadcast::broadcast_props(&self)` returning `json!({ "order": ... })` to push values directly (only for data every channel subscriber is authorized to see!) and dispatch with `broadcast::event(ev).to_others().await?`. Wire `createInertiaApp({ live: echo(), serverHead: true })` with `configureEcho({ broadcaster: 'reverb', namespace: false })`.

## SSR, History Encryption & DevTools

- **History encryption:** Enable globally in `HandleInertiaRequests::configure` or per-page via `.encrypt_history(true)`. Call `inertia::clear_history()?` on logout so Back cannot decrypt cached history state.
- **SSR:** Set `INERTIA_SSR=true`. Dev uses Vite on-demand; production requires `npm run build:ssr` **before** booting the binary (checked once at startup outside debug mode) plus `node bootstrap/ssr/app.js`. Falls back to CSR automatically if SSR is unreachable. Keep server/client renders deterministic (pass timestamps/random values from Rust or use `useEffect`).
- **DevTools:** Set `INERTIA_DEVTOOLS_ENABLED=true` (`APP_ENV=local`, loopback only; add tunnels via `INERTIA_DEVTOOLS_HOSTS=*.ngrok.app`).

## Testing with `assert_inertia()`

```rust,ignore
use laravel::testing::prelude::*;

#[laravel::test]
async fn dashboard_and_partial_reloads(app: Application) {
    let page = app.get("/dashboard").await.assert_inertia();

    page.component("Dashboard") // WHY: also verifies resources/js/pages/Dashboard.tsx exists
        .has("user")
        .missing("stats")
        .deferred("default", &["stats"])
        .first("posts", |post| {
            post.equals("title", "Hello")
                .satisfies("views", |v: u64| v > 10)
                .etc() // WHY: scoped closures fail on unasserted keys unless `.etc()` is called
        });

    page.load_deferred_props().await.has("stats.visits");
    page.reload_only(&["posts"]).await.has_count("posts", 1).missing("head");
}
```
