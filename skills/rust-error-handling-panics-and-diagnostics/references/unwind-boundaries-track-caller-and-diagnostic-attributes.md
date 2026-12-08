# Unwind Firewalls (`catch_unwind`), `Drop` Safety, `#[track_caller]` & `#[diagnostic::*]`

Distilled from **`std::panic`**, **The Rustonomicon (`unwinding`, `exception-safety`)**, **The Rust Reference (`attributes/diagnostics`)**, and **`RELEASES.md` (`1.85`, `1.92`)**.

## 1. Panic Firewalls (`catch_unwind`) & Explicit `close(self)` vs. `Drop`

1. **Unwinding across `extern "C"` or crashing a shared worker thread:** Always isolate untrusted task closures with `std::panic::catch_unwind`, extracting `&'static str` or `String` panic payloads cleanly without leaking raw `Box<dyn Any + Send>`.
2. **Fallible resource teardown (`close(self)` + non-panicking `Drop`):** `Drop::drop` returns `()` and **must never panic** (a panic during stack unwinding aborts the entire process immediately!). Expose an ownership-consuming `pub fn close(mut self) -> Result<(), E>` for explicit error handling, and fall back to best-effort silent cleanup in `Drop`:

```rust
//! Worker panic firewall, double-panic-safe `Drop`, `#[track_caller]`, and `#[diagnostic::*]`.

use std::any::Any;
use std::panic::{self, AssertUnwindSafe};

/// Outcome of executing an isolated plugin or worker job.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum JobOutcome<T> {
    /// Job completed normally.
    Completed(T),
    /// Job panicked under `panic = "unwind"`; message extracted safely.
    Panicked(String),
}

/// Runs `job` behind a panic firewall, converting unwind payloads into [`JobOutcome::Panicked`].
///
/// # Examples
///
/// ```
/// # use tier2_errors::{JobOutcome, run_isolated_job};
/// assert_eq!(run_isolated_job(|| 21 * 2), JobOutcome::Completed(42));
/// assert_eq!(
///     run_isolated_job(|| -> i32 { panic!("plugin invariant broken") }),
///     JobOutcome::Panicked(String::from("plugin invariant broken"))
/// );
/// ```
pub fn run_isolated_job<T>(job: impl FnOnce() -> T) -> JobOutcome<T> {
    // WHY: `job` owns all its state exclusively (`FnOnce`), so catching its unwind
    // exposes no half-mutated external references to surviving threads.
    match panic::catch_unwind(AssertUnwindSafe(job)) {
        Ok(value) => JobOutcome::Completed(value),
        Err(payload) => JobOutcome::Panicked(extract_panic_message(payload.as_ref())),
    }
}

fn extract_panic_message(payload: &(dyn Any + Send)) -> String {
    if let Some(&msg) = payload.downcast_ref::<&'static str>() {
        msg.to_owned()
    } else if let Some(msg) = payload.downcast_ref::<String>() {
        msg.clone()
    } else {
        String::from("non-string panic payload")
    }
}

/// Buffered sink demonstrating explicit fallible [`FlushGuard::close()`] + abort-safe [`Drop`].
#[must_use = "unbound `FlushGuard` flushes and closes immediately instead of buffering writes"]
pub struct FlushGuard {
    pending_bytes: usize,
    closed: bool,
}

impl FlushGuard {
    /// Creates an open buffered guard with `pending_bytes` staged.
    pub const fn new(pending_bytes: usize) -> Self {
        Self {
            pending_bytes,
            closed: false,
        }
    }

    /// Explicitly flushes staged bytes, surfacing flush errors to the caller.
    ///
    /// # Errors
    ///
    /// Returns `Err("flush quota exceeded")` if `pending_bytes > 4096`.
    pub fn close(mut self) -> Result<usize, &'static str> {
        self.closed = true;
        self.try_flush()
    }

    fn try_flush(&mut self) -> Result<usize, &'static str> {
        let flushed = self.pending_bytes;
        self.pending_bytes = 0;
        if flushed > 4096 {
            return Err("flush quota exceeded");
        }
        Ok(flushed)
    }
}

impl Drop for FlushGuard {
    fn drop(&mut self) {
        if !self.closed {
            // WHY: NEVER `.unwrap()` inside `Drop`! If we are already unwinding (`thread::panicking()`),
            // a second panic aborts the process instantly. Swallow or log best-effort cleanup errors.
            let _ = self.try_flush();
        }
    }
}
```

---

## 2. `#[track_caller]` Invariant Helpers & `#[diagnostic::*]` Compiler Guidance

### `#[track_caller]` for Accurate Caller Blame

Without `#[track_caller]`, panicking inside a shared validation helper blames line 12 of `util.rs` across 300 test failures. With `#[track_caller]`, both the panic message and `core::panic::Location::caller()` report the **exact offending call site**:

```rust
/// Asserts a monotonic sequence advance, blaming the caller's source line on violation.
///
/// # Panics
///
/// Panics with the caller's file/line if `next < prev`.
#[track_caller]
pub fn assert_monotonic_seq(prev: u64, next: u64) {
    assert!(
        next >= prev,
        "sequence regressed from {prev} to {next} at {}",
        core::panic::Location::caller()
    );
}
```

### Shaping Trait Compile Errors (`on_unimplemented` + `1.85` `do_not_recommend`)

When designing framework or domain traits with blanket adapters, pair `#[diagnostic::on_unimplemented]` on the trait with **`#[diagnostic::do_not_recommend]`** (stabilized in Rust `1.85`) on internal blanket impls so callers see actionable domain guidance instead of internal trait-solver plumbing:

```rust
/// Marker for domain events safe to persist into the audit log.
#[diagnostic::on_unimplemented(
    message = "`{Self}` cannot be appended to the audit stream",
    label = "`{Self}` is not registered as an `AuditEvent`",
    note = "implement `AuditEvent` for `{Self}` or wrap raw payloads in `RedactedPayload`"
)]
pub trait AuditEvent {
    /// Stable schema identifier written into the event envelope.
    fn event_kind(&self) -> &'static str;
}

/// Internal bridge trait converting legacy records into [`AuditEvent`].
pub trait LegacyRecord {
    /// Legacy event code.
    fn legacy_code(&self) -> &'static str;
}

// WHY (`1.85` `do_not_recommend`): Prevents `rustc` from telling callers who pass `String`
// "the trait `LegacyRecord` is not implemented for `String`"—keeping diagnostics focused on `AuditEvent`!
#[diagnostic::do_not_recommend]
impl<T: LegacyRecord> AuditEvent for T {
    fn event_kind(&self) -> &'static str {
        self.legacy_code()
    }
}
```
