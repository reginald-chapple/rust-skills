---
name: laravel-rust-frontend-inertia-and-minijinja
description: Guides frontend rendering in Laravel for Rust (`laravel-rust 0.3.0` beta baseline, `inertia-laravel-rust 0.1.2`, Rust Edition 2024): Inertia v3 + React/TypeScript/Tailwind v4/Vite Plus pages via `inertia::render` and `props!`, `HandleInertiaRequests` (`inertia::Middleware`), lazy/deferred/optional/merge/once/scroll/live props, `inertia::flash` vs. session flash, `TokenMismatch` 303 redirect handling, history encryption, SSR (`INERTIA_SSR=true`), MiniJinja `.html` views (`view`, `data!`, `Html::raw`, fragments, `attributes()`), CSP nonces + SRI, and server-side `laravel::head` SEO/Open Graph/JSON-LD metadata. Use when building or testing Inertia pages, shared props, MiniJinja views, layouts, Vite assets, or `<head>` metadata in a `laravel-rust` app.
---

# Laravel for Rust: Inertia v3, MiniJinja Views & Head Metadata

Distilled from the official **`laravel-rust 0.3.0`** docs (`inertia.md`, `views.md`, `templates.md`, `head.md`), **`inertia-laravel-rust 0.1.2`**, and the starter `inertia-frontend` skill.

> **Version Pin & Drift Guard:** Pinned to **`laravel-rust 0.3.0`** (commit `d1b762b2`), **`inertia-laravel-rust 0.1.2`** (commit `8a893eb`), Rust Edition 2024 / MSRV 1.99. Because `0.x` minor releases may evolve macros or signatures, run `cargo pkgid laravel-rust` (and `cargo pkgid inertia-laravel-rust`) and inspect the installed crate's bundled `docs/` whenever the app's `0.x` version differs.

> **Scope Distinction:** For routing, middleware registration, validation (`Valid<T>`), and auth (`Authenticated<User>`), use the HTTP/Auth Laravel for Rust skills. For Reverb WebSocket setup backing Inertia live props, use `laravel-rust-realtime-and-communications`.

## Core Engineering Rules

1. **Run `HandleInertiaRequests` on Every Inertia Route & Keep Shared Props Lean:**
   - Register `web.append(inertia::middleware(HandleInertiaRequests))` on the `web` middleware group in `src/app.rs`; calling `inertia::render` outside `web` (e.g., on `api` routes) returns a `500` error. End `src/routes/web.rs` with `route.fallback(async || laravel::abort(404))` so unmatched URLs render the Inertia `Error` component.
   - `HandleInertiaRequests::share` executes *before* the handler. Wrap expensive or handler-mutated shared values (like cart counts) in `inertia::lazy(async move || ...)` with a cloned `Session` handle, and always redirect after login/logout so `share` reloads the authenticated user.
2. **Use Owned Captures in Prop Callbacks & Never Expose Secrets in Props:**
   - `inertia::defer`, `inertia::optional`, `inertia::lazy`, `inertia::once`, and `inertia::scroll_with` closures run *after* the handler returns—capture owned values (`async move`) and clone/copy IDs before moving models into `props!`.
   - Every prop is serialized to the browser: omit sensitive fields with `#[serde(skip)]` (`PasswordHash`/`RememberToken` do not implement `Serialize`), and use `inertia::flash` (read via `usePage().flash`) for one-time toasts instead of props so Back-button history doesn't replay them.
3. **Handle Redirects, `TokenMismatch` 303s, External Locations & History Encryption Properly:**
   - Use `<Link>` and `<Form>` (or `useForm`) from `@inertiajs/react`; return `redirect!(...)` / `Redirect` after mutations (`laravel-rust` auto-converts `302` → `303` on `PUT`/`PATCH`/`DELETE` when `HandleInertiaRequests` ran). Use `inertia::location(url)` for cross-origin redirects (e.g., Stripe Checkout).
   - Because CSRF runs *before* `HandleInertiaRequests`, render `TokenMismatch` for `X-Inertia` requests with `Redirect::back().status(303).with("status", ...)` (session flash → `props.status`). For sensitive apps, enable `config.encrypt_history(true)` and call `inertia::clear_history()?` on logout.
4. **Prevent XSS & Attribute Breakouts in MiniJinja Views & Enforce CSP Nonces:**
   - MiniJinja auto-escapes `{{ ... }}` and fails on undefined variables (guard with `is defined` / `|default(...)`). Never pass untrusted HTML to `Html::raw` or `|safe`; use `{{ value|js }}` (never `|tojson` inside double-quoted attributes) when passing data to `<script>` or Alpine `x-data`.
   - For strict CSP, call `view::use_csp_nonce(&nonce)` in middleware so `vite(...)`, `vite_react_refresh()`, and built-in error pages emit `nonce="..."`; use `{{ csp_nonce() }}` on inline `<script>` tags. Outside debug mode, restart after `npm run build` (views and Vite manifest are cached at startup).
5. **Drive SEO & Social Metadata from `laravel::head` on the Server:**
   - Configure `with_head` defaults (`.canonical()`, Open Graph, Twitter, `head.errors(...)`) in `src/app.rs`, attach static metadata with `.with_head(...)` on routes, and call `head::merge(...)` in handlers before returning a `View` or `Page`.
   - Render `{{ head() }}` in MiniJinja layouts and `{{ inertia_head }}` + `createInertiaApp({ serverHead: true })` in Inertia apps (omit client-side `title` callback so crawlers and hydration agree). Test with `assert_inertia()`, `assert_view_is()`, and `assert_head()`.

## Verification Commands

```sh
cargo test                                         # Rust HTTP, assert_inertia(), assert_view_* & assert_head() tests
npm run types:check && npm run check               # TypeScript (tsc --noEmit) + Vite Plus lint/format
npm run build && npm run build:ssr                 # Production client + SSR bundle build
```

## Reference Guides

- **[Inertia v3 Protocol, Shared Props, Forms, Live Props & SSR](./references/inertia-protocol-shared-props-forms-and-ssr.md)** — `HandleInertiaRequests`, `props!` syntax, prop helpers (`defer`, `optional`, `lazy`, `once`, `merge`, `scroll`, `.live()`), forms/`Valid<T>`/`invalid!`, `TokenMismatch` 303 renderer, SSR, DevTools, and `assert_inertia()` testing.
- **[MiniJinja Views, Templates, Vite CSP/SRI & Server Head Metadata](./references/minijinja-views-templates-and-head.md)** — `view()`/`data!`/`Html::raw`, fragments, package namespaces, custom engines/filters, `attributes().merge(...)`, Vite CSP nonces & SRI, 5-layer `laravel::head` merging, JSON-LD `schema`, and `assert_view_*`/`assert_head()` tests.
