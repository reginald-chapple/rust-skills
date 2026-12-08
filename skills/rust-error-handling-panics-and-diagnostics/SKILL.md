---
name: rust-error-handling-panics-and-diagnostics
description: >-
  Guides Rust 2024 error architecture, core::error::Error causal chains, panic
  and unwind boundaries, and custom compiler diagnostics: Result vs Option vs
  ControlFlow vs panic!, no_std-ready core::error::Error without Display/source()
  duplication, SemVer-safe library error types vs application context chains,
  unwind vs abort, catch_unwind/AssertUnwindSafe firewalls, Drop double-panic
  prevention, #[track_caller], #[must_use = "reason"], and
  #[diagnostic::on_unimplemented] + 1.85 #[diagnostic::do_not_recommend]. Use
  when designing crate error types, auditing unwrap/expect panics, isolating
  thread/FFI unwinds, or improving trait compile-error messages.
---

# Rust Error Handling, Panic Firewalls & Compiler Diagnostics

Fallible boundary design, causal error reporting, unwind safety, and compiler-diagnostic shaping distilled from **`core::error`**, **`core::ops::ControlFlow`**, **`std::panic`**, **The Rustonomicon (`unwinding`, `exception-safety`)**, **The Rust Reference (`attributes/diagnostics`)**, and **`RELEASES.md` (`1.85`–`1.100.1`)**.

> **Scope Distinction:** Use **`rust-error-handling-panics-and-diagnostics`** for `Result`/`Option`/`ControlFlow` contracts, `core::error::Error` design, panic/unwind firewalls, `#[track_caller]`, `#[must_use]`, and `#[diagnostic::*]` attributes. Use **`rust-axum-http-services-and-sqlx`** for RFC 9110 HTTP `IntoResponse` status mapping, **`rust-unsafe-soundness-memory-and-ffi`** for `"C"` vs `"C-unwind"` ABI rules, and **`rust-documentation-rustdoc-and-explanation`** for `# Errors` / `# Panics` doc sections.

## Core Error-Handling, Panic & Diagnostic Rules

### 1. `Result` vs. `Option` vs. `ControlFlow` vs. `panic!`
- **`Result<T, E>`** for every recoverable failure (I/O, network, parse, auth, capacity, timeout). Deny `clippy::unwrap_used` and `clippy::expect_used` in non-test library and service paths; if an internal invariant truly holds, prefer `let Some(v) = ... else { return Err(...); };` or document the exact proof inside `.expect("INVARIANT: ...")`.
- **`Option<T>`** only when absence has a single self-evident meaning (`Map::get`, `Iterator::next`).
- **`core::ops::ControlFlow<B, C>`** for non-error early exits in folds, visitors, and graph searches (`Iterator::try_fold`), keeping normal short-circuit termination distinct from `Err`.
- **`panic!` (`assert!`, `unreachable!`)** strictly for broken programmer preconditions/invariants—never for malformed external input or transient resource exhaustion.

### 2. `core::error::Error` (`no_std`-Ready), Non-Duplicating `source()` & SemVer Boundaries
- **Import `core::error::Error` (not `std::error::Error`):** Stabilized in `core`, keeping error types portable across `#![no_std]` + `alloc` and full `std` crates.
- **Single-mention causal chains:** Keep `Display` messages lowercase, concise, and free of trailing punctuation. When `Error::source(&self)` returns `Some(cause)`, **do not also interpolate `{cause}` inside `Display`**—otherwise causal chain printers emit duplicate text (`"config load failed: invalid port: invalid port"`).
- **Libraries vs. Applications:** Public libraries define structured `#[non_exhaustive]` enums (or an opaque `pub struct Error(Box<ErrorKind>)` to keep third-party error types out of your public SemVer surface, and to shrink fat `Result<T, BigError>` stack frames—`clippy::result_large_err`). Application binaries/CLIs attach call-site context via `anyhow::Context` or `Box<dyn core::error::Error + Send + Sync + 'static>`.

### 3. `unwind` vs. `abort`, `catch_unwind` Firewalls & `Drop` Double-Panic Safety
- **`catch_unwind` is a process/thread firewall, never control flow:** Use `std::panic::catch_unwind` only at `extern "C"` FFI shims, worker thread boundaries, plugin hosts, or test runners—and remember it is a no-op if the binary compiles with `panic = "abort"`.
- **Exception safety (`UnwindSafe`):** Never slap `AssertUnwindSafe` onto shared mutable state that could be left half-updated on unwind; repair or roll back state via RAII (`core::mem::DropGuard`) first.
- **Never panic in `Drop` during unwind:** An uncaught panic inside `Drop::drop` while `std::thread::panicking()` is `true` triggers an immediate process abort. Log or swallow cleanup errors inside `Drop`, and provide an explicit fallible `pub fn close(self) -> Result<(), E>` for callers who need cleanup errors.

### 4. `#[track_caller]` & Actionable `#[must_use = "..."]` Contracts
- Add **`#[track_caller]`** on custom assertion/unwrap helpers and index/contract accessors so panic locations point to the caller's line rather than wrapper internals.
- Annotate RAII guards, builders, and pure value-returning functions with **`#[must_use = "explain what is lost if ignored"]`** (`Result` and `ControlFlow` are already `#[must_use]`, and Rust `1.92`/`1.97` automatically recognize uninhabited `!` branches).

### 5. Trait Error UX: `#[diagnostic::on_unimplemented]` & `1.85` `#[diagnostic::do_not_recommend]`
- Place **`#[diagnostic::on_unimplemented(message = "...", label = "...", note = "...")]`** on public extension/handler traits so missing-bound errors state the exact domain fix, and tag internal blanket `impl`s with **`#[diagnostic::do_not_recommend]` (`1.85`)** so `rustc` hides internal adapter bounds from user diagnostics.

## Error & Panic Hygiene Verification Commands

```sh
# Ban unguarded unwrap/expect, oversized stack Error enums, and panic-in-result-fn anti-patterns
cargo clippy --all-targets --all-features -- \
  -D warnings -W clippy::unwrap_used -W clippy::expect_used \
  -W clippy::panic_in_result_fn -W clippy::result_large_err
```

## References
- [`core::error::Error` Chains, SemVer-Shielded Library Errors & `ControlFlow`](./references/core-error-chains-library-vs-app-and-control-flow.md) — `Result`/`Option`/`ControlFlow` matrix, non-duplicating `source()` chain walker, boxed-kind `result_large_err` layout, and `ControlFlow` visitor short-circuiting.
- [Unwind Firewalls (`catch_unwind`), `Drop` Safety, `#[track_caller]` & `#[diagnostic::*]`](./references/unwind-boundaries-track-caller-and-diagnostic-attributes.md) — `catch_unwind` worker/FFI boundary, `close(self)` + non-panicking `Drop`, `#[track_caller]`, `#[must_use]`, and `#[diagnostic::on_unimplemented]` + `do_not_recommend`.
