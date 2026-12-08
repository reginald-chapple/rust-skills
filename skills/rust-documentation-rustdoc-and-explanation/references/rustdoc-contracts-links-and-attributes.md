# Rustdoc Architecture, Item Contracts, Intra-Doc Links & Lint Configuration

Distilled from **The Rustdoc Book (`how-to-write-documentation`, `what-to-include`, `the-doc-attribute`, `re-exports`, `linking-to-items-by-name`, `lints`)**, **Rust API Guidelines (RFC 1574 `C-DOCS`–`C-HIDDEN`)**, **`RELEASES.md` (`1.93–1.100.1`)**, and **Clippy `doc` Lints**.

## 1. Crate & Module Front-Page Architecture (`//!`)

A human reviewer opening `src/lib.rs` or `src/engine/mod.rs` should understand the subsystem's boundaries, data ownership, and invariants before reading a single method body:

```rust
//! Bounded, zero-allocation frame leasing for deterministic packet pipelines.
//!
//! # Architecture & Ownership Flow
//!
//! - [`FramePool`] owns a fixed contiguous backing slab allocated once at startup.
//! - [`FrameLease`] borrows an exclusive slot (`&'pool mut [u8]`) from a [`FramePool`]
//!   and zeroes payload bytes automatically on [`Drop`] to prevent cross-tenant leakage.
//! - [`LeaseError`] reports capacity exhaustion or oversized frame requests without panicking.
//!
//! # Module Invariants
//!
//! 1. Total active [`FrameLease`] instances never exceed [`FramePool::capacity()`].
//! 2. Backing storage never reallocates after [`FramePool::with_slot_size()`] returns.
```

---

## 2. Canonical Item Contract Anatomy (`///`)

Keep the first paragraph to **one concise sentence** (`rustdoc` extracts everything before the first blank line for search results and module summary tables; `clippy::too_long_first_doc_paragraph` flags sprawling openings). Never list parameter/return types in prose—`rustdoc` already links every type in the signature.

| Section Header | When Mandatory | Lint / Reviewer Contract |
| :--- | :--- | :--- |
| *(1-line summary)* | **Every** `pub` item & non-obvious private helper | `missing_docs`, `clippy::empty_docs`, `clippy::too_long_first_doc_paragraph` |
| **`# Errors`** | Every `pub fn` returning `Result<T, E>` | `clippy::missing_errors_doc` — enumerate each failure condition and variant of `E` |
| **`# Panics`** | Any `pub fn` that can panic under valid types | `clippy::missing_panics_doc` — state exact precondition & link fallible `try_*` peer |
| **`# Safety`** | Every `pub unsafe fn` and `unsafe trait` **only** | `clippy::missing_safety_doc`; **never** put `# Safety` on a safe `fn` (`clippy::unnecessary_safety_doc`) |
| **`# Cancel Safety`** | Every `pub async fn` or `select!`-facing future | State whether dropping at `.await` is lossless (e.g., `peek`/stateless wait) or drops partial state |
| **`# Examples`** | Public types, traits, functions, and macros | Executed by `cargo test --doc`; demonstrates realistic usage with `?` rather than `.unwrap()` |

### Complete Fallible, Async & `unsafe` Contract Examples

```rust
use core::num::NonZeroUsize;

/// Errors returned when acquiring or slicing a pooled frame buffer.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FrameError {
    /// Requested `len` exceeded the fixed per-slot byte capacity.
    Oversized {
        /// Bytes requested by the caller.
        requested: usize,
        /// Maximum bytes supported per slot.
        max_slot_bytes: usize,
    },
    /// All slots in the pool are currently leased.
    Exhausted,
}

/// Validates and slices an initialized packet window of `len` bytes from `slot`.
///
/// Returns an immutable view over the prefix `[..len]` without copying.
///
/// # Errors
///
/// Returns [`FrameError::Oversized`] if `len.get() > slot.len()`.
///
/// # Panics
///
/// Panics if `slot` is empty (`slot.is_empty()`). Construct slots via
/// [`NonZeroUsize`] capacities to uphold non-empty backing storage.
///
/// # Examples
///
/// ```
/// use core::num::NonZeroUsize;
/// # use doc_verify::{FrameError, slice_frame};
///
/// let slot = [0xAA_u8, 0xBB, 0xCC, 0xDD];
/// let len = NonZeroUsize::new(2).ok_or(FrameError::Exhausted)?;
/// assert_eq!(slice_frame(&slot, len)?, &[0xAA, 0xBB]);
/// # Ok::<(), FrameError>(())
/// ```
pub fn slice_frame(slot: &[u8], len: NonZeroUsize) -> Result<&[u8], FrameError> {
    assert!(!slot.is_empty(), "frame slot backing slice must not be empty");
    let requested = len.get();
    if requested > slot.len() {
        return Err(FrameError::Oversized {
            requested,
            max_slot_bytes: slot.len(),
        });
    }
    Ok(&slot[..requested])
}

/// Reads a big-endian `u32` header directly from `ptr` without bounds checks.
///
/// # Safety
///
/// - `ptr` must be non-null and valid for reads of at least `4` initialized bytes.
/// - The 4-byte region `[ptr, ptr + 4)` must belong to a single allocated object and
///   must not be concurrently mutated for the duration of this call.
#[must_use]
pub unsafe fn read_be_u32_unchecked(ptr: *const u8) -> u32 {
    let mut raw = [0_u8; 4];
    // SAFETY: Caller guarantees `ptr` is valid for 4 initialized, non-mutated bytes,
    // `raw.as_mut_ptr()` is stack-owned and disjoint from `ptr`, and `u8` has alignment 1.
    unsafe {
        core::ptr::copy_nonoverlapping(ptr, raw.as_mut_ptr(), 4);
    }
    u32::from_be_bytes(raw)
}

/// Waits for the next complete frame from `source` and copies it into `out`.
///
/// # Cancel Safety
///
/// This method is **cancel-safe** only if `source` buffers unread bytes internally
/// across `.await` points. If `source` performs multi-step reads into local stack
/// state, cancelling inside `tokio::select!` discards partially read header bytes;
/// prefer driving a stateful stream struct outside the `select!` branch instead.
///
/// # Errors
///
/// Returns [`FrameError::Oversized`] if the incoming frame exceeds `out.len()`.
pub async fn recv_next_frame<F>(source: F, out: &mut [u8]) -> Result<usize, FrameError>
where
    F: core::future::Future<Output = Vec<u8>>,
{
    let payload = source.await;
    if payload.len() > out.len() {
        return Err(FrameError::Oversized {
            requested: payload.len(),
            max_slot_bytes: out.len(),
        });
    }
    out[..payload.len()].copy_from_slice(&payload);
    Ok(payload.len())
}
```

---

## 3. Intra-Doc Links, Namespace Disambiguators & `#[doc(...)]` Attributes

Rust has three item namespaces (**type**, **value**, **macro**). Always link by Rust path rather than hardcoded `.html` URLs so `rustdoc::broken_intra_doc_links` catches renames immediately:

| Link Target | Idiomatic Syntax | Notes & Traps |
| :--- | :--- | :--- |
| Type / Trait / Module in scope | `` [`FrameError`] ``, `` [`Vec<T>`] `` | `rustdoc` strips generic parameters when resolving `` [`Vec<T>`] `` |
| Associated item / method | `` [`FrameError::Oversized`] ``, `` [`Self::parse()`] `` | Fully-qualified `<T as Trait>::item` is **not** supported in intra-doc links |
| Function vs. Struct collision | `` [`Foo()`] `` or `` [`fn@Foo`] `` vs. `` [`struct@Foo`] `` | Prefixes (`struct@`, `enum@`, `trait@`, `mod@`, `const@`, `fn@`, `macro@`, `prim@`) strip on render |
| Function vs. Macro collision | `` [`log()`] `` vs. `` [`log!()`] `` (or `` [`macro@log`] ``) | Note: intra-doc links on `macro_rules!` resolve relative to the **crate root** |
| Inner `//!` vs. outer `///` on `mod` | `pub mod m { //! [`Item`] }` vs. `/// [`m::Item`] pub mod m` | Outer `///` on `pub mod m` resolves in the **parent** scope; inner `//!` resolves inside `m` |
| Markdown tables with `\|` | `\| \`x \\\| y\` \|` | Escape inner pipes as `\|` inside table cells (`rustdoc::invalid_markdown_table`, Rust 1.100) |
| List continuations & `>=` | Indent multiline list items; write `\>= 1` at col 0 | Prevents CommonMark block-quote/lazy-continuation corruption (`clippy::doc_lazy_continuation`) |

### Facade Re-Exports, Search Aliases, `include_str!` & `docs.rs` Feature Badges

- **Private-module facade (`pub use inner::Widget;`):** Automatically inlined at the re-export site. When re-exporting from a *public* submodule (`pub mod inner`), add `#[doc(inline)]` to show it as a first-class root type or leave default `Re-exports` listing; use `#[doc(no_inline)]` on external dependency re-exports so you don't duplicate foreign docs.
- **Macro plumbing (`#[doc(hidden)]`):** Hide `__internal_*` items referenced by `$crate::...` in `#[macro_export]` macros (`C-HIDDEN`).
- **FFI & Domain Search (`#[doc(alias = "...")]`):** Tag safe wrappers with underlying C/spec names (e.g., `#[doc(alias = "EVP_DigestVerify")]`, `#[doc(alias = "RFC9110")]`).
- **Conditional `include_str!` (`clippy::doc_include_without_cfg`):** Gate external Markdown includes behind `cfg(doc)` (or `cfg(doctest)`) so editing prose does not invalidate non-doc `cargo build` caches: `#![cfg_attr(doc, doc = include_str!("../README.md"))]`.
- **`docs.rs` Feature Badges without Breaking Stable `--check-cfg`:** `doc_cfg` remains nightly-only in Rust 1.100. Gate `#![cfg_attr(docsrs, feature(doc_cfg))]` (which enables `#![doc(auto_cfg)]` and `#[doc(cfg(...))]`) **and** register `cfg(docsrs)` in `Cargo.toml` so stable `rustc`'s `unexpected_cfgs` check stays clean.

---

## 4. Production `[workspace.lints]` Documentation Gate (`Cargo.toml`, Rust 1.100+)

```toml
[workspace.lints.rust]
missing_docs = "warn" # promote to "deny" in CI or via Cargo 1.97 `build.warnings = "deny"`
unexpected_cfgs = { level = "warn", check-cfg = ['cfg(docsrs)'] }

[workspace.lints.rustdoc]
broken_intra_doc_links = "deny"
private_intra_doc_links = "deny"
missing_crate_level_docs = "warn"
invalid_codeblock_attributes = "deny"
invalid_html_tags = "deny"
invalid_rust_codeblocks = "deny"
invalid_markdown_table = "deny"        # Stabilized in Rust 1.100
unused_footnote_definition = "warn"    # Stabilized in Rust 1.99
bare_urls = "warn"
unescaped_backticks = "warn"
redundant_explicit_links = "warn"

[workspace.lints.clippy]
doc_markdown = "warn"
doc_lazy_continuation = "warn"
doc_broken_link = "warn"
doc_link_with_quotes = "warn"
doc_comment_double_space_linebreaks = "warn"
empty_docs = "deny"
suspicious_doc_comments = "deny"       # Catches `///!` or `/**!` outer/inner typos
too_long_first_doc_paragraph = "warn"
needless_doctest_main = "warn"
test_attr_in_doctest = "deny"
missing_errors_doc = "warn"
missing_panics_doc = "warn"
missing_safety_doc = "deny"
unnecessary_safety_doc = "warn"
undocumented_unsafe_blocks = "deny"
multiple_unsafe_ops_per_block = "deny"
```
