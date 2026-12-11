# Utilities: Jiff Time, Strings, Identifiers & Lottery (`laravel-rust 0.3.0`)

## Dates & Time (`laravel::time` — Re-Exported Jiff)

Laravel re-exports Jiff under `laravel::time` with an embedded IANA timezone database. There is **no** application-wide timezone config: clocks, test time travel, and scheduled tasks always run in UTC.

### Choosing the Right Time Type

| Type | Use For | Notes |
| --- | --- | --- |
| `ZonedDateTime` | Current time (`laravel::now()`), display formatting, DST-aware calendar math | Always UTC from `laravel::now()`; convert for display via `.in_tz("America/Chicago")?` |
| `Timestamp` | Database columns (`timestamps()`, `soft_deletes()`), instant comparisons, JSON/Inertia | Truncated to microsecond precision (`DB_TIME_PRECISION`); serializes as RFC 3339 |
| `civil::Date` | Calendar date without time (`laravel::time::today()`, birthdays, `date` columns) | Construct via `civil::date(2026, 10, 5)` or parse `"2026-10-05".parse()?` |
| `ExactDuration` | Stored/configured durations (e.g., `config.session.lifetime`, `#[env(..., seconds)]`) | Derefs to `std::time::Duration`; compares directly with spans (`lifetime > 1.hour()`); assign via `2.hours().into()` |

### Clock, Arithmetic, Comparisons & Formatting

```rust,ignore
use laravel::prelude::*;
use laravel::time::{Timestamp, Unit, ZonedDateTime, civil};

// WHY: Always read the clock via laravel::now() (never SystemTime::now() or ZonedDateTime::now())
// so tests can control time with app.travel(...).
let now: ZonedDateTime = laravel::now();
let local = now.in_tz("America/Chicago")?;

// Calendar-aware arithmetic via Dates + ToSpan (prelude)
let next_month = now.plus(1.month());          // Jan 31 + 1 month -> Feb 28 (DST-safe)
let ago = now.minus(3.days());
let window = now.plus(2.hours().minutes(30));

// Period boundaries (return Result)
let start = now.start_of_day()?;
let end = now.end_of_day()?;
let first = now.first_of_month()?;
let last = now.last_of_month()?;
let rounded = now.round(Unit::Minute)?;

// Comparisons & differences
if user.created_at.plus(30.days()).is_past() { /* trial expired */ }
let is_local_today = user.created_at.in_tz("America/Chicago")?.is_today();
let days_left = laravel::now().timestamp().diff_in_days(&trial_ends_at);
let remaining = laravel::now().until((Unit::Day, &deadline))?; // .get_days(), .get_hours()

// Formatting (strftime; panics on invalid format — test your format strings!)
let label = local.format("%B %-d, %Y");        // "October 5, 2026"
let rel = user.created_at.for_humans();        // "3 minutes ago" / "in 4 weeks" / "today"
let compact = user.created_at.compact_for_humans(); // "3m ago"
```

- **Untrusted spans:** For user-supplied offsets, use Jiff's `checked_add` / `checked_sub` instead of `plus` / `minus` to return `Err` instead of panicking outside years `-9999..=9999`.
- **Views / MiniJinja:** `{{ post.created_at|date }}`, `{{ post.created_at|date("%b %-d, %H:%M") }}`, `{{ post.created_at|date(tz="America/Chicago") }}`, `{{ post.created_at|for_humans }}`.
- **Durations in APIs:** Pass spans directly (`cache::put("k", v, 10.minutes()).await?`); job delays and signed URL expirations also accept target dates like `laravel::now().end_of_day()?`.
- **Testing:** Advance the test clock with `app.travel(31.days());` inside `#[laravel::test]`.

---

## Strings & Cryptographic Identifiers (`laravel::str`)

The `Str` extension trait (imported by `use laravel::prelude::*;`, or `use laravel::str::Str;`) operates on **Unicode characters**, never raw bytes (`"这是一段中文".take(2)` → `"这是"`). Slicing methods return `&str`; transforming methods return `String`.

### High-Signal `Str` Methods

| Category | Methods & Examples | Notes |
| --- | --- | --- |
| Case & Slugs | `.snake()`, `.kebab()`, `.studly()`, `.camel()`, `.title()`, `.headline()`, `.upper_first()`, `.lower_first()`, `.split_upper()`, `.slug()`, `.slug_with("_")`, `.ascii()` | `.slug()` keeps accents (`"Café"` → `"café"`); chain `.ascii().slug()` to strip accents |
| Plurals | `.plural()`, `.singular()` | English rules; preserves casing on last word (`"BlogPost".plural()` → `"BlogPosts"`) |
| Substrings | `.after(s)`, `.after_last(s)`, `.before(s)`, `.before_last(s)`, `.between(a, b)`, `.between_first(a, b)`, `.chop_start(p)`, `.chop_end(s)`, `.take(n)` | Returns the full string unchanged if search is absent |
| Replacing | `.start(p)`, `.finish(s)`, `.replace_start(a, b)`, `.replace_end(a, b)`, `.replace_last(a, b)`, `.swap(&[(a, b)])` | `start`/`finish` are idempotent; use `std` `.replace` / `.replacen` for global/first replace |
| Truncating | `.limit(n)`, `.limit_with(n, " →")`, `.words(n)`, `.words_with(n, "...")`, `.excerpt("term", radius) -> Option<String>`, `.word_wrap(w)`, `.word_count()` | Suffix is added only when truncated and excluded from limit count |
| Cleaning & Masking | `.pad_start(w, c)`, `.pad_end(w, c)`, `.pad_both(w, c)`, `.mask('*', 3..)` / `.mask('*', ..12)`, `.squish()`, `.deduplicate('/')`, `.digits()` | `mask` range is in Unicode character positions from start |
| Wildcard Match | `"posts/1/edit".resembles("posts/*")` | Case-sensitive full-string glob (`*` matches 0+ chars); use `regex` crate for complex patterns |

### CSPRNG Tokens & Chronological IDs (`laravel::str`)

```rust,ignore
use laravel::str::{self, Ulid, Uuid};

let token: String = str::random(40);       // 40 alphanumeric chars from OS CSPRNG
let password: String = str::password(16);  // Letters, digits, symbols from OS CSPRNG
let v4: Uuid = str::uuid();                // Random UUID v4
let v7: Uuid = str::uuid7();               // Time-ordered UUID v7 (B-tree friendly PK)
let ulid: Ulid = str::ulid();              // Time-ordered ULID (B-tree friendly PK)
```

> **Primary Key Choice:** Prefer `str::uuid7()` or `str::ulid()` over random `str::uuid()` for database primary keys to avoid B-tree page fragmentation. Models with a `Uuid` or `Ulid` primary key auto-generate IDs on creation—only call `uuid7()` / `ulid()` directly for non-PK identifiers.

---

## Probabilistic Sampling (`laravel::lottery::Lottery`)

Use `Lottery::odds(wins, out_of).draw()` for per-request sampling (e.g., extra diagnostics on 1/100 requests, or survey prompts on 1/20 visits). Laravel internally uses a `2/100` lottery to prune expired database sessions.

```rust,ignore
use laravel::lottery::Lottery;

let show_survey = Lottery::odds(1, 20).draw();
```

- **Sticky Per-User Rollouts:** Every `.draw()` is independent. If a user should keep their rolled outcome (e.g., 10% feature rollout), draw inside a **feature flag** instead so Laravel persists the result per user.
- **Deterministic Testing (Per-App Isolated):**

| Helper | Behavior in Current Test `Application` |
| --- | --- |
| `Lottery::always_win()` | Every draw returns `true` (safest for HTTP tests) |
| `Lottery::always_lose()` | Every draw returns `false` |
| `Lottery::fix([true, false])` | Supplies fixed sequence in global draw order, then resumes random |
| `Lottery::determine_results_normally()` | Restores random draws |

> **HTTP Test Pitfall with `Lottery::fix`:** Session middleware draws for garbage collection **before** your handler runs, and middleware like `ShareFeatures` may draw too. In HTTP tests, prefer `Lottery::always_win()` / `Lottery::always_lose()` (or `feature::fake` for feature flags) over `Lottery::fix`.
