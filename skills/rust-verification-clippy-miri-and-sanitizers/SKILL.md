---
name: rust-verification-clippy-miri-and-sanitizers
description: >-
  Verifies whether Rust 2024 code is written soundly using a 6-layer mechanical
  verification ladder distilled from rustc, rustdoc, Clippy, Miri, LLVM
  sanitizers, and coverage tools: style_edition 2024 fmt + additive feature-matrix
  checks + Cargo 1.97 CARGO_BUILD_WARNINGS=deny + 1.100 unused_dependencies,
  tiered Clippy + clippy.toml + #[expect] governance, RUSTDOCFLAGS="-D warnings"
  rustdoc + Edition 2024 merged and compile_fail doctests, debug/release +
  round-trip oracle tests, Miri (Stacked/Tree Borrows, strict provenance,
  symbolic alignment, many-seeds, s390x endianness), ASan/TSan for FFI, and
  -C instrument-coverage. Use whenever asked to verify, prove correctness,
  lint, static-analyze, or validate Rust crates, unsafe code, or workspaces.
---

# Rust 2024 Multi-Layer Code Verification: Clippy, Miri & Sanitizers

Compiler- and interpreter-grade verification ladder distilled from **`rustc` & `rustdoc` Lints (`1.100.1`)**, **Clippy (`752` lint modules)**, **Miri (`Stacked` & `Tree Borrows`, Strict Provenance)**, **LLVM Sanitizers**, and **`-C instrument-coverage`**.

> **Scope Distinction:** Use **`rust-verification-clippy-miri-and-sanitizers`** to mechanically *prove* Rust code compiles cleanly, upholds documented contracts, and exhibits zero UB, leaks, or data races. Pair with **`rust-code-review`** for human PR diff checklists, **`rust-secure-coding-supply-chain-and-hardening`** for `cargo-deny`/`cargo-vet`/fuzzing/binary mitigations, and **`rust-formal-verification-with-lean4`** for mathematical theorem proving via Aeneas/Hax.

## The 6-Layer Rust Verification Ladder

Never declare Rust code "verified" from a single `cargo check`. Execute all applicable layers in order:

1. **Layer 1 — Formatting, Feature-Matrix & Cargo `1.97`/`1.100` Manifest Gate**
   - Verify `cargo fmt --all -- --check` (`style_edition = "2024"`).
   - Gate warnings via **`CARGO_BUILD_WARNINGS=deny`** (`1.97`—**never** hardcode `#![deny(warnings)]` in crate source, which breaks downstream SemVer builds on new compiler warnings!) across `--no-default-features`, default features, and `--all-targets --all-features`, enforcing `[workspace.lints.cargo] unused_dependencies = "warn"` (`1.100`) and `--check-cfg`.

2. **Layer 2 — Strict `rustc` + Tiered Clippy (`clippy.toml`) & `#[expect]` Governance**
   - Enforce `unsafe_op_in_unsafe_fn`, `mismatched_lifetime_syntaxes`, `let_underscore_drop`, and Clippy safety/correctness gates (`undocumented_unsafe_blocks`, `multiple_unsafe_ops_per_block`, `await_holding_lock`, `cast_possible_truncation`, `cast_sign_loss`, `unwrap_used`, `expect_used`), setting `allow-unwrap-in-tests = true` and `allow-expect-in-tests = true` in `clippy.toml`.
   - Deny `clippy::allow_attributes` so every suppression uses **`#[expect(lint, reason = "...")]`**.

3. **Layer 3 — Compiler-Checked Documentation & Negative `compile_fail` Proofs**
   - Run `RUSTDOCFLAGS="-D warnings" cargo doc --workspace --no-deps --document-private-items --all-features` (`broken_intra_doc_links`, `1.100` `invalid_markdown_table`).
   - Run `cargo test --workspace --doc --all-features`, including `#[cfg(doctest)]` **`compile_fail,E0xxx`** tests proving illegal states, lifetimes, or `!Send` types are rejected at compile time!

4. **Layer 4 — Debug + `--release` Overflow Parity & Round-Trip Oracle Tests**
   - Run `cargo test --workspace --all-targets --all-features` **and** `cargo test --workspace --release` (catches debug-only assertion assumptions and arithmetic wrap differences) alongside round-trip property/oracle checks.

5. **Layer 5 — Miri UB, Strict Provenance, Tree Borrows & Endianness Oracles**
   - Run every crate containing `unsafe`, raw pointers, `Pin`, custom `Allocator`s, or atomics under **`cargo +nightly miri test`** with:
     - `MIRIFLAGS="-Zmiri-strict-provenance -Zmiri-symbolic-alignment-check"` (default Stacked Borrows + leak check)
     - `MIRIFLAGS="-Zmiri-tree-borrows -Zmiri-tree-borrows-implicit-writes -Zmiri-many-seeds=0..16"` (Tree Borrows + randomized thread/weak-memory interleavings)
     - `--target s390x-unknown-linux-gnu` for endian-sensitive wire parsers (and `loom` for exhaustive atomic interleavings). *Never cache Miri `target/` directories in CI jobs with secrets!*

6. **Layer 6 — Native FFI Sanitizers (`ASan` / `TSan`) & LLVM Source Coverage**
   - Miri cannot execute external C/C++ FFI—run FFI test suites under `-Zsanitizer=address` and `-Zsanitizer=thread`, and audit branch coverage with `-C instrument-coverage` + `llvm-cov`.

## Automated Multi-Layer Runner

```sh
# Execute Layers 1–4 (+ optional `--miri` Layer 5 when nightly miri is installed) on any workspace:
./skills/rust-verification-clippy-miri-and-sanitizers/scripts/verify_rust.sh --manifest-path Cargo.toml
./skills/rust-verification-clippy-miri-and-sanitizers/scripts/verify_rust.sh --miri --manifest-path Cargo.toml
```

## References
- [Compiler Lints, `clippy.toml` Policy, `#[expect]` & Negative `compile_fail` Proofs](./references/compiler-clippy-toml-and-negative-doctest-gates.md) — Production `[workspace.lints]` + `clippy.toml`, why `CARGO_BUILD_WARNINGS=deny` replaces `#![deny(warnings)]`, and `compile_fail,E0xxx` + `const` UB oracles.
- [Miri (Stacked & Tree Borrows), FFI Sanitizers, `loom` & `-C instrument-coverage`](./references/miri-tree-borrows-sanitizers-loom-and-coverage.md) — Miri `MIRIFLAGS` matrix, big-endian cross-interpretation, ASan/TSan FFI invocations, `loom` concurrency harnesses, and `llvm-cov` coverage commands.
