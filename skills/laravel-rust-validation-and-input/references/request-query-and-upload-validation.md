# Request, Query & Upload Validation (`laravel-rust 0.3.0`)

## Body Input (`#[laravel::input]`) vs. Query Input (`#[laravel::query]`)

| Aspect | `#[laravel::input]` + `Valid<T>` / `ValidRequest<T>` | `#[laravel::query]` + `Query<T>` |
| --- | --- | --- |
| Source | Request body **only** (form, JSON, multipart) | Query string **only** |
| Handler Position | **Must be last** (consumes body; max 1 per handler) | Any position (does not consume body) |
| Authorization | **Required** (`anyone`, `authenticated`, `authorize(...)`, or `ValidatesRequest`) | Not required |
| On Invalid Input | Web: `302` back with errors + old input; API/JSON: `422` JSON | Fields with `Option<T>`, `#[default]`, or `#[default = v]` **silently fall back**; required fields return `400` (`InvalidInput`) |
| Model Fill | `#[laravel::input(fills = Post)]` enables `create!(Post { ..form })` | N/A (add `#[derive(Serialize)]` to pass filters back as Inertia props) |

```rust,ignore
use laravel::model::create;
use laravel::prelude::*;
use laravel::validation::ValidRequest;

#[laravel::input(fills = Post)]
#[validate(authenticated)]
pub struct StorePost {
    #[validate(bail, required, max_length(255), unique(Post::title))]
    pub title: String,
    #[transform(lowercase)] // Runs before validation rules, dynamic rules(), and handler; old input keeps raw text
    #[validate(required, max_length(100))]
    pub slug: String,
    #[validate(required)]
    pub body: String,
}

// Use ValidRequest<T> when you need both validated fields AND Request (e.g. IP address)
pub async fn store(
    Authenticated(user): Authenticated<User>,
    input: ValidRequest<StorePost>,
) -> laravel::Result<Redirect> {
    let (form, request) = input.into_parts();
    let post = create!(Post { user: &user, ip_address: request.ip().to_string(), ..form }).await?;

    Ok(redirect!(posts::show, &post))
}
```

### Lenient Query Structs (`#[laravel::query]`)

```rust,ignore
#[laravel::query]
#[derive(Serialize)]
pub struct IssueFilters {
    pub priority: Option<Priority>,      // ?priority=bogus -> None
    #[default]
    #[validate(max_length(100))]
    pub q: String,                       // ?q= or >100 chars -> ""
    #[default = 1]
    #[validate(min_value(1))]
    pub page: u32,                       // ?page=0 or ?page=abc -> 1
    #[default]
    pub labels: Vec<i64>,
}
// Also callable via `request.query::<IssueFilters>().await?` when handler already takes `Request`.
```

---

## Strong Types, Normalization & Non-Request Validation

- **Enums & Newtypes:** Derive `Enum` (`#[derive(Serialize, Deserialize, Enum)]` with `#[serde(rename_all = "snake_case")]`)—rules like `one_of("draft")` match Serde names. Derive `Newtype` on single-field wrappers (`struct CategoryId(i64)`) to inherit inner validation.
- **Money & Decimals:** Always use `laravel::numeric::Decimal` (never `f64`); pair with `#[validate(required, decimal(2), min_value(0))]`.
- **Passwords:** Always use `laravel::hash::Password` (never `String`)—automatically redacted from logs and excluded from flashed old input. Configure app-wide defaults in `src/app.rs` via `app.instance(PasswordRule::min(8).letters().mixed_case().numbers())`, or override per field with `password(min = 12, symbols)`. Use `current_password` to verify against the logged-in user.
- **Checkboxes:** Browsers omit unchecked boxes; mark optional `bool` checkboxes `#[serde(default)]`, and required consent checkboxes `#[validate(accepted)]`.
- **Input Transforms:** `#[transform(lowercase)]` and `#[transform(uppercase)]` work on `String`, `Newtype(String)`, `Option`, `Sometimes`, `Box`, `Vec`, sets, and maps across `Valid<T>`, `ValidRequest<T>`, `request.parse()`, `request.json()`, and `Query<T>`.
- **Outside a Request (CLI / CSV imports):** Derive `#[derive(Validate)]` (and optionally `#[derive(Validate, Fill)]` + `#[fills(Post)]`) and call `record.validate().await?`.

---

## Built-In Rule Catalog (`#[validate(...)]` / `Rule::*`)

> Most rules skip missing fields, blank strings, and `null` on `Option` fields. Add `required` when empty values must fail. Presence failures skip remaining rules on that field automatically; use `bail` to stop on any first failure (e.g., before DB queries).

| Category | Rules | Key Details & Pitfalls |
| --- | --- | --- |
| **Text & Choices** | `string`, `min_length(n)`, `max_length(n)`, `one_of("a", "b")`, `not_one_of(...)`, `confirmed`, `same(f)`, `different(f)`, `alpha`, `alpha_num`, `alpha_dash`, `ascii`, `lowercase`, `uppercase`, `starts_with(...)`, `ends_with(...)`, `doesnt_start_with(...)`, `doesnt_end_with(...)`, `digits(n)`, `digits_between(a, b)`, `min_digits(n)`, `max_digits(n)` | Lengths count **Unicode characters** (inclusive). `confirmed` checks `<field>_confirmation`. Combine `ascii, alpha_dash` for ASCII usernames |
| **Numbers** | `min_value(n)`, `max_value(n)`, `between(a, b)`, `gt(f)`, `gte(f)`, `lt(f)`, `lte(f)`, `decimal(n)` / `decimal(a, b)`, `multiple_of(n)` | `gt`/`gte`/`lt`/`lte` **always name another field** (never a literal—use `min_value`/`max_value` for literals). `decimal(2)` requires exact digit count (`"12.50"` passes; `"12.5"` fails) |
| **Dates & Times** | `date`, `datetime`, `date_format("%d/%m/%Y")`, `timezone`, `after(f)`, `after_or_equal(f)`, `before(f)`, `before_or_equal(f)`, `date_equals(f)`, `after_today`, `today_or_after`, `before_today`, `today_or_before` | Use `civil::Date` (`date`) and `Timestamp` (RFC 3339 `datetime`). `<input type="datetime-local">` has no offset—validate with `date_format("%Y-%m-%dT%H:%M")` on `String`. `today_*` compares in **UTC** |
| **Formats** | `email`, `url`, `url("https", "wss")`, `uuid`, `uuid(7)`, `ulid`, `ip`, `ipv4`, `ipv6`, `mac_address`, `hex_color`, `json`, `base64`, `regex(r"\A...\z")`, `not_regex(...)` | Prefer typed fields (`Uuid`, `Ulid`, `IpAddr`) over rules on `String`. Rust `regex` has no `/` delimiters or look-around; anchor with `\A...\z` |
| **Presence** | `required`, `filled`, `present`, `missing`, `prohibited`, `accepted`, `declined` | `0` and `false` pass `required`; `null`, `""`, and `[]` are empty. `prohibited` does **not** short-circuit later rules |
| **Conditionals** | `required_if(f, v)`, `required_unless`, `required_with`, `required_with_all`, `required_without`, `required_without_all`, `required_if_accepted`, `required_if_declined`, `prohibited_if`, `prohibited_unless`, `prohibited_if_accepted`, `prohibited_if_declined`, `prohibits`, `accepted_if`, `declined_if`, `present_*`, `missing_*` | Declare target field `Option<T>`. References sibling or nested Rust field names (`shipping.country`), checked at compile time even with `#[serde(rename_all)]`. Matches `"on"`/`true` and `"2"`/`2` |
| **Lists & Maps** | `min_items(n)`, `max_items(n)`, `distinct`, `contains("v")`, `doesnt_contain("v")`, `list`, `each(...)`, `allowed_keys(...)`, `required_keys(...)` | Nested `#[laravel::input]` structs in `Vec<Item>` / `HashMap<String, Item>` auto-validate; errors use dot paths (`items.2.quantity`, `titles.fr`) |

### Database Rules (`unique` & `exists`)

```rust,ignore
// Column type must match field type at compile time!
#[validate(required, email, unique(User::email, ignore = user))]           // Ignore logged-in user
#[validate(required, unique(Team::name, ignore = route("team")))]          // Ignore route-bound model
#[validate(required, exists(Category::id, filter = Category::archived_at.is_null()))]
#[validate(bail, max_items(10), each(exists(Label::id, filter = Label::project_id.eq(route::<Project>("project")))))]
```

- Without a model, pass table/column names: `exists("categories", "id", filter = col("archived_at").is_null())`.
- PostgreSQL/SQLite text comparisons are case-sensitive—pair email `unique` with `#[transform(lowercase)]`.

### Uploaded Files (`laravel::http::UploadedFile`)

- Rules: `file`, `image` (JPEG/PNG/GIF/BMP/WebP only—**rejects SVG**), `mimes("pdf", "video/*")`, `extensions("csv")`, `min_kilobytes(10)`, `max_kilobytes(2048)`.
- `image` and `mimes` inspect **magic bytes**; plain-text formats like CSV have no signature, so `mimes("csv")` rejects all CSVs—use `extensions("csv")` instead.
- Multi-file inputs (`photos[]`) use `Vec<UploadedFile>` with `min_items` / `max_items`; rules check every file. Ensure route `LimitUploads` exceeds `max_kilobytes`.
