---
name: rust-macros-const-eval-and-metaprogramming
description: >-
  Guides Rust 2024 declarative macro_rules!, procedural macros (derive,
  attribute, function-like), and compile-time const fn / const { ... }
  programming: $crate and ::core:: macro hygiene, single-evaluation match
  binding, Edition 2024 :expr vs :expr_2021 fragment specifiers, #[doc(hidden)]
  __private helpers, proc_macro Span-preserving compile_error! diagnostics
  (1.88 Span locations, 1.99 #[attr] mod foo;), const vs static .rodata tables,
  1.93 const_item_interior_mutations, and const { assert! } monomorphization
  guards. Use when authoring macro_rules! or proc-macros, fixing macro hygiene,
  or shifting tables and validations to compile time.
---

# Rust Macros (`macro_rules!`, `proc_macro`), `const fn` & Metaprogramming

Hygienic macro design, span-accurate procedural code generation, and zero-runtime-cost `const` evaluation distilled from **The Rust Reference (`macros-by-example`, `procedural-macros`, `const_eval`)**, **Edition 2024 Macro Fragment Rules**, **`proc_macro`**, and **`RELEASES.md` (`1.88`–`1.100.1`)**.

> **Scope Distinction:** Use **`rust-macros-const-eval-and-metaprogramming`** for `macro_rules!`, `proc_macro` crates, `const fn` algorithms, and inline `const { ... }` blocks. Use **`rust-traits-generics-and-coherence`** for `const` generic type bounds, **`rust-cargo-workspaces-features-and-targets`** for `build.rs` codegen rules, and **`rust-documentation-rustdoc-and-explanation`** for macro doctests and `#[doc(hidden)]` facade hygiene.

## Core Macro & Compile-Time Programming Rules

### 1. Exhaust Generics, Traits & `const fn` Before Reaching for Macros
- Functions, traits, and `const fn` give callers type-checked signatures, fast incremental builds, and IDE completions. Reserve macros strictly for **variadic arity**, **token/AST transformation (`#[derive]`, attributes)**, or **compile-time literal/DSL validation**.

### 2. `macro_rules!` Hygiene, `$crate` Qualification & Edition 2024 `:expr`
- **Zero unhygienic path assumptions:** Always prefix crate items with `$crate::` and stdlib items with `::core::` (`::core::result::Result::Ok`, `::core::option::Option::Some`) so caller shadowing (`type Result = ();`) never breaks expansion. Quarantine runtime macro helpers inside `#[doc(hidden)] pub mod __private`.
- **Single evaluation & temporary lifetimes:** Never expand `$arg:expr` twice (`my_mac!(expensive_call())` would run twice!). Bind expression arguments once via `match $arg { val => ... }` (preserving temporary lifetime extension unlike `let val = $arg;`).
- **Edition 2024 `:expr` vs. `:expr_2021`:** Edition 2024 `:expr` matches `const { ... }` and `_` expressions (and `1.100` honors `:expr` grouping in `let`-`else`). After `cargo fix --edition`, revert mechanical `:expr_2021` rewrites back to `:expr` unless a sibling arm explicitly dispatches on `const $e:expr`. Accept optional trailing commas (`$(,)?`) in every list macro.

### 3. Procedural Macros: Span-Accurate `compile_error!` & `1.99` Outlined Modules
- **Emit `compile_error!`, never `panic!`:** Unwrapping or panicking inside a `proc_macro` dumps a raw compiler backtrace blaming the entire macro attribute. Emit `compile_error!("...")` anchored to the exact offending token `Span` (`quote_spanned!`, `1.88` `Span::{line, column, start, end, file, local_file}`).
- **Respect `1.99` outlined modules & clean dependencies:** Rust `1.99` stabilized `#[my_attr] mod sub;` (outlined module declarations inside attribute/derive macro bodies)—handle `ItemMod` with `content: None` gracefully instead of assuming inline `{ ... }` braces! Keep proc-macro dependency trees lean because they compile for the host before every downstream crate build.

### 4. `const fn`, `const { ... }` Blocks & `.rodata` Lookup Tables
- **`const` vs. `static` trap (`1.93` `const_item_interior_mutations`):** `const` items copy/inline at every use site (`const LOCK: AtomicBool` mutates a *fresh temporary* each time!). Place large precomputed LUTs (`static CRC32_LUT: [u32; 256] = build_crc32_lut();`) in `static` so the binary stores **one** `.rodata` instance with a stable address.
- **Monomorphization-time `const { ... }` & `const _:` (`1.94`):** Validate generic layout invariants inside `const { assert!(...); }` (zero runtime instructions). Write top-level assertions as `const _: () = assert!(...);` without `pub` (`1.94` warns `unused_visibilities` on `pub const _`).

### 5. Hygiene Torture Tests & Expansion Auditing
- Test every `#[macro_export]` macro from an external `tests/` crate or doctest that deliberately shadows `Result`, `Option`, `Ok`, `Err`, and `Vec`, and verify invalid macro inputs fail cleanly via `compile_fail` doctests.

## Macro & Const-Eval Verification Commands

```sh
# Enforce macro metavariable/semicolon hygiene, const interior-mutation checks, and doctest proofs
cargo clippy --all-targets --all-features -- \
  -D warnings -D semicolon_in_expressions_from_macros -D const_item_interior_mutations \
  -W edition_2024_expr_fragment_specifier -W clippy::macro_metavars_in_unsafe
cargo test --doc --all-features
```

## References
- [Declarative `macro_rules!` Hygiene, Edition 2024 `:expr` & `proc_macro` Spans](./references/declarative-macros-hygiene-and-proc-macro-spans.md) — `$crate`/`::core::` hygiene template, single-eval `match`, `:expr` vs. `:expr_2021`, `@` internal rules, and `Span`-preserving `proc_macro` error emission.
- [`const fn` Algorithms, Inline `const { ... }` Guards & `.rodata` Lookup Tables](./references/const-fn-inline-const-blocks-and-rodata-luts.md) — `const` vs. `static` `.rodata` table rules, `const fn` CRC-32 LUT generator, `1.88` `const Cell`, and generic `const { assert! }` invariants.
