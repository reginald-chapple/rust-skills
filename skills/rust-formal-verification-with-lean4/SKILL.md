---
name: rust-formal-verification-with-lean4
description: Guides formal verification and bidirectional integration between Rust 2024 and Lean 4: choosing among Charon + Aeneas (MIR -> LLBC -> pure Lean `Result α`) / Hax (`THIR` -> `RustM`) extraction, `leanfran` (`Lean.IR` -> dependency-free Rust codegen), and `@[export]` + `lean-sys` C FFI static linking; structuring pure monomorphic Rust domain/crypto kernels (`h5i` / Hexagonal DDD / Plonky3 `ArkLib` & `CompPoly` model extraction) so Aeneas/Hax translate cleanly; preventing Lean 4 C-FFI refcount leaks (`@&` borrowed vs. owned `lean_inc`/`lean_dec`) and multithreaded races (`lean_mark_mt` + `lean_initialize_thread`); and combining `proptest`, AI provers (`Aleph`, `Aristotle`), and Lean kernel `#print axioms` gates. Use when proving Rust correctness in Lean 4, calling Lean 4 from Rust, or designing Aeneas/Hax-verifiable Rust crates.
---

# Rust Formal Verification & Bidirectional Integration with Lean 4

Distilled from **Klaus, Conejero & Tolmach *A Rust-to-Lean Verification Pipeline with AI Provers* (`arXiv:2605.30106v2`, Runtime Verification / Verified zkEVM 2026)**, **Conao3 *Three Ways to Combine Lean 4 and Rust* (`leanfran`, Dec 2026)**, **`circuit-lean-rust-ffi` (`@[export]` + `lean-sys` Edition 2024)**, and **Takahashi *Proving Rust Web Application Correctness with Lean 4* (`h5i-app`, Oct 2026)**.

> **Scope Distinction:** For compiler lints, Miri Stacked/Tree Borrows, ASan/TSan, and `loom` schedule testing, use `rust-verification-clippy-miri-and-sanitizers`. For general C ABI firewalls, use `rust-unsafe-soundness-memory-and-ffi`.

## Core Engineering Rules

1. **Select the Right Rust ↔ Lean 4 Integration Path Upfront:**
   - **Path 1 — Verify Existing Safe Rust (`Charon + Aeneas` or `Hax` or `#[leanfran::model]`):** Keep production code in Rust; translate MIR/THIR to pure functional Lean 4 (`Result α` / `RustM`) and prove equivalence against `Mathlib4` / `ArkLib` / `CompPoly` or domain invariants. Zero Lean runtime shipped!
   - **Path 2 — Author & Prove in Lean 4, Emit Pure Rust (`leanfran` `lean!` / `leanfran generate`):** Compile `Lean.IR` into committed `.rs` source files—downstream `cargo build`/`test` and `wasm32-unknown-unknown` require neither `elan` nor `libleanshared`.
   - **Path 3 — Link Lean 4 Static Library via C FFI (`@[export]` + `lean-sys` + `lake build :static`):** Call full Lean 4 + `Mathlib4` directly over C ABI when IR codegen subsets are too narrow and shipping the Lean C runtime is acceptable.
2. **Isolate Pure, Monomorphic Verification Kernels ("Extract a Model"):**
   - `Charon + Aeneas` and `Hax` cannot extract `axum`/`sqlx` I/O crates, `unsafe` blocks, interior mutability, floating-point ops, or deep trait-generic signatures (`F: Field + TwoAdicField`).
   - Isolate security- and math-critical logic (`transition(actor, snapshot, cmd)`, field/FRI arithmetic, token/policy rules) into a **zero-I/O, `#![forbid(unsafe_code)]`, monomorphic kernel crate** with explicit checked/bounded integer preconditions and bounded loops. Pair `cargo-anneal` + Miri for any separate `unsafe` crate.
3. **Validate Specifications with `proptest` & Mutation Testing *Before* Proving:**
   - The Lean 4 kernel guarantees your proof matches your Lean specification—**not** that your specification matches reality! Run `proptest` (200+ boundary/random cases) and specification mutation checks (`leanassay`) first, and audit finished theorems with **`#print axioms <thm>`** (rejecting `sorryAx` or unsound custom axioms in CI).
4. **Use AI Provers (`Aleph`, `Aristotle`) on Structural/Monadic Subgoals, Human Design on Specs & Invariants:**
   - Delegate monad-bind inversion (`RustM_bind_eq_ok`, Aeneas `progress` / `scalar_tac`), `if`/`match` case-splits, and linear/polynomial arithmetic (`omega`, `nlinarith`, `bv_decide`) to AI provers, while proof engineers design specifications, loop invariants, and `Mathlib4` algebraic bridges (`ring`), pinning one shared **`lean-toolchain`** across all Lake packages!
5. **Enforce Lean 4 C-FFI `@&` Refcount & Multithreading Laws (`lean-sys`):**
   - In Lean `@[export]`, bare `(x : Expr)` is **owned** (consumes 1 RC; Rust must `lean_inc` before passing if retaining `self`), whereas **`(x : @& Expr)` is borrowed** (consumes 0 RC; calling `lean_inc` in Rust leaks memory!).
   - Never `unsafe impl Send/Sync` on `*mut lean_object` unless **`lean_mark_mt(ptr)`** switches its refcount to atomic mode *and* every worker thread calls **`lean_initialize_thread()`**!

## Verification Commands

```sh
# 1. Charon + Aeneas extraction & Lake kernel proof verification:
charon cargo --preset=aeneas && aeneas -backend lean target.llbc -dest proofs/generated
cd proofs && lake build && cd ..
# 2. Enforce non-stale proofs in Cargo CI (when using `leanfran`):
LEANFRAN_REQUIRE=proved cargo test --workspace
```

## Reference Guides

- **[Rust-to-Lean Extraction (`Charon + Aeneas`, `Hax`, `h5i`), Monomorphic Kernels & AI Provers](./references/charon-aeneas-hax-kernels-and-ai-provers.md)** — 4-stage extraction/proof pipeline, Aeneas `Result α` (`ok`/`fail`/`div`) vs. Hax `RustM`, extraction-gap workarounds, Plonky3 + `h5i` pure Rust verification kernels, and Lean 4 theorem patterns.
- **[`leanfran` IR Codegen & Sound Lean 4 ↔ Rust C FFI (`@[export]`, `lean-sys`, `@&` & `lean_mark_mt`)](./references/leanfran-codegen-and-lean4-c-ffi-safety.md)** — Decision matrix across all 3 integration paths, `leanfran` `lean!`/`#[leanfran::model]` workflow, and memory/thread-safe `lean-sys` `build.rs` + RAII handle fixing common refcount & `!Send` bugs.
