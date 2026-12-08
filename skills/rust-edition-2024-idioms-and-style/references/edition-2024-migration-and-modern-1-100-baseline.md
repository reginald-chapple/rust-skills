# Edition 2024 Migration Matrix & Rust `1.85–1.100.1` Baseline

Distilled from **The Rust Edition Guide (`src/doc/edition-guide/src/rust-2024`)** and **`RELEASES.md` (`1.85.0`–`1.100.1`)**.

## 1. Edition 2021 → Edition 2024 Behavioral Delta Matrix

| Edition 2024 Change | Rust 2021 Behavior | Rust 2024 Behavior & Required Action |
| :--- | :--- | :--- |
| **`if let` scrutinee temporaries** | Held across **both** `then` and `else` blocks (`RwLock::read` in scrutinee deadlocked `write` in `else`) | Dropped **before** entering `else`. Audit `cargo fix --edition` (`if_let_rescope`): revert mechanical `match` rewrites when early lock drop is desired |
| **Tail-expression temporaries** | Dropped **after** local variables in block (`RefCell::new(x).borrow().len()` failed `E0597`) | Dropped **before** block locals (fixes `RefCell` tail borrows; `{ &String::from("a") }.len()` now fails `E0716`—hoist to a `let` binding) |
| **RPIT lifetime capture** | Bare `fn f(&self) -> impl Trait` omitted elided lifetime unless mentioned in bounds | Captures **all** in-scope type, const, and lifetime parameters by default; use `+ use<T>` to exclude lifetimes (`impl_trait_overcaptures`) |
| **Match ergonomics** | Allowed mixing implicit ref mode with `mut`, `ref`, or `&` (`let [x, mut y] = &arr;`) | Rejected (`rust_2024_incompatible_pat`); write fully explicit prefixes (`let &[ref x, mut y] = &arr;`) |
| **`unsafe_op_in_unsafe_fn`** | Allowed by default (`unsafe fn` body acted as one giant `unsafe` block) | **Warns by default**; wrap each internal unsafe operation in a minimal `unsafe { ... }` block with its own `// SAFETY:` proof |
| **`extern` & linker attributes** | `extern "C" {}` and `#[no_mangle]` / `#[export_name]` were safe syntax | Must write `unsafe extern "C" {}` and `#[unsafe(no_mangle)]` / `#[unsafe(export_name = "...")]` / `#[unsafe(link_section = "...")]` |
| **`static mut` references** | Warned on `&STATIC_MUT` / `&mut STATIC_MUT` | **Hard error (`static_mut_refs`)**; replace with `LazyLock<Mutex<T>>`, `OnceLock<T>`, atomics, or `&raw const` / `&raw mut` |
| **`std::env::{set_var, remove_var}`** | Safe functions (unsound against concurrent `getenv` on POSIX) | **`unsafe fn`**; pass environment variables per child `Command::env` or mutate only before spawning threads |
| **Never type `!` fallback** | Unconstrained `!`-diverging inference fell back to `()` | Falls back to **`!`** (and Rust `1.100` stabilized `!` everywhere, making `core::convert::Infallible` a type alias for `!`) |
| **Prelude & `Box<[T]>`** | `Future`/`IntoFuture` not in prelude; `for x in boxed_slice` borrowed `&T` via `Deref` | `Future` & `IntoFuture` in prelude; `Box<[T]>` implements by-value `IntoIterator` (`Item = T`) |

---

## 2. Edition 2024 Drop-Scope & `unsafe` Hygiene Patterns

```rust
//! Edition 2024 temporary-scope, `#[expect]`, and explicit-`unsafe` idioms.

use std::sync::{LazyLock, RwLock};

/// Thread-safe global configuration replacing legacy `static mut`.
static ACTIVE_REGION: LazyLock<RwLock<Option<String>>> = LazyLock::new(|| RwLock::new(None));

/// Reads the active region or initializes a fallback without deadlocking.
///
/// # Panics
///
/// Panics if the internal region `RwLock` was poisoned by a panic while holding a write lock.
///
/// # Examples
///
/// ```
/// # use tier1_e2024::ensure_active_region;
/// assert_eq!(ensure_active_region("us-west-2"), "us-west-2");
/// ```
#[must_use]
pub fn ensure_active_region(fallback: &str) -> String {
    // WHY: In Edition 2024, the temporary `RwLockReadGuard` from `ACTIVE_REGION.read()`
    // drops BEFORE entering `else`, so acquiring `.write()` in `else` cannot self-deadlock.
    if let Some(existing) = ACTIVE_REGION.read().expect("region lock poisoned").as_deref() {
        existing.to_owned()
    } else {
        let mut guard = ACTIVE_REGION.write().expect("region lock poisoned");
        guard.get_or_insert_with(|| fallback.to_owned()).clone()
    }
}

/// Copies `len` bytes from `src` into `dst` with explicit inner `unsafe` scoping.
///
/// # Safety
///
/// - `src` must be valid for reads of `len` initialized bytes.
/// - `dst` must be valid for writes of `len` bytes and must not overlap `src`.
pub unsafe fn copy_disjoint_bytes(src: *const u8, dst: *mut u8, len: usize) {
    if len == 0 {
        return;
    }
    // WHY: Edition 2024 warns on `unsafe_op_in_unsafe_fn`; keep signature checks safe
    // and isolate the single unsafe intrinsic with a local `// SAFETY:` proof.
    // SAFETY: Caller guarantees `src` and `dst` are valid, non-overlapping regions of `len` bytes.
    unsafe {
        core::ptr::copy_nonoverlapping(src, dst, len);
    }
}
```

---

## 3. Rust `1.85–1.100.1` Modern Feature Ledger (Stop Writing Pre-2024 Boilerplate)

| Version | Stabilized Capability | Replaces Legacy Workaround |
| :---: | :--- | :--- |
| **`1.85`** | Edition 2024 + `AsyncFn` / `AsyncFnMut` / `AsyncFnOnce` (`async \|\| { .. }`) | `F: Fn(&'a T) -> Fut, Fut: Future` borrow-lifetime dead-ends (async closures can borrow from their own captures!) |
| **`1.86`** | Trait-object supertrait upcasting (`&dyn Sub` → `&dyn Super`, `Arc<dyn Sub>` → `Arc<dyn Super>`) & safe `#[target_feature]` | Manual `fn as_any(&self) -> &dyn Any` / `AsSuper` boilerplate traits |
| **`1.87`** | Precise capturing `use<...>` in trait RPITITs | `Captures<'a>` dummy helper traits and over-constraining `+ 'a` outlives hacks |
| **`1.88`** | `let` chains (`if let Some(a) = x && a.is_valid() && let Ok(b) = parse(a)`) & `[T]::as_chunks` | Deeply nested `if let` pyramids and manual `chunks_exact` remainder math |
| **`1.89`** | Explicitly inferred const generic arguments (`foo::<_>()`, `[0_u8; _]`) & `mismatched_lifetime_syntaxes` lint | Hardcoding redundant array lengths or intermediate helper functions |
| **`1.91`** | Source-order pattern binding lowering & primary-binding drop order | Surprising reverse/mixed drop order in complex destructuring `let`/`match` arms |
| **`1.95`** | `if let` guards on `match` arms (`Pattern if let Some(v) = check(&x) => ...`) | Duplicating fallible lookup logic across multiple `match` arms |
| **`1.97`** | Cargo `build.warnings = "deny"` config | Fragile `RUSTFLAGS="-D warnings"` overrides that broke third-party build caches |
| **`1.99`** | Outlined modules inside proc-macro bodies (`#[my_attr] mod sub;`) & C-variadic definitions | Inline-only module restrictions inside attribute macros |
| **`1.100`** | Never type `!` (`Infallible = !`), `std::alloc::Allocator` (`Box::new_in`, `Vec::new_in`), `core::mem::DropGuard`, `str`/`[T]`/`Path::trim_prefix` & `trim_suffix`, `[lints.cargo]` (`unused_dependencies`) | Nightly `allocator_api` gates, custom `enum Void {}`, third-party `scopeguard` for simple cleanup, and `strip_prefix(...).unwrap_or(s)` verbosity |

### Idiomatic `1.88`–`1.100` Example (`let` Chains, `trim_prefix`, `if let` Match Guards & `!`)

```rust
use core::convert::Infallible;

/// Extracts a numeric bearer key id from `"Bearer kid=<u32>"` headers.
///
/// Demonstrates Rust 1.88 `let` chains, Rust 1.95 `if let` match guards, and
/// Rust 1.100 `str::trim_prefix` + `!` (`Infallible`) equivalence.
///
/// # Examples
///
/// ```
/// # use tier1_e2024::{extract_bearer_kid, infallible_default};
/// assert_eq!(extract_bearer_kid(Some("Bearer kid=42")), Some(42));
/// assert_eq!(extract_bearer_kid(Some("Bearer kid=0")), None);
/// assert_eq!(infallible_default(Ok(7)), 7);
/// ```
#[must_use]
pub fn extract_bearer_kid(header: Option<&str>) -> Option<u32> {
    if let Some(raw) = header
        && let rest = raw.trim_prefix("Bearer ").trim()
        && let Some(id_str) = rest.strip_prefix("kid=")
    {
        match id_str {
            s if let Ok(id) = s.parse::<u32>() => (id > 0).then_some(id),
            _ => None,
        }
    } else {
        None
    }
}

/// Unwraps an infallible result cleanly using Rust 1.100's `!` never type (`Infallible = !`).
#[must_use]
pub fn infallible_default(res: Result<u32, Infallible>) -> u32 {
    match res {
        Ok(val) => val,
    }
}
```
