---
name: laravel-rust-validation-and-input
description: Guides typed request validation, query parsing, file upload checks, PATCH partial-update semantics, named error bags, and custom async validation rules in Laravel for Rust (`laravel-rust 0.3.0` beta, Rust Edition 2024 / MSRV 1.99): `#[laravel::input(fills = Model)]` + `Valid<T>` / `ValidRequest<T>`, required authorization (`#[validate(anyone | authenticated | authorize(Policy::method, route("...")))]` or `ValidatesRequest`), lenient `#[laravel::query]` + `Query<T>`, `Sometimes<T>` / `Sometimes<Option<T>>`, `#[transform(lowercase | uppercase)]`, `laravel::numeric::Decimal`, `UploadedFile` (`image`/`mimes`/`extensions`), `unique`/`exists` with `ignore`/`filter`, `invalid!`/`InvalidInput`, `#[validate(form = "...")]` error bags, and `ValidationRule`. Use when defining input or query structs, validating forms/APIs/uploads, or writing custom rules.
---

# Laravel for Rust (`0.3.0`) Validation & Typed Input

Distilled from the official **`laravel-rust 0.3.0` (commit `d1b762b2`, Rust Edition 2024 / MSRV 1.99)** documentation (`validation.md`, `requests.md`) and starter skill `validation-and-input`.

> **Version Pin & Drift Guard:** Grounded in **`laravel-rust 0.3.0`** (beta, commit `d1b762b2`, Rust Edition 2024 / MSRV 1.99). Because pre-1.0 `0.x` releases may change APIs and attributes, run `cargo pkgid laravel-rust` and inspect the installed crate's bundled `docs/validation.md` whenever the app's `0.x` minor version differs.

> **Scope Distinction:** For routing, `Request` headers/negotiation/signed URLs, middleware (`LimitUploads`, `TrimStrings`), sessions, and `with_errors`, use `laravel-rust-routing-handlers-middleware-and-errors`. For app bootstrap, config sections, DI container, and Jiff time/string utilities, use `laravel-rust-architecture-container-and-lifecycle`.

## Core Engineering Rules

1. **Keep Body & Query Strictly Separated and Never Use Raw Axum Input Extractors:**
   - Use `#[laravel::input]` + `Valid<T>` (or `ValidRequest<T>` when the handler also needs `Request`) for request bodies, placed **last** in handler arguments. Use `#[laravel::query]` + `Query<T>` for query strings (any argument position; lenient on fields with `Option<T>`, `#[default]`, or `#[default = value]`; `400` on missing/invalid required fields).
   - Never use Axum's `Form<T>`, `Json<T>`, or `Query<T>`—they bypass Laravel's `422` JSON formatting, web redirect-back, and session error/old-input flashing.
2. **Require Explicit Authorization & Mass-Assignment Bounds on Every Input Struct:**
   - Every top-level `#[laravel::input]` validated from a request **must** declare `#[validate(anyone)]`, `#[validate(authenticated)]`, `#[validate(authorize(PostPolicy::update, route("post")))]`, or implement `ValidatesRequest::authorize` (omitting it fails to compile; nested/item structs do not need it).
   - Attach `#[laravel::input(fills = Post)]` when writing to a model so `create!(Post { ..form })` / `update!(post { ..form })` only touches declared fields and ignores unmapped extra keys.
3. **Use Rust Types for Type Safety, `Decimal` for Money & `Sometimes<T>` for `PATCH`:**
   - Let Rust field types enforce structure (`u32`, `civil::Date`, `Timestamp`, `Uuid`, `Ulid`, `IpAddr`, `#[derive(Enum)]`, `#[derive(Newtype)]`, `laravel::hash::Password` for secrets) instead of redundant string/int rules; always use `laravel::numeric::Decimal` (never `f64`) for money.
   - Use `Option<T>` for nullable form fields (empty strings become `null` via `ConvertEmptyStringsToNull`), `Sometimes<T>` for `PATCH` fields where omission means "keep current value", and `Sometimes<Option<T>>` where explicit `null` means "clear it".
4. **Guard Expensive Rules & File Uploads with `bail`, `max_items`, Magic-Byte Checks & `LimitUploads`:**
   - Order cheap checks first with `bail` before DB rules (`unique`/`exists`) or async custom rules (`#[validate(bail, required, max_length(255), unique(Post::title))]`); always pair `each(exists(...))` with `bail` + `max_items(...)`.
   - Use `image` (rejects SVG) and `mimes("pdf")` for magic-byte inspection; use `extensions("csv")` only for headerless text formats; ensure `LimitUploads` exceeds your largest `max_kilobytes`.
5. **Scope Multi-Form Errors, Post-Validation Checks & Custom Rules Cleanly:**
   - Use `#[validate(form = "login")]` (or hidden `<input name="_form">` for repeated forms) to isolate error bags across Inertia (`errorBag="login"`) and MiniJinja (`error("email", form="login")`).
   - Return post-validation domain failures with `invalid!(field => "msg")` or `InvalidInput::new()` (auto-scoped to the validated form); keep one-off `ValidationRule` types in the handler file and reusable rules in `src/rules.rs` or `src/rules/`.

## Verification Commands

```sh
cargo pkgid laravel-rust
cargo test
cargo clippy --workspace --all-targets -- -D warnings
```

## Reference Guides

- **[Request, Query & Upload Validation](./references/request-query-and-upload-validation.md)** — `#[laravel::input]` + `Valid<T>`/`ValidRequest<T>`, `#[laravel::query]` leniency, `#[transform(...)]`, `#[derive(Enum)]`/`Newtype`/`Password`/`Decimal`, full built-in rule catalog (text, numbers, dates, formats, DB `unique`/`exists` with `ignore`/`filter`, passwords, `UploadedFile`), conditionals, nested objects, lists/maps, and non-request `#[derive(Validate)]`.
- **[Custom Rules, `PATCH` Semantics, `ValidatesRequest` & Error Bags](./references/custom-rules-patch-semantics-and-error-bags.md)** — `Sometimes<T>` vs `Sometimes<Option<T>>`, `ValidatesRequest` (`authorize` + dynamic `rules`), `request.validate::<T>()` + `ValidationError`, `invalid!`/`InvalidInput`, `#[validate(form = "...")]` & `_form` error bags, custom messages/labels/placeholders, async `ValidationRule`, and validation test assertions.
