# Compiler Lints, `clippy.toml` Policy, `#[expect]` & Negative `compile_fail` Proofs

Distilled from **`rustc` Lint Reference**, **Clippy Configuration (`clippy.toml`)**, **Rust Design Patterns (`§4.2` `#![deny(warnings)]` anti-pattern)**, and **`RELEASES.md` (`1.89`–`1.100.1`)**.

## 1. Production `[workspace.lints]` + `clippy.toml` Separation

Why pairing `[workspace.lints]` in `Cargo.toml` with `clippy.toml` is essential: denying `clippy::unwrap_used`, `expect_used`, and `indexing_slicing` prevents catastrophic production outages (e.g., Cloudflare's Nov 2025 `unwrap()` incident), **while `clippy.toml` exempts `#[cfg(test)]` modules** so unit tests stay concise and readable!

```toml
# clippy.toml — place at workspace root next to Cargo.toml
msrv = "1.100.0"
allow-unwrap-in-tests = true
allow-expect-in-tests = true
allow-indexing-slicing-in-tests = true
allow-dbg-in-tests = true
doc-valid-idents = ["OAuth2", "WebAuthn", "Argon2id", "PostgreSQL", "SQLx", "GitHub", "OpenTelemetry", "IPv4", "IPv6"]

# Ban dangerous stdlib / ecosystem calls in production code with custom remediation hints:
disallowed-methods = [
    { path = "std::env::set_var", reason = "unsound in multithreaded binaries; pass Command::env per child" },
    { path = "std::mem::forget", reason = "leaks closure captures; prefer ManuallyDrop or 1.100 DropGuard::dismiss" },
]
```

```toml
# Root Cargo.toml — [workspace.lints] baseline
[workspace.lints.cargo]
unused_dependencies = "warn"           # Stabilized in Cargo 1.100

[workspace.lints.rust]
unsafe_code = "deny"                   # Or "forbid" in pure-domain/HTTP crates; #[expect] per FFI module
unsafe_op_in_unsafe_fn = "deny"
missing_docs = "warn"
mismatched_lifetime_syntaxes = "deny"  # Stabilized in Rust 1.89
let_underscore_drop = "deny"
integer_to_ptr_transmutes = "deny"     # Stabilized in Rust 1.91
dangerous_implicit_autorefs = "deny"   # Deny-by-default in Rust 1.89
unexpected_cfgs = { level = "warn", check-cfg = ['cfg(docsrs)', 'cfg(loom)'] }

[workspace.lints.rustdoc]
broken_intra_doc_links = "deny"
private_intra_doc_links = "deny"
invalid_codeblock_attributes = "deny"
invalid_rust_codeblocks = "deny"
invalid_markdown_table = "deny"        # Stabilized in Rust 1.100

[workspace.lints.clippy]
allow_attributes = "deny"              # Forces `#[expect(lint, reason = "...")]` everywhere!
allow_attributes_without_reason = "deny"
undocumented_unsafe_blocks = "deny"
multiple_unsafe_ops_per_block = "deny"
await_holding_lock = "deny"
await_holding_refcell_ref = "deny"
non_send_fields_in_send_ty = "deny"
unwrap_used = "warn"
expect_used = "warn"
indexing_slicing = "warn"
cast_possible_truncation = "warn"
cast_sign_loss = "warn"
cast_possible_wrap = "warn"
dbg_macro = "deny"
todo = "warn"
doc_markdown = "warn"
missing_errors_doc = "warn"
missing_panics_doc = "warn"
missing_safety_doc = "deny"
```

> **Never write `#![deny(warnings)]` in `.rs` source files!** A minor `rustc` upgrade adding a benign deprecation/style lint immediately breaks every downstream `cargo install` or library consumer. Enforce zero-warning CI exclusively via Cargo `1.97`'s **`CARGO_BUILD_WARNINGS=deny`** (or `.cargo/config.toml` `[build] warnings = "deny"`).

---

## 2. Compile-Time `const` Oracles & Negative `compile_fail,E0xxx` Proofs

Prove **both** that valid inputs produce exact results at compile time (`const { ... }` catches every const-eval UB, out-of-bounds read, or arithmetic overflow as a hard compiler error!) **and** that invalid uses (lifetime escapes, `!Send` cross-thread leaks, typestate violations) fail compilation with the **exact expected `rustc` error code**:

```rust
//! Compile-time `const` evaluation oracle and `#[cfg(doctest)]` negative `compile_fail` proofs.

use core::marker::PhantomData;
use std::rc::Rc;

/// Thread-pinned session guard (`!Send` and `!Sync` by construction).
pub struct ThreadLocalLease<'env> {
    token_id: u64,
    // `Rc<()>` opts out of both `Send` and `Sync` cleanly without nightly negative impls!
    _not_send_sync: PhantomData<(*const (), &'env (), Rc<()>)>,
}

impl<'env> ThreadLocalLease<'env> {
    /// Binds a lease tied to `'env` and the creating OS thread.
    #[must_use]
    pub const fn acquire(_scope: &'env u64, token_id: u64) -> Self {
        Self {
            token_id,
            _not_send_sync: PhantomData,
        }
    }

    /// Returns the bound token identifier.
    #[must_use]
    pub const fn token_id(&self) -> u64 {
        self.token_id
    }
}

/// Pure `const`-evaluable checksum verified at both compile time and runtime.
///
/// # Examples
///
/// ```
/// # use tier4_verify_demo::fletcher16_const;
/// const COMPILE_TIME_ORACLE: u16 = fletcher16_const(b"abcde");
/// assert_eq!(COMPILE_TIME_ORACLE, 0xC8F0);
/// assert_eq!(fletcher16_const(b"abcde"), COMPILE_TIME_ORACLE);
/// ```
#[must_use]
pub const fn fletcher16_const(data: &[u8]) -> u16 {
    let mut sum1 = 0_u16;
    let mut sum2 = 0_u16;
    let mut idx = 0;
    while idx < data.len() {
        // INVARIANT: `idx < data.len()` is checked by the `while` guard in `const fn`.
        #[expect(
            clippy::indexing_slicing,
            reason = "const fn cannot use Slice::get()?; idx < data.len() proven above"
        )]
        let byte = data[idx] as u16;
        sum1 = (sum1 + byte) % 255;
        sum2 = (sum2 + sum1) % 255;
        idx += 1;
    }
    (sum2 << 8) | sum1
}

const _: () = assert!(fletcher16_const(b"abcde") == 0xC8F0);

#[cfg(doctest)]
mod negative_compile_fail_proofs {
    /// Proves [`crate::ThreadLocalLease`] cannot be sent across threads (`E0277` `!Send`).
    ///
    /// ```compile_fail,E0277
    /// use tier4_verify_demo::ThreadLocalLease;
    /// fn require_send<T: Send>(_: T) {}
    /// let anchor = 1_u64;
    /// let lease = ThreadLocalLease::acquire(&anchor, 7);
    /// require_send(lease); // MUST FAIL with E0277 (`!Send`)
    /// ```
    pub struct LeaseIsNotSendProof;

    /// Proves [`crate::ThreadLocalLease`] cannot outlive its `'env` anchor (`E0597`).
    ///
    /// ```compile_fail,E0597
    /// use tier4_verify_demo::ThreadLocalLease;
    /// let dangling = {
    ///     let short_lived = 99_u64;
    ///     ThreadLocalLease::acquire(&short_lived, 1)
    /// }; // MUST FAIL with E0597 (`short_lived` dropped while borrowed)
    /// let _ = dangling.token_id();
    /// ```
    pub struct LeaseCannotOutliveScopeProof;
}
```
