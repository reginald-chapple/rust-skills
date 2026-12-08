# Edition 2024 Workspace Manifests, Resolver v3, Additive Features & `[lints.cargo]`

Distilled from **The Cargo Book (`workspaces`, `resolver`, `features`, `lints`)**, **Rust 2024 Edition Guide (`cargo-resolver`, `cargo-inherited-default-features`, `cargo-table-key-names`)**, and **`RELEASES.md` (`1.97`, `1.99`, `1.100`)**.

## 1. Canonical Edition 2024 Virtual Workspace `Cargo.toml` (`Rust 1.100+`)

```toml
# Root Cargo.toml — Virtual Workspace
[workspace]
members = ["crates/*"]
# MANDATORY on virtual workspaces: only `[package] edition = "2024"` implies resolver = "3";
# virtual `[workspace]` manifests must declare `resolver = "3"` explicitly!
resolver = "3"

[workspace.package]
version = "0.4.0"
edition = "2024"
rust-version = "1.100"
license = "MIT OR Apache-2.0"

[workspace.dependencies]
# Disable heavy default features at workspace root so `no_std` / lean members stay minimal:
serde = { version = "1.0", default-features = false, features = ["alloc"] }
tokio = { version = "1.44", default-features = false }

# Cargo 1.100 built-in manifest lints:
[workspace.lints.cargo]
unused_dependencies = "warn"

[workspace.lints.rust]
missing_docs = "warn"
unsafe_op_in_unsafe_fn = "deny"
unexpected_cfgs = { level = "warn", check-cfg = ['cfg(docsrs)'] }

[workspace.lints.rustdoc]
broken_intra_doc_links = "deny"
invalid_markdown_table = "deny"

[workspace.lints.clippy]
undocumented_unsafe_blocks = "deny"
multiple_unsafe_ops_per_block = "deny"
```

### Member `Cargo.toml` (`1.99` `default-features` Override & `dep:` / `?` Additive Features)

```toml
# crates/engine-core/Cargo.toml
[package]
name = "engine-core"
version.workspace = true
edition.workspace = true
rust-version.workspace = true
license.workspace = true

[lints]
workspace = true

[features]
default = ["std"]
# Strictly additive: enabling `std` or `serde` only ADDS trait impls and helper APIs!
std = ["serde?/std", "dep:tokio"]
serde = ["dep:serde", "serde/derive"]

[dependencies]
# Rust 1.99 + Edition 2024 allows overriding `default-features = false` on inherited deps:
serde = { workspace = true, optional = true, default-features = false }
tokio = { workspace = true, optional = true, features = ["rt", "sync"] }
```

### `.cargo/config.toml`: Cargo `1.97` `build.warnings` & `1.100` Publish-Age Cooldowns

```toml
# .cargo/config.toml
[build]
# Stabilized in Cargo 1.97: denies warnings in local workspace crates WITHOUT breaking
# third-party dependency crates or invalidating target caches like `RUSTFLAGS="-D warnings"`!
warnings = "deny"
```

---

## 2. Strictly Additive Feature Design (Surviving Cargo Feature Unification)

When Crate `A` enables `my-lib/backend-fast` and Crate `B` enables `my-lib/backend-portable` in the same workspace, Cargo builds **one** unified `my-lib` with **both features enabled**!

| Pattern |Under `--all-features` | Verdict |
| :--- | :--- | :--- |
| `#[cfg(all(feature = "a", feature = "b"))] compile_error!(...)` | **Breaks `--all-features` & workspace unification!** | **Anti-pattern** (use separate adapter crates instead!) |
| Changing a `pub fn` signature when `feature = "async"` is active | Breaks downstream callers expecting original signature | **Anti-pattern** (expose `send()` and `send_async()` side by side!) |
| Deterministic fallback priority when multiple backends are active | Compiles cleanly across every feature subset | **Idiomatic additive Rust** |

```rust
//! Strictly additive feature selection that compiles cleanly under `--no-default-features` and `--all-features`.

/// Selected compression strategy resolved deterministically without mutually exclusive `compile_error!`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CodecBackend {
    /// Portable baseline fallback (always available).
    PortableRle,
    /// Optional high-speed dictionary backend.
    FastDict,
}

/// Resolves the active [`CodecBackend`] using deterministic priority instead of mutually exclusive `cfg` errors.
///
/// # Examples
///
/// ```
/// # use tier3_cargo_demo::{CodecBackend, active_backend};
/// assert!(matches!(active_backend(), CodecBackend::PortableRle | CodecBackend::FastDict));
/// ```
#[must_use]
pub const fn active_backend() -> CodecBackend {
    // WHY: Priority cascade (`if cfg!(...)`) ensures enabling multiple additive features in a
    // workspace never causes duplicate-symbol or `compile_error!` build failures!
    if cfg!(feature = "fast-dict") {
        CodecBackend::FastDict
    } else {
        CodecBackend::PortableRle
    }
}
```
