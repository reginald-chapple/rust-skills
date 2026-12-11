# Custom Rules, `PATCH` Semantics, `ValidatesRequest` & Error Bags (`laravel-rust 0.3.0`)

## `PATCH` / Partial-Update Semantics (`Sometimes<T>`)

An `Option<T>` cannot distinguish a field omitted from a JSON `PATCH` (keep existing value) from an explicit `null` (clear existing value). Use `laravel::validation::Sometimes<T>`:

```rust,ignore
use laravel::validation::Sometimes;

#[laravel::input(fills = User)]
#[validate(authenticated)]
pub struct EditProfile {
    #[validate(required, max_length(255))] // "Not empty, if sent"
    pub name: Sometimes<String>,
    #[validate(max_length(1000))]          // Absent -> keep; null/blank -> clear
    pub bio: Sometimes<Option<String>>,
}
```

| Incoming Request | `name: Sometimes<String>` | `bio: Sometimes<Option<String>>` |
| --- | --- | --- |
| `{}` (omits both) | `Sometimes::Missing` (all rules skipped, incl. `required`) | `Sometimes::Missing` |
| `{"name": "Taylor"}` | `Sometimes::Present("Taylor")` | `Sometimes::Missing` |
| `{"bio": null}` or `{"bio": ""}` | `Sometimes::Missing` | `Sometimes::Present(None)` |
| `{"name": null}` or `{"name": ""}` | Validation fails: `"The name field is required."` | `Sometimes::Missing` |

- **Helpers:** `.present() -> Option<&T>`, `.is_missing()`, `.is_null()` (on `Sometimes<Option<T>>`).
- **Model Fill:** When passing a `fills = Model` struct to `update!(user { ..input })`, Laravel automatically skips every `Sometimes::Missing` field so existing DB columns remain untouched.

---

## `ValidatesRequest`: Request-Dependent Authorization & Dynamic Rules

Implement `ValidatesRequest` (instead of `#[validate(anyone | authenticated)]`) whenever authorization or rules depend on the incoming `Request`, route models, or other decoded fields on `self`:

```rust,ignore
use laravel::prelude::*;
use laravel::validation::{Rule, Rules, ValidatesRequest};

use crate::models::{Member, Product, User};

#[laravel::input]
pub struct StoreOrder {
    #[validate(required, min_value(1))]
    pub quantity: u32,
}

impl ValidatesRequest for StoreOrder {
    async fn authorize(request: &Request) -> laravel::Result<bool> {
        // Runs BEFORE validation. Returning Ok(false) -> 403; use laravel::abort!(403, "...") for custom reason.
        // Note: Returning false sends 403 to guests (attach Authenticate middleware to redirect guests to login).
        Ok(request.authenticated().await?)
    }

    async fn rules(&self, request: &Request, rules: Rules) -> laravel::Result<Rules> {
        // request.model caches per request so handler `product: Product` won't re-query.
        let product: Product = request.model("product").await?;

        // WHY: `rules` already contains struct-level #[validate] rules; `.field(...)` appends to them.
        // Note: Code-added rules use wire/JSON field names (e.g. "phoneNumber" under rename_all = "camelCase").
        // Combine Rule::unique/exists builders with other rules in a tuple `(Rule::max_length(255), Rule::unique(...))`!
        Ok(rules.field("quantity", [Rule::max_value(product.stock)]))
    }
}
```

- **Policy shorthand:** For policy-based authorization without boilerplate, write `#[validate(authorize(PostPolicy::update, route("post")))]` (or `#[validate(authorize(PostPolicy::create))]` when no model is needed).

---

## Manual Validation, Post-Validation Errors & Named Error Bags

### Matching `ValidationError` in a Handler (e.g., HTMX/Fragment Swaps)

```rust,ignore
use laravel::validation::ValidationError;

let form = match request.validate::<StorePost>().await {
    Ok(form) => form,
    Err(ValidationError::Invalid(errors)) => {
        return Ok(view("posts.create", data! {})
            .with_errors(errors)
            .with_input(&request)
            .fragment("form")
            .with_status(StatusCode::UNPROCESSABLE_ENTITY)
            .into_response());
    }
    Err(ValidationError::Failed(err)) => return Err(err), // DB/infra failure -> report as 500
};
```

### Post-Validation Business Errors (`invalid!` & `InvalidInput`)

```rust,ignore
use laravel::validation::{InvalidInput, invalid};

// Immediate abort-style validation error (supports dot paths and multiple messages)
invalid!(
    starts_on => "The room is already booked for some of those dates.",
    "items.0.quantity" => "Only 3 are left in stock.",
    format!("members.{index}.user_id") => ["Already a member.", "Limit reached."],
);

// Accumulate multiple errors across a loop
let mut errors = InvalidInput::new();
errors.add(format!("items.{index}.quantity"), "Insufficient stock.");
if !errors.is_empty() {
    return Err(errors.into()); // Or `return Ok(redirect!(cart::show).with_errors(errors));`
}
```

### Multi-Form Error Bags (`#[validate(form = "...")]` & `_form`)

- Annotate the input struct: `#[validate(anyone, form = "login")]`.
- For repeated forms sharing one struct (e.g., per-comment reply forms), submit `<input type="hidden" name="_form" value="reply-7">` (takes precedence over `form = "..."`).
- **Auto-scoping:** Handler errors from `invalid!` / `InvalidInput` / `auth.attempt` after `Valid<Login>` automatically inherit the active form bag (override via `errors.for_form("register")`).
- **Frontend:** Inertia `<Form action="/login" method="post" errorBag="login">` reads `errors.login.*`; MiniJinja uses `error("email", form="login")` and `form_errors.login`.

---

## Custom Messages, Labels & Async `ValidationRule`

```rust,ignore
#[laravel::input]
#[validate(anyone)]
pub struct StoreArticle {
    #[validate(
        required.message("Please enter your :attribute."),
        invalid = "Enter a valid number.", // Replaces type-decode error only (e.g. "two" for u32)
        label = "article title",           // Replaces :attribute in messages without changing error key
    )]
    pub title: String,
    #[validate(
        max_items(10).message("Choose at most :max tags."),
        each(required.message("Tag #:position can't be blank.")).label("tag").invalid("Invalid tag."),
    )]
    pub tags: Vec<String>,
}
```

Placeholders: `:attribute`, `:Attribute`, `:ATTRIBUTE`, `:min`, `:max`, `:digits`, `:other`, `:date`, `:value`, `:values`, `:format`, `:index` (0-based), `:position` (1-based).

### Writing Custom Async Rules (`ValidationRule`)

Place single-use rules in the handler file and reusable rules in `src/rules.rs` or `src/rules/`. Use any Rust expression directly inside `#[validate(..., AllowedEmailDomain)]` (or `Rule::custom(AllowedEmailDomain)` inside `ValidatesRequest::rules`).

```rust,ignore
use laravel::validation::{Field, Message, RuleError, ValidationRule};

pub struct AllowedEmailDomain;

impl ValidationRule for AllowedEmailDomain {
    // Override `fn implicit(&self) -> bool { true }` only if the rule must run on missing/blank/null values.
    async fn validate(&self, field: &Field<'_>) -> Result<(), RuleError> {
        let Some((_, domain)) = field.value.and_then(|v| v.as_str()?.rsplit_once('@')) else {
            return Ok(());
        };
        // field.name -> "items.0.email"; field.get("country") -> sibling InputValue (wire name);
        // field.input -> whole request InputValue; field.value.as_file() -> UploadedFile.
        if BlockedDomain::query().filter(BlockedDomain::domain.eq(domain.to_lowercase())).exists().await? {
            return Err(field.reject(
                Message::new("The :attribute domain :domain is not allowed.").with("domain", domain),
            ));
        }
        Ok(())
    }
}
```

- Returning `?` from a DB/HTTP failure inside `validate` produces `ValidationError::Failed` (reported as `500`), not a field error. Pair with `bail` and cheap rules first (`#[validate(bail, required, email, AllowedEmailDomain)]`).

---

## Testing Validation

```rust,ignore
// JSON / API assertions
app.post("/posts").json(json!({ "title": "", "body": "Hi" })).await
    .assert_status(422)
    .assert_invalid(&["title"])
    .assert_invalid_messages(&[("title", "required")])
    .assert_valid(&["body"]); // assert_valid(&[]) verifies zero validation errors

// Named error bag & browser form redirect-back
app.post("/login").json(json!({ "email": "bad" })).await.assert_invalid_in("login", &["email"]);
app.post("/posts").from("/posts/create").form([("title", ""), ("body", "Hi")]).await
    .assert_redirect_back_with_errors(&["title"])
    .assert_session_has_input("body", "Hi");
```
