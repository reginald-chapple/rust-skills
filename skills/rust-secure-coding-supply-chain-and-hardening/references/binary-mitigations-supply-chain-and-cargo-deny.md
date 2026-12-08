# Binary Exploit Mitigations, Supply-Chain Policy, `deny.toml` & Fuzzing

Distilled from **`rustc` Exploit Mitigations (`src/doc/rustc/src/exploit-mitigations.md`)** and **Awesome Rust Security Guide (`DEP-1`–`DEP-5`, `SUP-1`–`SUP-10`, `HARD-1`–`HARD-5`, `TOOL-3`)**.

## 1. `rustc` Binary Exploit Mitigation & Release Profile Matrix

| Mitigation | Linux / macOS / Win Default in `rustc 1.100` | Explicit Hardening Flag / `Cargo.toml` Setting |
| :--- | :---: | :--- |
| **PIE (`ET_DYN` Full ASLR), NX Stack/Heap, Stack-Clash Probes, Full RELRO** | **Enabled by default** | Verify ELF via `readelf -h` (`DYN`) and `readelf -l -d` (`GNU_RELRO`, `BIND_NOW`) |
| **Release Integer Overflow Checks (`HARD-1`)** | **Disabled** in `--release` | **`[profile.release] overflow-checks = true`** + `cargo test --release` |
| **Build-Path Scrubbing in Panic Strings (`HARD-3`)** | Raw `$HOME` / `$CARGO_HOME` embedded! | **`--remap-path-prefix=$HOME=~` + `--remap-path-scope=macro,diagnostics,object`** (`1.95+`) |
| **Forward-Edge CFI / Windows CFG** | Off (Linux), opt-in (Win) | Windows: `-C control-flow-guard=yes`; Linux FFI (nightly): `-Z sanitizer=cfi -C lto` |
| **ARM64 PAC + BTI / Stack Protector (C FFI)** | Target-dependent | ARM64 Linux/macOS FFI: `-Z branch-protection=bti,pac-ret -Z stack-protector=strong` (nightly) |

```toml
# Cargo.toml — Hardened Production Service Release Profile
[lints.rust]
unsafe_code = "forbid" # Use "deny" ONLY in isolated low-level crates that require audited `unsafe`

[profile.release]
overflow-checks = true # Traps arithmetic wrap across workspace AND all third-party crates!
panic = "unwind"       # Servers catch panics at request boundary; use "abort" for CLIs / firmware
lto = "thin"
codegen-units = 1
```

---

## 2. Production `deny.toml`, Supply-Chain CI & Trusted Publishing

1. **Commit `Cargo.lock` for binaries, services, and reproducible workspaces**, and run every CI/Docker/release command with **`--locked`**.
2. **Enforce `cargo-deny` (`>= 0.20`) + `cargo-vet` + `cargo-auditable` + `cargo-cyclonedx`:**

```toml
# deny.toml — Supply-chain advisory, unsoundness, license, and registry firewall
[advisories]
ignore = []
unmaintained = "workspace"
unsound = "all"            # Rejects transitive crates flagged unsound in RustSec!
yanked = "deny"

[licenses]
allow = ["MIT", "Apache-2.0", "BSD-2-Clause", "BSD-3-Clause", "ISC", "Unicode-3.0", "Zlib"]
confidence-threshold = 0.85

[bans]
multiple-versions = "warn"
wildcards = "deny"         # Bans `*` version dependencies
deny = [
    { name = "openssl-sys", reason = "use pure-Rust rustls >= 0.23.45 instead" },
    { name = "serde_yaml", reason = "archived upstream; use TOML or JSON" },
    { name = "serde_yml", reason = "unsound advisories (RUSTSEC-2025-0068)" },
    { name = "bincode", reason = "unmaintained (RUSTSEC-2025-0141); use postcard with size limits" },
    { name = "wee_alloc", reason = "unmaintained Wasm allocator with leak bugs" },
]

[sources]
unknown-registry = "deny"
unknown-git = "deny"
allow-registry = ["https://github.com/rust-lang/crates.io-index"]
```

### Credential-Isolated CI Build, SBOM & OIDC Trusted Publishing Pipeline

- **Never expose publish/cloud secrets to jobs that compile dependencies** (`build.rs` and `proc-macro` crates run during `cargo build`/`package`!). Split `verify` (no secrets, builds & tests `--locked`) from `publish` (mints short-lived OIDC token via `rust-lang/crates-io-auth-action` and runs **`cargo publish --locked --no-verify`** without restoring untrusted PR caches!).
- Embed auditable dependency lists directly into production binaries and emit CycloneDX SBOMs:
  ```sh
  cargo auditable build --release --locked
  cargo cyclonedx --format json --all-features
  ```

---

## 3. Structure-Aware Parser Fuzzing with Round-Trip Oracles (`cargo-fuzz`)

Fuzzing `let _ = parse(data);` catches panics and OOMs, **but misses silent logic corruption**. Always pair crash fuzzing with a **round-trip serialize↔deserialize oracle**:

```rust
//! Fuzz-ready bounded TLV packet codec with a deterministic round-trip correctness oracle.

/// Bounded Tag-Length-Value frame (`max_payload <= 256` enforced at decode and encode boundaries).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TlvRecord {
    /// Record type tag.
    pub tag: u8,
    /// Validated payload (`len <= 256`).
    pub payload: Vec<u8>,
}

/// Encodes `rec` into `[tag, len_hi, len_lo, payload...]` (`None` if `payload.len() > 256`).
#[must_use]
pub fn encode_tlv(rec: &TlvRecord) -> Option<Vec<u8>> {
    if rec.payload.len() > 256 {
        return None;
    }
    let len_u16 = u16::try_from(rec.payload.len()).ok()?;
    let [hi, lo] = len_u16.to_be_bytes();
    let mut out = Vec::with_capacity(3 + rec.payload.len());
    out.extend_from_slice(&[rec.tag, hi, lo]);
    out.extend_from_slice(&rec.payload);
    Some(out)
}

/// Decodes a [`TlvRecord`] safely from untrusted `wire` bytes without panicking or over-allocating.
#[must_use]
pub fn decode_tlv(wire: &[u8]) -> Option<TlvRecord> {
    let &[tag, hi, lo] = wire.first_chunk::<3>()?;
    let declared_len = usize::from(u16::from_be_bytes([hi, lo]));
    // SVC-5: Reject oversized wire lengths BEFORE allocating!
    if declared_len > 256 {
        return None;
    }
    let body = wire.get(3..3 + declared_len)?;
    let mut payload = Vec::new();
    payload.try_reserve_exact(declared_len).ok()?;
    payload.extend_from_slice(body);
    Some(TlvRecord { tag, payload })
}

/// Fuzz oracle callable from both `cargo-fuzz` (`fuzz_target!(|d| fuzz_oracle_tlv(d))`) and unit tests.
///
/// # Panics
///
/// Panics **only** if the `encode_tlv` ↔ `decode_tlv` round-trip invariant is violated!
///
/// # Examples
///
/// ```
/// # use tier4_security_demo::fuzz_oracle_tlv;
/// fuzz_oracle_tlv(&[0x07, 0x00, 0x03, b'A', b'B', b'C']);
/// fuzz_oracle_tlv(&[0xFF, 0xFF, 0xFF]); // Hostile oversized header: cleanly rejected, 0 panics!
/// ```
pub fn fuzz_oracle_tlv(untrusted: &[u8]) {
    // 1. Arbitrary hostile bytes must never panic or OOM:
    if let Some(decoded) = decode_tlv(untrusted) {
        // 2. Round-trip oracle: re-encoding and decoding must reproduce `decoded` bit-for-bit!
        let Some(reencoded) = encode_tlv(&decoded) else {
            panic!("decoded record violated <= 256 encode invariant");
        };
        assert_eq!(decode_tlv(&reencoded), Some(decoded));
    }
}
```
