# Edition 2024 Doctests, Hidden Scaffolding & `compile_fail` Invariant Proofs

Distilled from **The Rustdoc Book (`documentation-tests.md`)**, **Rust 2024 Edition Guide (`rustdoc-doctests.md`, `rustdoc-nested-includes.md`)**, and **Clippy (`needless_doctest_main`, `test_attr_in_doctest`)**.

## 1. Edition 2024 Merged Doctests & `standalone_crate`

In `edition = "2024"` crates, `rustdoc --test` **combines compatible doctests into a single compiled binary** (cutting doctest compile times by 5–8× while still executing each doctest in its own isolated child process).

| Doctest Scenario | Merged Automatically? | Required Fence Tag & Rule |
| :--- | :---: | :--- |
| Standard examples, `?` `Result` tests, `should_panic`, `no_run` | **Yes** | Plain ```` ``` ```` (or ```` ```should_panic ```` / ```` ```no_run ````) |
| `compile_fail`, explicit `edition2021`, `#![feature(...)]`, `#[global_allocator]`, macro `$crate` definitions | *Auto-split* | `rustdoc` detects these automatically and compiles them separately |
| Asserting `std::panic::Location::caller().line()` or exact `std::any::type_name::<T>()` module paths | **Trap if merged!** | Annotate fence with ```` ```standalone_crate ```` so adding/editing sibling doctests never shifts line numbers or synthetic module names |
| Non-Rust text, wire protocols, or C snippets | *Not Rust* | Always tag ```` ```text ```` or ```` ```custom,{.language-c} ````; an untagged fence defaults to **compiled Rust**! |

> **Edition 2024 Nested `include!` Path Rule:** When `src/lib.rs` embeds `#![cfg_attr(doc, doc = include_str!("../README.md"))]` (or a `#[cfg(doctest)]` README harness) and a doctest inside `README.md` calls `include_str!("fixtures/sample.json")` or `include_bytes!(...)`, Edition 2024 resolves that path **relative to `README.md`**, *not* `src/lib.rs`.

---

## 2. Clean `# Examples` Without `.unwrap()`: Hidden `# ` Scaffolding

Readers copy-paste `# Examples` directly into production code. Never normalize `.unwrap()` in docs, and never write an explicit `fn main() { ... }` when nothing requires it (`clippy::needless_doctest_main`). Hide setup/error-return plumbing with leading `# ` lines (escape literal leading `#` in multiline strings/macros as `##`):

```rust
/// Parses a `"host:port"` endpoint string into a validated `(host, NonZeroU16)` pair.
///
/// # Errors
///
/// Returns [`EndpointError::MissingPort`], [`EndpointError::EmptyHost`], or
/// [`EndpointError::InvalidPort`] if `raw` is malformed or specifies port `0`.
///
/// # Examples
///
/// ```
/// use core::num::NonZeroU16;
/// # use doc_verify::{EndpointError, parse_endpoint};
///
/// let (host, port) = parse_endpoint("db.internal:5432")?;
/// assert_eq!(host, "db.internal");
/// assert_eq!(port.get(), 5432);
/// # Ok::<(), EndpointError>(())
/// ```
pub fn parse_endpoint(raw: &str) -> Result<(&str, core::num::NonZeroU16), EndpointError> {
    let (host, port_str) = raw.rsplit_once(':').ok_or(EndpointError::MissingPort)?;
    if host.is_empty() {
        return Err(EndpointError::EmptyHost);
    }
    let port_num: u16 = port_str.parse().map_err(|_| EndpointError::InvalidPort)?;
    let port = core::num::NonZeroU16::new(port_num).ok_or(EndpointError::InvalidPort)?;
    Ok((host, port))
}

/// Errors returned by [`parse_endpoint()`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum EndpointError {
    /// Input lacked a `':'` delimiter.
    MissingPort,
    /// Host portion before `':'` was empty.
    EmptyHost,
    /// Port was non-numeric, out of `u16` range, or zero.
    InvalidPort,
}
```

> **Whitespace Nuance on Implicit `Result` Doctests:** Write `# Ok::<(), EndpointError>(())` with `((` and `))` contiguous (`(())`, no spaces inside) so `rustdoc`'s preprocessor recognizes the implicit `Result`-returning body without needing a hidden `# fn main() -> Result<(), EndpointError> { ... # }`.

---

## 3. Documenting `async` Functions, Macros & `standalone_crate` Call-Sites

- **Async APIs without forcing a specific runtime dependency:** Define a tiny hidden single-poll/block-on helper or `async fn run() -> Result<...>` inside the doctest (or run under `tokio::runtime::Builder::new_current_thread()` when `tokio` is already a dependency) so `cargo test --doc` genuinely compiles and executes the future rather than falling back to `ignore`!
- **Ban `ignore` unless external hardware/FFI is absent:** Prefer `no_run` (still type-checked by `rustc`!) over `ignore` (completely unchecked, silently rots). If `ignore` is unavoidable, include a parenthetical reason: ```` ```ignore (requires CUDA device) ````.
- **Never put `#[test]` inside standard doctests (`clippy::test_attr_in_doctest`):** A normal doctest is wrapped in `fn main()`, so `#[test]` functions inside it are compiled as dead functions and **silently never executed** unless the fence specifies `test_harness`.

```rust
/// Captures the caller's source line using `#[track_caller]`.
///
/// # Examples
///
/// Uses `standalone_crate` so Edition 2024 doctest merging never shifts line numbers:
///
/// ```standalone_crate
/// # use doc_verify::caller_line;
/// let line = caller_line();
/// assert_eq!(line, 6);
/// ```
#[must_use]
#[track_caller]
pub fn caller_line() -> u32 {
    core::panic::Location::caller().line()
}
```

---

## 4. `#[cfg(doctest)]` Negative `compile_fail` Proofs & `README.md` Verification

`rustdoc` sets `#[cfg(doctest)]` exclusively when collecting doctests (`cargo test --doc`). Use a private `#[cfg(doctest)]` module to:
1. **Verify `README.md` code blocks** without duplicating `README.md` into your `lib.rs` HTML front page.
2. **Mechanically prove compile-time safety invariants** (lifetime bounds preventing use-after-free, typestate transitions forbidding unauthenticated calls, `!Send`/`!Sync` guards) without cluttering end-user HTML docs!

```rust
/// Typestate builder proving an unsealed command cannot be executed.
pub mod sealed_cmd {
    use core::marker::PhantomData;

    /// Marker state for an unvalidated draft command.
    pub struct Draft;
    /// Marker state for a validated, ready-to-run command.
    pub struct Validated;

    /// Command parameterized by its validation state `S`.
    pub struct Command<S> {
        payload: String,
        _state: PhantomData<S>,
    }

    impl Command<Draft> {
        /// Creates an unvalidated draft command.
        #[must_use]
        pub fn new(payload: impl Into<String>) -> Self {
            Self {
                payload: payload.into(),
                _state: PhantomData,
            }
        }

        /// Validates non-empty payload, transitioning [`Draft`] -> [`Validated`].
        ///
        /// # Errors
        ///
        /// Returns `Err("empty payload")` if the trimmed command is empty.
        pub fn validate(self) -> Result<Command<Validated>, &'static str> {
            if self.payload.trim().is_empty() {
                return Err("empty payload");
            }
            Ok(Command {
                payload: self.payload,
                _state: PhantomData,
            })
        }
    }

    impl Command<Validated> {
        /// Returns the validated command text for execution.
        #[must_use]
        pub fn as_str(&self) -> &str {
            &self.payload
        }
    }
}

#[cfg(doctest)]
mod invariant_doctests {
    /// Proves [`crate::sealed_cmd::Command<Draft>`] cannot call `as_str()` before `validate()`.
    ///
    /// ```compile_fail,E0599
    /// use doc_verify::sealed_cmd::Command;
    /// let draft = Command::new("DROP TABLE users");
    /// let _ = draft.as_str(); // MUST NOT COMPILE: `as_str` exists only on `Command<Validated>`
    /// ```
    pub struct DraftCommandCannotExecuteProof;
}
```

> **Pinning Error Codes in `compile_fail`:** Writing ```` ```compile_fail,E0599 ```` (or `E0597` for borrow-lifetime escapes, `E0277` for `!Send` proofs) ensures the snippet fails for the **exact intended type/borrow reason**, not because of a typo or missing import!
