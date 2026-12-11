# MiniJinja Views, Templates, Vite CSP/SRI & Server Head Metadata

> Pinned to `laravel-rust 0.3.0` (commit `d1b762b2`).

## Views, Data Passing & Fragment Rendering

Views live in `resources/views/*.html`, use dot notation (`admin.profile` → `resources/views/admin/profile.html`), and are rendered with MiniJinja. Every view automatically receives `app_name` and `app_url`.

| Operation | API | Notes |
| --- | --- | --- |
| Return HTML response | `view("users.index", data! { users, title => "Users" })` | Or pass any `#[derive(Serialize)]` struct, or `()` |
| Render to `String` | `view("reports.summary", data! { ... }).render()?.into_string()` | Returns `laravel::Result<Html>` |
| Check existence | `laravel::view::exists("admin.profile")` | Checks app views and package namespaces |
| Trusted raw HTML | `view("posts.show", data! { post }).with_html("body", Html::raw(html))` | **Never** pass unsanitized user HTML |
| Render single block | `.fragment("results")` / `.fragment_if(cond, "results")` | Ideal for HTMX / partial swaps without duplicating templates |
| Global shared data | `views.share("support_email", ...)` in `with_views` | Lowest precedence |
| Request shared data | `laravel::view::share("user", user)` in `#[middleware]` | Overrides global; overridden by direct `view(...)` data |
| Static view route | `route.view("/about", "about")` | No handler needed |

**Deployment & Reloading:** In debug mode, templates reload from disk on every render. Outside debug mode, templates are compiled once and cached until restart—ship `resources/views/` alongside your binary under the app's base path.

```rust,ignore
// Fragment rendering for full-page + HTMX/partial updates in one handler
use laravel::prelude::*;
use laravel::view::View;

#[laravel::query]
pub struct Search { #[default] q: String, fragment: Option<String> }

pub async fn index(Query(search): Query<Search>) -> laravel::Result<View> {
    let users = User::query().filter(User::name.contains(&search.q)).get().await?;
    let partial = search.fragment.as_deref() == Some("results");

    Ok(view("users.index", data! { users }).fragment_if(partial, "results"))
}
```

### Package Namespaces, Custom Engines & Custom MiniJinja Filters

- **Package views:** Embed with `app.views().namespace("billing", laravel::embed!("resources/views"))` in `ServiceProvider::register`, reference as `billing::invoice`, and override in apps at `resources/views/vendor/billing/invoice.html`.
- **Custom extensions:** Implement `laravel::view::Engine` (`fn render(&self, template: &Template<'_>) -> laravel::Result<Html>`) and register via `app.views().engine("md", Markdown)`.
- **Custom filters/functions:** Register in `with_views` via `views.minijinja(|env| { env.add_filter(...); env.add_function(...); })`. MiniJinja is re-exported at `laravel::view::minijinja`.

## MiniJinja Template Idioms & Security Pitfalls

- **Strict undefined variables:** Referencing a missing variable fails with a `500` error (pointing to file/line in debug mode). Guard optional variables with `{% if user is defined and user is not none %}` or `{{ title|default(app_name) }}`.
- **Safe JS serialization:** Use `{{ points|js }}` in `<script>` blocks and double-quoted HTML attributes (`x-data="{ points: {{ points|js }} }"`). **Never** use `{{ points|tojson }}` inside double-quoted attributes—it does not escape `"` and enables attribute breakout.
- **Built-in Laravel helpers:**
  - `{{ vite("resources/css/app.css") }}` and `{{ vite_react_refresh() }}` (every direct entry point must be in `vite.config.ts` `input`).
  - `{{ url("/about") }}`, `{{ route("posts::show", post, page=2) }}` (not checked by `rustc`—test views in HTTP tests!), `{{ vendor_asset("pkg", "app.css") }}`.
  - `{{ csrf_field() }}`, `{{ csrf_token() }}`, `{{ session("status") }}` — require `web` group session middleware.
  - `{{ old("email", user.email) }}` (never returns password fields), `{{ error("email") }}` / `{{ error("email", form="login") }}`, and `errors` map.
  - Date filters on ISO timestamps: `|date("%b %-d, %H:%M", tz="America/Chicago")`, `|for_humans`, `|compact_for_humans`.
- **Macro component attributes:** Accept `attrs={}` and render `{{ attributes(attrs).merge(type="button", class=["btn", {"btn-primary": variant == "primary"}]) }}`. Supports `.only(..)`, `.except(..)`, `.has(name)`, `.get(name)`. Pass non-identifier defaults as a leading map: `.merge({"aria-label": label}, class="icon")`.

### Content Security Policy (CSP) Nonces & Subresource Integrity (SRI)

```rust,ignore
// src/http/middleware/csp.rs
use laravel::http::{Next, Request, Response, middleware};
use laravel::view;

#[middleware]
pub async fn csp_headers(request: Request, next: Next) -> Response {
    let nonce = laravel::str::random(32);
    view::use_csp_nonce(&nonce); // WHY: propagates nonce to vite(), vite_react_refresh(), and error pages

    next.run(request).await.with_header(
        "content-security-policy",
        format!("script-src 'nonce-{nonce}' 'strict-dynamic'; style-src 'nonce-{nonce}'"),
    )
}
```

In templates, emit `<script nonce="{{ csp_nonce() }}">...</script>`. For SRI hashes on production Vite tags, add `vite-plugin-manifest-sri` (`manifestSRI()`) to `vite.config.ts`—Laravel automatically emits `integrity="sha384-..."` from the production manifest (omitted during Vite dev server).

## Server-Side Head Metadata (`laravel::head`)

Search crawlers and social link previews read the initial HTML `<head>` before JS runs. `laravel::head` merges 5 layers from lowest to highest priority:

1. Fallback title (`APP_NAME`).
2. Global defaults in `Application::configure().with_head(|head, config| head.defaults(...))`.
3. Route group `.with_head(...)` → individual route `.with_head(...)`.
4. Handler/middleware `head::merge(...)` calls in execution order (accepts anything implementing `Into<Head>`, e.g., `From<&Product> for Head`).
5. Error responses: HTTP status reason title → `head.errors(...)` → `head.error(404, ...)` (omits canonical unless explicitly set).

```rust,ignore
// src/app.rs — global defaults & error page metadata
use laravel::head::{Feed, Head, Icon, ImageType, Media, OgType, Preload, Robots, TwitterCard};

Application::configure().with_head(|head, config| {
    head.defaults(
        Head::new()
            .title_template("%s | Acme") // default is "%s · {app name}"; bypass per-page with .exact_title(..)
            .description("Build something great.")
            .canonical()                 // strips query string; use .canonical_with_query(["page"]) if needed
            .og_type(OgType::Website)
            .og_site_name(&config.app.name)
            .twitter_card(TwitterCard::SummaryLargeImage)
            .theme_color("#ffffff")
            .theme_color_for(Media::Dark, "#111827")
            .icon(Icon::new("/favicon.svg").mime(ImageType::Svg))
            .preload("/fonts/inter.woff2", Preload::Font)
            .feed(Feed::atom("/feed.atom").title("Acme Atom")),
    );
    head.errors(Head::new().robots([Robots::NoIndex, Robots::Follow]));
    head.error(404, Head::new().description("Page not found."));
});
```

```rust,ignore
// Handler: dynamic OG + pagination + JSON-LD structured data
use laravel::head::schema::{Availability, Breadcrumbs, Offer, Product as ProductSchema};
use laravel::head::{self, Head, OgImage};

head::merge(
    Head::new()
        .title(&product.name) // WHY: og:title & twitter:title fall back to title automatically
        .description(&product.summary)
        .og_image(OgImage::new(&product.image_url).alt(&product.image_alt).size(1200, 630))
        .schema(
            ProductSchema::new().name(&product.name).offers(
                Offer::new().price(49.99).currency("USD").availability(Availability::InStock),
            ),
        )
        .schema(Breadcrumbs::new().item("Home", "https://example.com")),
);
// For paginated lists: head::merge(Head::new().paginated(&products));
```

- **Pitfall (JSON-LD empty fields):** Never pass empty strings or `None` into `laravel::head::schema` builders—debug mode fails the render with the offending field path, and production logs a warning and drops the entire schema.
- **Relative OG URLs:** Paths like `/images/shoes.jpg` are auto-expanded to absolute URLs. Page-level OG images replace global default OG images rather than appending.
- **Inertia integration:** Put `{{ inertia_head }}` in `resources/views/app.html` and `serverHead: true` in `createInertiaApp`. Omit Inertia's client-side `title` callback so server templates and client navigation match.

## Testing Views & Head Metadata

```rust,ignore
use laravel::testing::prelude::*;

#[laravel::test]
async fn product_view_and_head(app: Application) -> laravel::Result<()> {
    let response = app.get("/products/1").await;

    // View assertions inspect data passed directly to view(...) (not globally shared data)
    response
        .assert_view_is("products.show")
        .assert_view_has("product.name", "Trail Shoes")
        .assert_view_where("product", |p: Product| p.id == 1);

    // Works identically on HTML views and Inertia pages
    response
        .assert_head()
        .title("Trail Shoes | Acme")
        .meta("og:title", "Trail Shoes | Acme")
        .link("canonical", "http://localhost/products/1")
        .schema("Product")
        .missing("robots");

    Ok(())
}
```
