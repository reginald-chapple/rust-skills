---
name: rust-documentation-rustdoc-and-explanation
description: >-
  Guides self-explaining Rust 2024 documentation, executable rustdoc tests,
  compiler-enforced doc lints, and zero-dread code explanations: top-down //!
  crate/module architecture narratives, RFC 1574 /// item contracts (# Errors,
  # Panics, # Safety, # Cancel Safety, # Examples), intra-doc links and
  namespace disambiguators, #[doc(inline/no_inline/hidden/alias/cfg)] facade
  hygiene, Edition 2024 merged doctests (? hidden scaffolding, compile_fail,
  standalone_crate, nested include_str! paths), // INVARIANT:, // WHY:, and
  // SAFETY: decision comments, rustdoc/Clippy lint gates, and structured
  ownership/invariant walkthroughs. Use when writing, documenting, refactoring,
  reviewing, or explaining Rust crates, APIs, unsafe/async boundaries, or
  doctests.
---

# Rust 2024 Documentation, `rustdoc`, Doctests & Code Explanation

Self-explaining Rust design and compiler-verified documentation rules distilled from **The Rustdoc Book (`src/doc/rustdoc`)**, **Rust 2024 Edition Guide (`rustdoc-doctests`, `rustdoc-nested-includes`)**, **Rust API Guidelines (RFC 1574 `C-DOCS`–`C-HIDDEN`)**, **`core`/`std` Inline Documentation**, and **Clippy `doc` Lints (`1.100.1`)**.

> **Scope Distinction:** Use **`rust-documentation-rustdoc-and-explanation`** for `//!`/`///` architecture & item contracts, intra-doc links, Edition 2024 doctests, `// WHY:`/`// INVARIANT:`/`// SAFETY:` decision comments, and explaining Rust changes to human reviewers. Use **`rust-cargo-workspaces-features-and-targets`** for Cargo manifests and target matrices, **`rust-unsafe-soundness-memory-and-ffi`** for Strict Provenance/Tree Borrows soundness rules, and **`rust-verification-clippy-miri-and-sanitizers`** / **`rust-code-review`** for full CI verification ladders and severity-tiered PR audits.

## Core Documentation & Explanation Rules

### 1. Top-Down Architecture Narratives (`//!` Crate & Module Prologs)
- **Every `lib.rs` and non-trivial module tells the story first:** Open with a 1-sentence role summary, then explain **what responsibility the module owns**, **how key types collaborate** (using `[`Type`]` intra-doc links), **module-wide invariants**, and a copy-pasteable `# Examples` snippet—so reviewers understand the design before reading implementation lines.
- **Control facade topology:** Re-export private-module types cleanly at the facade boundary; use `#[doc(inline)]` / `#[doc(no_inline)]` intentionally on `pub use`, hide macro helpers and internal traits with `#[doc(hidden)]`, and annotate FFI wrappers with `#[doc(alias = "c_symbol_name")]`.

### 2. Mandatory Item Contracts (`///` RFC 1574 + Async `# Cancel Safety`)
- **Single-sentence summary line (`clippy::too_long_first_doc_paragraph`):** Use third-person declarative verbs (*"Parses..."*, *"Returns..."*); leave a blank line before details, and never restate parameter/return types that `rustdoc` already hyperlinks in the signature.
- **Required hazard sections:**
  - **`# Errors`** (`clippy::missing_errors_doc`): exact conditions under which a `Result<T, E>` returns `Err`.
  - **`# Panics`** (`clippy::missing_panics_doc`): every reachable panic precondition (and non-panicking `try_*`/`checked_*` alternatives).
  - **`# Safety`** (`clippy::missing_safety_doc`): caller preconditions on `unsafe fn` / `unsafe trait` *only* (`clippy::unnecessary_safety_doc` bans `# Safety` on safe functions with internal `unsafe`).
  - **`# Cancel Safety`** (every public/non-trivial `async fn`): state explicitly whether dropping the future at `.await` inside `select!`/timeouts is **cancel-safe** or loses partially read/buffered state.

### 3. "Why, Not What" Decision Comments (`// INVARIANT:`, `// WHY:`, `// SAFETY:`)
- **Ban syntax paraphrasing:** Never comment *what* obvious Rust syntax does; document invisible constraints:
  - `// INVARIANT:` on private fields/structs stating representation guarantees upheld across mutations.
  - `// WHY:` on borrow-splitting structs, `'a` vs. `Cow`/`Arc` choices, `Drop` field declaration order (fields drop top-to-bottom!), lock acquisition ordering, or allocation/SIMD layout trade-offs.
  - `// SAFETY:` directly above each single-operation `unsafe { ... }` block (`clippy::undocumented_unsafe_blocks`, `clippy::multiple_unsafe_ops_per_block`), discharging each `# Safety` bullet of the callee 1-to-1.

### 4. Intra-Doc Links & Edition 2024 Merged Doctests
- **Compiler-checked links:** Wrap all code identifiers in backticks (`clippy::doc_markdown`) and link Rust symbols via `[`Item`]` or `[`Type::method`]` (disambiguate collisions with `[`struct@Foo`]`, `[`Foo()`]`, `[`foo!()`]`). Escape `\|` inside Markdown tables (`rustdoc::invalid_markdown_table`, stabilized in 1.100).
- **Executable doctests (`cargo test --doc`):** Prefer `?` with hidden `# ` setup (`# Ok::<(), MyError>(())` or hidden `fn main() -> Result<...>`) over `.unwrap()`. Use `compile_fail` (including `#[cfg(doctest)]` harnesses) to prove invalid states/lifetimes fail to compile, `no_run` for external I/O, and `standalone_crate` only when testing `Location::caller()` or `any::type_name` under Edition 2024 merged doctests. Remember Edition 2024 resolves nested `include_str!`/`include_bytes!` inside `#![doc = include_str!("../README.md")]` relative to `README.md`, not `src/lib.rs`.

### 5. Zero-Dread Agent Code Explanation Protocol
- When presenting generated/refactored Rust or explaining existing Rust code, eliminate reviewer reverse-engineering by summarizing four concrete views: **(1) Ownership & Borrow Topology** (owners vs. borrows, `'a`/`Cow`/`Arc`/channel rationale, hot-path allocations), **(2) Type-Enforced vs. Runtime Invariants** (unrepresentable states via enums/newtypes/typestate vs. `TryFrom` boundaries), **(3) Failure, Panic, `unsafe` & `.await` Cancel Surface**, and **(4) Compiler-Verified Doc Proof**.

## Documentation & Doctest Verification Gate

```sh
# 1. Verify zero broken intra-doc links, table/HTML/codeblock errors (public + private items)
RUSTDOCFLAGS="-D warnings" cargo doc --no-deps --document-private-items --all-features

# 2. Execute all Edition 2024 merged, standalone, should_panic, and compile_fail doctests
cargo test --doc --all-features

# 3. Enforce missing_docs, # Errors / # Panics / # Safety sections, and // SAFETY: proofs
cargo clippy --all-targets --all-features -- \
  -D missing_docs -D clippy::doc_markdown -D clippy::missing_errors_doc \
  -D clippy::missing_panics_doc -D clippy::missing_safety_doc \
  -D clippy::unnecessary_safety_doc -D clippy::undocumented_unsafe_blocks \
  -D clippy::multiple_unsafe_ops_per_block
```

## References
- [Rustdoc Architecture, Item Contracts, Intra-Doc Links & Lint Configuration](./references/rustdoc-contracts-links-and-attributes.md) — `//!` & `///` templates, `# Errors`/`# Panics`/`# Safety`/`# Cancel Safety`, intra-doc link disambiguators, re-export/`doc_cfg` attributes, and `[workspace.lints]` setup.
- [Edition 2024 Doctests, Hidden Scaffolding & `compile_fail` Invariant Proofs](./references/edition-2024-doctests-and-compile-fail-proofs.md) — Merged doctests vs. `standalone_crate`, nested `include_str!` paths, `?` hidden lines, macro/async doctests, `#[cfg(doctest)]` `README.md` checks, and negative compile-fail proofs.
- [Decision Comments (`INVARIANT`/`WHY`/`SAFETY`) & Zero-Dread Explanation Walkthroughs](./references/decision-comments-and-zero-dread-explanations.md) — Borrow-split, `Drop`-order, and `unsafe` proof comments, reviewer-dread anti-patterns, and a complete annotated Rust slice paired with its human review walkthrough.
