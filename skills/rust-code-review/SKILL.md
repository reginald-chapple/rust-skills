---
name: rust-code-review
description: >-
  Guides systematic, severity-tiered code review and pre-merge auditing of Rust
  2024 source files, PR diffs, Cargo.toml manifests, build.rs scripts, and
  uncompilable snippets: read-only untrusted build.rs/.cargo/config triage,
  unsafe/FFI soundness and Send/Sync bounds, unwrap/slicing/OOM panic DoS,
  lossy as casts and release integer wrap, sync locks across .await and select!
  cancellation data loss, TOCTOU/SQLi/TLS/secret-logging hazards, zero-dread
  documentation (# Errors/# Safety/# Cancel Safety and // WHY: rationale), and
  Cargo Resolver v3/feature hygiene. Use when reviewing Rust pull requests,
  auditing crates, or gating merges.
---

# Rust 2024 Code Review & Pre-Merge Audit Workflow

Severity-tiered Rust PR and diff audit workflow synthesized from **The Rustonomicon**, **Rust API Guidelines**, **Awesome Rust Security Guide (`AUD-1`–`AUD-10`, `LIM-1`–`LIM-4`, `CON-1`–`CON-7`)**, **Clippy**, and **Zero-Dread Documentation Standards**.

> **Scope Distinction:** Use **`rust-code-review`** to audit pull requests, `Cargo.toml` diffs, and uncompilable code snippets with a prioritized checklist. Pair with **`rust-verification-clippy-miri-and-sanitizers`** (`scripts/verify_rust.sh`) for automated Clippy/doctest/Miri execution, **`rust-documentation-rustdoc-and-explanation`** for deep `rustdoc` authoring, and **`rust-secure-coding-supply-chain-and-hardening`** for supply-chain, TLS, and binary hardening configuration.

## Review Procedure

1. **Step 0 — Pre-Execution Sandbox Check (`AUD-9`/`AUD-10`) & Mechanical Gate**
   - **Untrusted checkouts first:** Before running *any* `cargo` command or opening `rust-analyzer`, inspect `.cargo/config*`, `rust-toolchain*`, `build.rs`, and `proc-macro` crates with read-only tools—they execute arbitrary code during `cargo check`!
   - **Trusted compilable workspaces:** Run `./skills/rust-verification-clippy-miri-and-sanitizers/scripts/verify_rust.sh --manifest-path Cargo.toml` (add `--miri` whenever `unsafe`, raw pointers, `Pin`, or atomics appear).
   - **Uncompilable diffs / snippets:** Execute the **[Line-by-Line `unsafe`, Ownership & `.await` Cancel Trace](./references/unsafe-and-async-audit-trace.md)** and emit the **Handle / Pointer / Future → Invariant Owner → Invalidation / `.await` Point** table.

2. **Pass 1 — `Blocker` / `High` (UB, Panic DoS, Async Deadlock/Cancel Loss & Security)**
   - **`unsafe` & FFI soundness:** Missing/vague `// SAFETY:` proofs or multi-op `unsafe` blocks; unconstrained `unsafe impl Send/Sync` (`AUD-1`); `Vec::set_len` over uninitialized capacity (`AUD-2`); `&T`/`&mut T` over packed/unaligned/MMIO/aliased places instead of `&raw`; missing `catch_unwind` or Rust `enum` params on `extern "C"`; cross-allocator free or `(NULL, 0)` `slice::from_raw_parts` UB.
   - **Panic DoS, OOM & numeric bugs:** `.unwrap()`, `.expect()`, `[i]`, or `&str[..n]` byte slicing on untrusted input (`LIM-2`); `Vec::with_capacity(wire_len)` or `read_to_string` without `try_reserve` / `Read::take` bounds (`SVC-5`); lossy `as usize`/`as u8` casts (`AUD-3`) or unchecked `+`/`*` on sizes (`LIM-3`).
   - **Concurrency, `.await` & security:** `std::sync::MutexGuard`/`RefCell` held across `.await` (`CON-3`); `select!`/`timeout` dropping non-cancel-safe futures (`send`/`read_exact` without `reserve()` or external accumulators `CON-4`); unbounded channels (`CON-5`) or blocking syscalls on async executors; `Path::join` traversal / TOCTOU (`SVC-9`), `AssertSqlSafe` SQLi (`AUD-4`), disabled TLS validation (`AUD-5`), `==` on MACs (`AUD-8`), or `#[derive(Debug)]` on secrets (`AUD-7`).

3. **Pass 2 — `Medium` (Zero-Dread Documentation, API Contracts, SemVer & Cargo)**
   - **Explanation & contract gaps:** Missing `//!` module architecture story; `pub` APIs missing `# Errors`, `# Panics`, `# Safety`, or `# Cancel Safety` (`async fn`); borrow-split structs, `Drop` field-order dependencies (fields drop top-to-bottom!), or lock orders lacking `// WHY:` / `// INVARIANT:` comments.
   - **API & manifest traps:** `&String`/`&Vec<T>` params (`ptr_arg`); `let _ = guard()` immediate drop (`let_underscore_drop`); unboxed >32B `Error` enums (`result_large_err`); `#[cfg(target_*)]` inside `build.rs` (checks host, not target!); non-additive Cargo features; `#![deny(warnings)]` in source; missing `#[non_exhaustive]` on extensible public enums/configs; virtual workspace missing `resolver = "3"`.

4. **Pass 3 — `Low` (Idioms, Allocation Churn & Edition 2024 Modernization)**
   - `.clone()` or `Arc<Mutex<T>>` where NLL field projection, `Cow<'_, str>`, or `thread::scope` suffices; mid-pipeline `.collect::<Vec<_>>()` (`needless_collect`); double map lookup instead of `Entry` / `Borrow<Q>`; `#[allow]` instead of `#[expect(..., reason = "...")]`; pre-2024 boilerplate replaceable by `let` chains (`1.88`), `if let` match guards (`1.95`), `DropGuard` (`1.100`), or `use<...>`.

## Reporting Format

Group findings by `Blocker`, `High`, `Medium`, `Low`, citing `file:line`, the concrete failure/UB/cancel/exploit trace, and a minimal Edition 2024 fix.

## References
- [Complete Rust 2024 Review Checklist & Read-Only Grep Triage](./references/rust-review-checklist-and-grep-triage.md) — Safe pre-build grep commands (`AUD-1`–`AUD-10`), 6 category-by-category `Anti-Pattern` vs. `Preferred Fix` tables, and PR review report template.
- [Line-by-Line `unsafe`, Ownership & `.await` Cancellation Audit Trace](./references/unsafe-and-async-audit-trace.md) — Mandatory provenance/invariant trace tables for uncompilable diffs, `unsafe`/FFI blocks, `Drop` ordering, and `select!` cancellation paths.
