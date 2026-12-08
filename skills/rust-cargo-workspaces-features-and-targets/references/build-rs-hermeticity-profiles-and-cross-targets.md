# Hermetic `build.rs` Scripts, Profile Tuning & Cross-Compilation Target Matrix

Distilled from **The Cargo Book (`build-scripts`, `profiles`, `external-tools`)** and **`RELEASES.md` (`1.84`, `1.97`, `1.99`, `1.100`)**.

## 1. Hermetic, Cross-Compilation-Safe `build.rs` Blueprint

Three bugs account for 90% of broken `build.rs` scripts:
1. **Using `#[cfg(target_os = "...")]` inside `build.rs`:** Tests the *build host* (e.g., macOS laptop), **not** the `--target x86_64-unknown-linux-musl` artifact being built! Read `CARGO_CFG_TARGET_*` environment variables at runtime instead.
2. **Emitting custom `cargo::rustc-cfg=` without `cargo::rustc-check-cfg=`:** Triggers `unexpected_cfgs` warnings in `src/lib.rs`!
3. **Forgetting `cargo::rerun-if-changed=` or writing outside `OUT_DIR`:** Forces full rebuilds on every edit and breaks read-only vendor/`cargo package` verification!

```rust
// Example `build.rs` (placed at crate root next to `Cargo.toml`):
//
// use std::env;
// use std::fs;
// use std::path::PathBuf;
//
// fn main() {
//     // 1. Narrow rebuild triggers immediately (`cargo::` double-colon syntax):
//     println!("cargo::rerun-if-changed=build.rs");
//     println!("cargo::rerun-if-env-changed=APP_BUILD_CHANNEL");
//
//     // 2. Register custom `cfg` names & allowed values for `--check-cfg`:
//     println!("cargo::rustc-check-cfg=cfg(target_pointer_64)");
//
//     // 3. Query TARGET properties via runtime env vars (NEVER `#[cfg(target_*)]`!):
//     let target_ptr_width = env::var("CARGO_CFG_TARGET_POINTER_WIDTH").unwrap_or_default();
//     if target_ptr_width == "64" {
//         println!("cargo::rustc-cfg=target_pointer_64");
//     }
//
//     let target_os = env::var("CARGO_CFG_TARGET_OS").unwrap_or_else(|_| String::from("unknown"));
//     let channel = env::var("APP_BUILD_CHANNEL").unwrap_or_else(|_| String::from("dev"));
//
//     // 4. Write generated source strictly inside `OUT_DIR`:
//     let out_dir = PathBuf::from(env::var_os("OUT_DIR").expect("Cargo sets OUT_DIR"));
//     let generated = format!(
//         "/// Target OS recorded at build time.\npub const BUILT_FOR_OS: &str = {target_os:?};\n\
//          /// Release channel recorded at build time.\npub const BUILD_CHANNEL: &str = {channel:?};\n"
//     );
//     fs::write(out_dir.join("build_info.rs"), generated).expect("failed writing OUT_DIR/build_info.rs");
// }
```

### Consuming `OUT_DIR` Generated Code Cleanly in `src/lib.rs`

Encapsulate `include!(concat!(env!("OUT_DIR"), "/..."))` inside a dedicated private or documented submodule so generated items don't pollute top-level namespaces:

```rust
//! Consuming target-specific metadata without host-vs-target cross-compile bugs.

/// Target-tuple metadata summary usable across native and cross-compiled targets.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TargetSummary {
    /// Operating system family (`"macos"`, `"linux"`, `"windows"`, `"wasi"`, `"none"`).
    pub os: &'static str,
    /// CPU architecture (`"aarch64"`, `"x86_64"`, `"wasm32"`, `"riscv64"`).
    pub arch: &'static str,
    /// Little-endian (`true`) vs. big-endian (`false`).
    pub little_endian: bool,
}

/// Returns compile-target descriptors resolved for the **artifact target** (`src/lib.rs`, not `build.rs` host).
///
/// # Examples
///
/// ```
/// # use tier3_cargo_demo::current_target_summary;
/// let info = current_target_summary();
/// assert!(!info.arch.is_empty());
/// ```
#[must_use]
pub const fn current_target_summary() -> TargetSummary {
    TargetSummary {
        os: if cfg!(target_os = "macos") {
            "macos"
        } else if cfg!(target_os = "linux") {
            "linux"
        } else if cfg!(target_os = "windows") {
            "windows"
        } else {
            "other"
        },
        arch: if cfg!(target_arch = "aarch64") {
            "aarch64"
        } else if cfg!(target_arch = "x86_64") {
            "x86_64"
        } else if cfg!(target_arch = "wasm32") {
            "wasm32"
        } else {
            "other"
        },
        little_endian: cfg!(target_endian = "little"),
    }
}
```
*(Note: inside `src/lib.rs`, `cfg!(target_arch = ...)` accurately inspects the **target** being compiled; it is only inside `build.rs` and `proc-macro` crates—which execute on the host—that `cfg!(target_*)` reflects the host!)*

---

## 2. Profiles, `1.100` JSON Artifact Discovery & Target Tuple Matrix

### Fast Dev Tests + Production Release Profiles (`Cargo.toml`)

```toml
# Keep workspace code fast to compile & debuggable, while optimizing heavy third-party deps (crypto/image/sql):
[profile.dev.package."*"]
opt-level = 2

# Cargo 1.99 added the built-in `debug` profile (preparing `dev` for faster iteration defaults)
[profile.release]
opt-level = 3
lto = "thin"
codegen-units = 1
```

> **Cargo `1.100` Build-Cache Layout Rule:** Never hardcode `target/debug/deps/` or intermediate build paths in scripts! Cargo `1.100` reorganized intermediate artifact directories; always parse `cargo build --message-format=json` (`"reason":"compiler-artifact"`, `"executable"`, `"filenames"`).

### Production Cross-Compilation Target Tuple Matrix (`rustc --print host-tuple`)

| Target Tuple | Tier | Key Linkage & Ecosystem Rules |
| :--- | :---: | :--- |
| `x86_64-unknown-linux-gnu` / `aarch64-unknown-linux-gnu` | **Tier 1** | Rust `1.90+` uses `lld` by default on `x86_64-unknown-linux-gnu`; mind host `glibc` symbol version floor in older distros |
| `x86_64-unknown-linux-musl` / `aarch64-unknown-linux-musl` | **Tier 2 (host)** | Ideal for scratch/distroless containers; use `rustls` (not `openssl-sys`) and consider `mimalloc` over default musl allocator under heavy thread contention |
| `aarch64-apple-darwin` | **Tier 1** | Apple Silicon native; `128`-byte cache lines; use `leaks --atExit` when `LSan` is unavailable |
| `x86_64-pc-windows-msvc` / `aarch64-pc-windows-msvc` | **Tier 1** | Watch `OsStr`/UTF-16 wide paths, file-delete-while-open restrictions, and `std::fs::rename` atomicity |
| `wasm32-wasip2` / `wasm32-wasip3` | **Tier 2** (`wasip3` promoted in `1.100`) | Component Model WASI (WASI SDK 34 in `1.100`); `usize` is **32-bit** (audit `u64` ↔ `usize` `TryFrom` conversions!) |
