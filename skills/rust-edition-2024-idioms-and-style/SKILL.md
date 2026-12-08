---
name: rust-edition-2024-idioms-and-style
description: >-
  Guides idiomatic Rust 2024 Edition programming, 2018/2021-to-2024 migration,
  the Rust 1.85-1.100.1 modern language/stdlib baseline, RFC 430 naming, and
  C++-to-Rust mental-model shifts: Edition 2024 if-let and tail-expression
  temporary drop scopes, default RPIT lifetime capture, match-ergonomics rules,
  explicit unsafe extern/attributes/unsafe_op_in_unsafe_fn/env::set_var,
  static_mut_refs elimination, stabilized ! never type, Allocator, let chains,
  if-let match guards, AsyncFn, #[expect], as_/to_/into_ cost contracts,
  style_edition = "2024", and destructive-move vs C++ T&& differences. Use when
  writing modern Rust 2024 code, migrating editions, naming APIs, or porting C++
  designs to Rust.
---

# Rust 2024 Edition Idioms, Style & `1.85–1.100.1` Modern Baseline

Modern Rust engineering baseline distilled from **The Rust Edition Guide (Rust 2024)**, **The Rust Style Guide (`src/doc/style-guide`)**, **`RELEASES.md` (`1.85.0`–`1.100.1`)**, **RFC 430 / Rust API Guidelines (`C-CASE`, `C-CONV`, `C-GETTER`)**, and **C++ → Rust Migration Principles**.

> **Scope Distinction:** Use **`rust-edition-2024-idioms-and-style`** for Edition 2024 semantics, 2021→2024 migration, `1.85–1.100.1` feature selection, naming/conversion conventions, `rustfmt`, and high-level C++→Rust paradigm shifts. Use **`rust-ownership-borrowing-lifetimes-and-pin`** for deep NLL/variance/`Pin` mechanics, **`rust-types-patterns-and-control-flow`** for ADTs and pattern-matching design, **`rust-traits-generics-and-coherence`** for trait/RPITIT bounds, and **`rust-documentation-rustdoc-and-explanation`** for `//!`/`///` contracts and doctests.

## Core Edition 2024 & Idiomatic Style Rules

### 1. Edition 2024 Drop-Scope, Capture & Pattern Semantics
- **Shortened temporary drop scopes:** In Edition 2024, `if let Pat = expr { .. } else { .. }` drops `expr` temporaries **before** entering `else` (fixing `RwLock::read` → `write` upgrade deadlocks), and block tail expressions drop temporaries **before** block local variables (`RefCell::new(..).borrow().len()` compiles cleanly, while `{ &String::from("x") }.len()` fails `E0716`—bind the inner value to a `let` local instead).
- **Audit `cargo fix --edition` rewrites manually:** `if_let_rescope` mechanically rewrites `if let` with custom-`Drop` scrutinees into `match` to preserve 2021 drop timing—revert back to `if let` whenever early lock/guard release before `else` was actually desired.
- **Unconditional RPIT capture & explicit match ergonomics:** Bare `-> impl Trait` in 2024 captures *all* in-scope type, const, and lifetime parameters by default (opt out explicitly with `+ use<T>`). Never mix match ergonomics with `mut`, `ref`, or `&` inside inner bindings (`let &[ref x, mut y] = slice;`, not `let [x, mut y] = slice;`).
- **2024 Prelude, `Box<[T]>` & `gen`:** `Future` and `IntoFuture` are in the 2024 prelude; `for x in boxed_slice` iterates **by value** (`IntoIterator for Box<[T]>`); `gen` is a reserved keyword (escape legacy identifiers as `r#gen`).

### 2. Edition 2024 Explicit `unsafe` & Global-State Discipline
- **Four mandatory 2024 `unsafe` boundaries:** (1) `unsafe_op_in_unsafe_fn` warns by default—wrap each internal unsafe op inside `unsafe fn` in its own minimal `unsafe { ... }` block with a `// SAFETY:` proof; (2) write `unsafe extern "C" { ... }` on FFI blocks; (3) wrap symbol attributes as `#[unsafe(no_mangle)]`, `#[unsafe(export_name = "...")]`, and `#[unsafe(link_section = "...")]`; (4) `std::env::set_var` and `remove_var` are `unsafe fn`s (pass env overrides per child `Command::env` instead of mutating process-wide env in multithreaded binaries).
- **Zero `&static mut` (`static_mut_refs` hard error):** Taking `&STATIC_MUT` or `&mut STATIC_MUT` is rejected in 2024. Replace mutable globals with `LazyLock<Mutex<T>>`, `OnceLock<T>`, atomics, or `&raw const` / `&raw mut` raw pointers when interfacing with single-threaded FFI/ISR memory.

### 3. Prefer Native Rust `1.85–1.100.1` Capabilities Over Legacy Workarounds
- Target modern compiler/stdlib primitives directly: `AsyncFn`/`AsyncFnMut` closures (`1.85`), `&dyn Sub` → `&dyn Super` trait upcasting (`1.86`), RPITIT `use<...>` (`1.87`), `if let ... && let ...` chains (`1.88`), inferred const generic `_` (`1.89`), `if let` match guards (`1.95`), `#[attr] mod foo;` (`1.99`), stabilized `!` never type (`Infallible = !`), `std::alloc::Allocator` (`Box::new_in`/`Vec::new_in`), `core::mem::DropGuard`, and `str`/`[T]`/`Path::trim_prefix` & `trim_suffix` (`1.100`).
- **Prefer `#[expect(lint, reason = "...")]` over `#[allow(...)]`:** `#[expect]` emits `unfulfilled_lint_expectations` as soon as the underlying warning disappears, preventing dead lint suppressions.

### 4. RFC 430 Naming, Cost-Signaling Prefixes & `style_edition = "2024"`
- **Casing & acronyms (`C-CASE`):** `UpperCamelCase` types/traits/enum variants treating acronyms as single words (`Uuid`, `HttpHeader`, `GrpcChannel`—never `UUID` or `HTTPHeader`); `snake_case` functions/methods/modules/features; `SCREAMING_SNAKE_CASE` `const`/`static`.
- **Conversion & getter contract (`C-CONV`, `C-GETTER`):** `as_*` (`&self -> &U`, O(1) borrow, zero alloc), `to_*` (`&self -> U`, allocating or representation-converting), `into_*` (`self -> U`, consumes owner). Omit `get_` on accessors (`fn port(&self)`, `fn port_mut(&mut self)`, not `get_port`); provide `iter` / `iter_mut` / `into_iter` consistently.
- **Pin `style_edition = "2024"` in `rustfmt.toml`:** Standalone `rustfmt` invocations by IDE plugins default to 2015 style unless `rustfmt.toml` pins `style_edition = "2024"` (matching `cargo fmt` version-sorted imports and 2024 formatting rules).

### 5. C++20/23 → Rust 2024 Mental-Model Guardrails
- **Destructive move (`memcpy`), never hollowed-out shells:** Moving a `T` statically invalidates the source binding (no `~T()` runs on the moved-from variable; no custom move constructors exist).
- **Slice/view signatures (`clippy::ptr_arg`):** Accept `&str` and `&[T]` (never `&String`, `&Vec<T>`, or `&Box<T>`). Remember `&T` proves **zero active mutable aliases** (unlike C++ `const T&`), and `&mut T` proves **exclusive access**.

## Edition & Style Verification Commands

```sh
# Preview & apply Edition 2024 migration lints on a 2021 workspace (then audit `if_let_rescope` & `unsafe` blocks!)
cargo clippy --fix --edition-idioms && cargo fix --edition

# Enforce Rustfmt Style Edition 2024 + modern idiom & expectation lints
cargo fmt --all -- --check
cargo clippy --all-targets --all-features -- -D warnings -W clippy::ptr_arg -W clippy::allow_attributes
```

## References
- [Edition 2024 Migration Matrix & Rust `1.85–1.100.1` Baseline](./references/edition-2024-migration-and-modern-1-100-baseline.md) — Temporary drop-scope changes, `unsafe` 2024 hygiene, `static mut` elimination, and compile-verified `1.85–1.100.1` idioms.
- [RFC 430 Naming, `C-CONV` Prefixes, `rustfmt` 2024 & C++ Mental-Model Deltas](./references/rfc430-naming-style-edition-and-cpp-mental-model.md) — Casing/conversion matrices, `#[expect]` governance, `rustfmt.toml`, and C++→Rust translation patterns.
