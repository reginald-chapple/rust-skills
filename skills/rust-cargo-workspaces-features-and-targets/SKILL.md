---
name: rust-cargo-workspaces-features-and-targets
description: >-
  Guides Cargo workspace architecture, Edition 2024 Resolver v3, additive
  feature flags, --check-cfg, [workspace.lints] and 1.100 [lints.cargo],
  hermetic build.rs scripts, profiles, and cross-compilation targets: explicit
  virtual-workspace resolver = "3", MSRV-aware resolution, 1.99 inherited
  default-features = false override, dep:/? feature syntax, 1.100
  cargo::unused_dependencies, 1.97 build.warnings = "deny", build.rs
  CARGO_CFG_TARGET_* vs host #[cfg] trap, OUT_DIR codegen, 1.100 JSON artifact
  discovery, and Linux gnu/musl, macOS, Windows MSVC, and WASI targets. Use when
  structuring Cargo workspaces, features, build.rs scripts, or cross-builds.
---

# Cargo Workspaces, Resolver v3, Features, `build.rs` & Targets

Workspace architecture, feature unification, build-script hermeticity, and multi-target release engineering distilled from **The Cargo Book**, **Rust 2024 Edition Guide (`cargo-*`)**, **`rustc` Platform Support**, and **`RELEASES.md` (`1.84`–`1.100.1`)**.

> **Scope Distinction:** Use **`rust-cargo-workspaces-features-and-targets`** for `Cargo.toml` workspaces, Resolver v3, feature flags, `build.rs`, profiles, and cross-compilation targets. Use **`rust-documentation-rustdoc-and-explanation`** for `rustdoc` and doctests, **`rust-secure-coding-supply-chain-and-hardening`** for `Cargo.lock` / `cargo-deny` / `cargo-vet` / SBOM policy, and **`rust-no-std-and-embedded`** for bare-metal `thumbv*`/`riscv*` linker scripts.

## Core Cargo Workspace, Feature & Target Rules

### 1. Virtual Workspaces, Explicit `resolver = "3"` & `1.99` Inheritance
- **Always set `resolver = "3"` in `[workspace]`:** Single-crate `edition = "2024"` packages imply `resolver = "3"` (MSRV-aware dependency selection + target/dev feature isolation), **but virtual `[workspace]` manifests still default to legacy resolution unless `resolver = "3"` is written explicitly!**
- **Single source of truth:** Centralize `[workspace.package]` (`edition = "2024"`, `rust-version = "1.100"`), `[workspace.dependencies]`, and `[workspace.lints]`. Since Rust `1.99`, Edition 2024 members may override `dep = { workspace = true, default-features = false }` cleanly. Use strict Edition 2024 hyphenated keys (`[package]`, `dev-dependencies`, `build-dependencies`, `default-features`, `crate-type`, `proc-macro`).

### 2. Strictly Additive `[features]` & `--check-cfg` (`unexpected_cfgs`)
- **Never write mutually exclusive features:** Cargo unifies enabled features across the entire build graph; enabling `--all-features` must always compile and strictly *add* capabilities! If two backends exist (e.g., `ring` vs. `aws-lc-rs`), pick a deterministic precedence order when both are enabled rather than `compile_error!`.
- **Explicit `dep:` & weak `?` syntax:** Gate optional crates with `tls = ["dep:rustls", "tokio?/net"]` so optional dependencies don't pollute `[features]` with implicit同名 feature flags.
- **Zero `unexpected_cfgs`:** Declare custom `cfg` tokens in `[lints.rust] unexpected_cfgs = { level = "warn", check-cfg = ['cfg(docsrs)'] }` or via `cargo::rustc-check-cfg=` in `build.rs`.

### 3. `[workspace.lints]`, Cargo `1.100` `[lints.cargo]` & `1.97` `build.warnings`
- Enable **`[workspace.lints.cargo] unused_dependencies = "warn"`** (introduced in Cargo `1.100`) to prune dead dependencies that bloat compile times and supply-chain surface.
- **Replace `RUSTFLAGS="-D warnings"` in CI with Cargo `1.97` `build.warnings = "deny"`** (`.cargo/config.toml` or `CARGO_BUILD_WARNINGS=deny`): denies warnings across local workspace packages without busting Cargo's target cache or breaking third-party dependencies!

### 4. Hermetic `build.rs` Rules (`OUT_DIR`, `cargo::` & `CARGO_CFG_TARGET_*`)
- **Modern `cargo::` directives & `rerun-if-changed`:** Always emit explicit `println!("cargo::rerun-if-changed=...");` lines (omitting them forces Cargo to re-run `build.rs` whenever *any* source file changes!). Emit generated Rust/C artifacts exclusively into **`OUT_DIR`**—never write into `src/`.
- **Cross-compilation `#[cfg]` trap inside `build.rs`:** `build.rs` compiles and executes on the **host** machine! `#[cfg(target_os = "linux")]` inside `build.rs` checks the *host*, silently miscompiling macOS→Linux or Linux→Windows cross-builds. Always read **`std::env::var("CARGO_CFG_TARGET_OS")` / `CARGO_CFG_TARGET_ARCH` / `CARGO_CFG_TARGET_ENV`** at runtime inside `build.rs`!

### 5. Profiles, `1.100` Artifact Discovery & Cross-Target Portability
- **Never hardcode `target/debug/deps/...` intermediate paths:** Cargo `1.100` changed its intermediate build-cache directory layout; tools locating artifacts must parse **`cargo build --message-format=json`**.
- **Portable pure-Rust deps for cross-targets:** Prefer pure-Rust TLS/compression (`rustls`, `zlib-rs`) so cross-compiling to `x86_64-unknown-linux-musl`, `aarch64-unknown-linux-gnu`, `x86_64-pc-windows-msvc`, and `wasm32-wasip2` / `wasm32-wasip3` (`1.100` Tier 2) avoids host C sysroot headaches.

## Workspace & Feature Verification Commands

```sh
# Check default, no-default, and all-features matrices + Cargo 1.97 warning gate + unused deps (1.100)
CARGO_BUILD_WARNINGS=deny cargo check --workspace --no-default-features
CARGO_BUILD_WARNINGS=deny cargo check --workspace --all-targets --all-features
cargo tree --workspace --duplicates
```

## References
- [Edition 2024 Workspace Manifests, Resolver v3, Additive Features & `[lints.cargo]`](./references/workspace-manifests-resolver-v3-features-and-lints.md) — Canonical virtual `Cargo.toml`, `1.99` `default-features = false` override, `dep:`/`?` additive feature matrix, `1.100` `unused_dependencies`, and `1.97` `.cargo/config.toml`.
- [Hermetic `build.rs` Scripts, Profile Tuning & Cross-Compilation Target Matrix](./references/build-rs-hermeticity-profiles-and-cross-targets.md) — Cross-safe `CARGO_CFG_TARGET_*` + `cargo::rustc-check-cfg` `build.rs` + `OUT_DIR` consumer, `1.100` JSON artifact discovery, and Linux/macOS/Windows/WASI target rules.
