---
name: rust-secure-coding-supply-chain-and-hardening
description: >-
  Guides security-critical Rust 2024 development, binary exploit mitigations,
  Cargo supply-chain verification, secret handling, cryptography/TLS, OWASP
  service defenses, and fuzzing: release overflow-checks, --remap-path-scope,
  PIE/RELRO/CFG/PAC+BTI/CFI, Cargo.lock --locked, cargo-deny (unsound = "all"),
  cargo-vet, cargo-auditable, CycloneDX SBOMs, Trusted Publishing,
  secrecy/zeroize memory wiping, constant-time subtle equality, unbiased
  getrandom, RFC 8996 rustls >= 0.23.45 (TLS 1.2/1.3 + X25519MLKEM768), OWASP
  timeout/size/TOCTOU/SSRF/SQLi bounds, and cargo-fuzz round-trip oracles. Use
  when hardening Rust binaries/services, auditing dependencies, handling
  secrets/TLS, or fuzzing parsers.
---

# Rust Secure Coding, Supply-Chain Governance & Binary Hardening

Production security engineering synthesized from **`rustc` Exploit Mitigations (`exploit-mitigations.md`)**, **Awesome Rust Security Guide (Oct 2026 / Edition 2024)**, **OWASP `CheatSheetSeries`**, and **IETF RFC 8996 (BCP 195 TLS 1.0/1.1 Deprecation)**.

> **Scope Distinction:** Use **`rust-secure-coding-supply-chain-and-hardening`** for binary hardening, supply-chain auditing (`cargo-deny`/`vet`/SBOMs), `secrecy`/constant-time/TLS crypto rules, OWASP service bounds, and `cargo-fuzz`. Use **`rust-authn-sessions-passkeys-and-oauth2`** for Argon2id password flows, `tower-sessions`, WebAuthn Passkeys, and RFC 9700 OAuth 2.0, **`rust-tokens-paseto-biscuit-jwt-and-authz`** for PASETO/Biscuit/JWT & Casbin AuthZ, and **`rust-unsafe-soundness-memory-and-ffi`** for FFI ABI soundness.

## Core Security, Supply-Chain & Hardening Rules

### 1. Binary Exploit Mitigations & Hardened `[profile.release]`
- **Enable `overflow-checks = true` in `[profile.release]` (`HARD-1`):** Prevents silent release integer wraparound across both your code and dependencies (validate with `cargo test --release`). Keep `panic = "unwind"` on multi-request servers so one request panic doesn't kill all in-flight connections (`HARD-2`).
- **Scrub host paths & harden FFI binaries:** `strip = "symbols"` does *not* remove build-machine paths embedded in `panic!` `Location` strings—pass `--remap-path-prefix` + `1.95` `--remap-path-scope` (`HARD-3`). `rustc` enables PIE (ASLR), NX, stack-clash probes, and Full RELRO by default on Linux; add `-C control-flow-guard` (Windows), ARM64 PAC+BTI, or nightly `-Z sanitizer=cfi` + `-Z stack-protector=strong` when linking C/C++ FFI, and sandbox processes via `landlock`/`seccompiler` or Wasmtime (`>= 49.0.2` with fuel + `StoreLimits`).

### 2. Supply-Chain Security (`Cargo.lock`, `cargo-deny`, `cargo-vet` & SBOMs)
- **Commit `Cargo.lock` & build `--locked` everywhere (`SUP-4`):** Use SemVer caret specs (never `=` pins that block security patches) paired with Cargo `1.100` publish-age cooldowns (RFC 3923).
- **Quarantine `build.rs` & `proc-macro` execution (`DEP-2`, `SUP-5`):** Any `cargo` or `rust-analyzer` run executes dependency build scripts! Vet new crates *before* building, enforce **`cargo deny check`** (`unsound = "all"`) and **`cargo vet`** in CI, build release binaries with **`cargo auditable build`**, attach **`cargo-cyclonedx` SBOMs**, and publish via short-lived OIDC **Trusted Publishing** (`cargo publish --locked --no-verify` in a build-free job).

### 3. Secrets (`secrecy` / `zeroize`), Constant-Time Ops & `rustls` (`RFC 8996`)
- **Fail-closed redacted secrets (`CRY-9`):** Load secrets from mounted files/stores into **`secrecy::SecretString` / `SecretBox`** (redacted `Debug`, zeroized on drop—never `#[derive(Debug)]` on credential structs or fall back to hardcoded defaults!).
- **Constant-time verification & CSPRNG (`CRY-5`, `CRY-6`):** Verify MACs/digests with **`hmac::Mac::verify_slice`** or **`subtle::ConstantTimeEq`** (never `==`!), and sample CSPRNG bytes via **`getrandom::fill`** (`>= 0.4`, using rejection sampling rather than biased `byte % len`).
- **Mandate TLS 1.2+ / TLS 1.3 (`RFC 8996` + `CRY-1`):** TLS 1.0 and 1.1 are banned (`RFC 8996`). Use **`rustls >= 0.23.45`** (default `aws-lc-rs` provider supporting post-quantum `X25519MLKEM768` + `rustls-platform-verifier`), never enable `*danger_accept_invalid*`, and avoid the unpatched `rsa` crate for signing/decryption (`CRY-7` Marvin timing leak).

### 4. OWASP Service Bounds, Deserialization, TOCTOU & SSRF Defenses
- **Bound every input's time, bytes & depth (`SVC-1`–`SVC-7`):** Configure HTTP/1 `header_read_timeout` (Slowloris), `h2 >= 0.4.16`, `RequestBodyLimitLayer`, `Semaphore` connection caps, `Read::take(cap + 1)` on decompressors, and `#[serde(try_from = "...")]` validation (use JSON/TOML/`postcard`; avoid archived `serde_yaml`, unsound `serde_yml`, and unbounded `bincode`).
- **Eliminate TOCTOU, Zip-Slip, SQLi, SSRF & Log Leaks (`SVC-8`–`SVC-14`):** Confine user file access via `cap_std::fs::Dir` (`>= 4.0.3`), extract archives via `tar >= 0.4.46` `unpack_in` / `zip >= 2.3.0` `extract`, bind SQL via `sqlx::query!` / `push_bind`, block SSRF redirects/proxies/non-global IPs on outbound `reqwest`, return generic 5xx client messages, and annotate handlers `#[tracing::instrument(skip_all)]`.

### 5. Structure-Aware Parser Fuzzing (`cargo-fuzz` + Round-Trip Oracles)
- Fuzz every untrusted parser/codec with `cargo-fuzz` + `arbitrary`, asserting both **zero panics/OOMs** on arbitrary slices and **`decode(&encode(&x)) == Some(x)`** round-trip equivalence.

## Security & Supply-Chain Verification Commands

```sh
# Enforce locked dependency graph, RustSec/unsoundness/license policy, and audited crate tree
cargo deny --all-features check advisories bans licenses sources
cargo vet --locked
CARGO_BUILD_WARNINGS=deny cargo test --workspace --release --locked
```

## References
- [Binary Exploit Mitigations, Supply-Chain Policy, `deny.toml` & Fuzzing](./references/binary-mitigations-supply-chain-and-cargo-deny.md) — `rustc` mitigation table, hardened `[profile.release]` + `--remap-path-scope`, `deny.toml`, OIDC Trusted Publishing CI, and `cargo-fuzz` oracle harnesses.
- [Secret Zeroization, Constant-Time Verification, CSPRNG & `rustls` (`RFC 8996`)](./references/secrets-zeroize-constant-time-and-rustls-tls.md) — Redacted zeroizing `SecretBytes`, constant-time tag verification, unbiased token sampling, `RFC 8996` `rustls >= 0.23.45` rules, and 2026 crypto crate matrix.
- [OWASP Service Hardening: Deserialization, TOCTOU, SSRF IP Firewalls & Log Hygiene](./references/owasp-service-bounds-toctou-ssrf-and-deserialization.md) — `SVC-1`–`SVC-14` defense checklist, validated domain wrappers, complete IPv4/IPv6/mapped-IPv6 SSRF IP validator, and structured log-injection guards.
