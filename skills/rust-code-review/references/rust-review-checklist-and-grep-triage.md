# Complete Rust 2024 Review Checklist & Read-Only Grep Triage

Distilled from **Awesome Rust Security Guide (`AUD-1`–`AUD-10`)**, **Rust API Guidelines**, **Clippy**, and **Edition 2024 Migration Lints**.

## 1. Read-Only Pre-Build Triage for Untrusted Repos / PRs (`SUP-5` / `AUD-9` / `AUD-10`)

`cargo check`, `cargo clippy`, and `rust-analyzer` execute `.cargo/config.toml` (`rustc-wrapper` / `runner`), `build.rs`, and `proc-macro` crates with your user privileges! Always run read-only inspection **before** invoking Cargo on unfamiliar checkouts:

```sh
# Zero code execution — pure file discovery and high-risk pattern scan:
REPO="."
find "$REPO" -name build.rs -o -name 'rust-toolchain*' -o -path '*/.cargo/config*'
grep -rnE --include=Cargo.toml '^ *(build|proc[-_]macro) *=' "$REPO"
grep -rniE --include='*.rs' \
  -e 'unsafe impl.*(Send|Sync)' -e '\.set_len\(' -e ' as [iu](8|16|32|64|128|size)' \
  -e 'AssertSqlSafe' -e 'danger_accept_invalid' -e 'AllowOrigin::mirror_request|permissive' \
  -e 'std::env::(set_var|remove_var)' "$REPO"
```

---

## 2. Six-Category Rust 2024 Audit Checklist

### A. `unsafe`, Memory Model & FFI (`Blocker`)

| Anti-Pattern in Diff | Failure / UB Mechanism | Required Rust 2024 Fix |
| :--- | :--- | :--- |
| `unsafe impl<T> Send for Wrap<T>` (missing `T: Send` / `T: Send + Sync`) | Cross-thread `Rc` / `!Send` race (`AUD-1`) | Match `std` bounds (`Box`-like: `T: Send`; `Arc`-like shared ref: `T: Send + Sync`) |
| `let mut v = Vec::with_capacity(n); unsafe { v.set_len(n); }` | Exposes uninitialized memory (`AUD-2`, instant UB on non-uninit types or read!) | Pass `&mut Vec<u8>` to `Read::read_buf` / `resize(n, 0)` or `MaybeUninit` slice |
| `&packed.field` or `0x4000_0000 as *mut Regs as &mut Regs` | Unaligned reference UB / LLVM speculative MMIO read | `&raw const packed.field` + `read_unaligned`; `read_volatile` / `write_volatile` |
| `slice::from_raw_parts(c_ptr, len)` when `c_ptr == NULL && len == 0` | `from_raw_parts` requires **non-null aligned** pointer even for length `0`! | Check `if len == 0 { &[] } else { ... }` after null check |
| `#[unsafe(no_mangle)] pub extern "C" fn f(m: RustEnum)` | Out-of-range C integer triggers instant discriminant UB; Rust panic unwinds into C | Accept `u32`/`c_int` + `TryFrom`; wrap body in `std::panic::catch_unwind` |

### B. Panic DoS, Numeric Overflow & Conversions (`High`)

| Anti-Pattern in Diff | Failure / Outage Mechanism | Required Rust 2024 Fix |
| :--- | :--- | :--- |
| `.unwrap()` / `.expect()` / `slice[i]` on request/file/config data | Remote single-packet crash / outage (`LIM-2`) | `.get(i).ok_or(...)?` and typed `Result` propagation |
| `&user_str[..max_len]` | Panics mid-UTF-8 codepoint (`'🦀'`) | `&user_str[..user_str.floor_char_boundary(max_len)]` (`1.91`) |
| `Vec::with_capacity(wire_u32 as usize)` | Attacker `u32::MAX` aborts process on OOM | Cap against `MAX_ITEMS`, then `vec.try_reserve_exact(n)?` |
| `wire_u64 as usize` or `signed_i32 as usize` | Truncates on 32-bit/Wasm; wraps negatives to `usize::MAX` (`AUD-3`) | `usize::try_from(wire_u64)?` |
| `offset + len > buf.len()` | `offset + len` wraps in `--release`! (`LIM-3`) | `offset.checked_add(len).is_some_and(\|end\| end <= buf.len())` |

### C. Concurrency & Async Cancellation (`Blocker` / `High`)

| Anti-Pattern in Diff | Failure / Deadlock Mechanism | Required Rust 2024 Fix |
| :--- | :--- | :--- |
| `let g = std_mutex.lock().unwrap(); do_io().await;` | Stalls executor worker & deadlocks same-thread tasks (`CON-3`) | Scope `{ let g = ...; clone/extract }`, drop `g` *before* `.await` |
| `select! { _ = tx.send(msg) => .., _ = timeout => .. }` | Timeout drops `send` future; `msg` lost or `read_exact` half-consumed (`CON-4`) | `let permit = timeout(..., tx.reserve()).await??; permit.send(msg);` |
| `mpsc::unbounded_channel()` / `std::sync::mpsc::channel()` | Slow consumer causes unbounded RAM growth → OOM (`CON-5`) | Bounded `channel(cap)` / `sync_channel(cap)` with explicit backpressure |
| `AtomicBool` `Relaxed` flag publishing non-atomic struct | Weak-memory data race on ARM/POWER (`CON-7`) | `Release` on store paired with `Acquire` on load |

### D. Security, I/O & Crypto (`Blocker` / `High`)

| Anti-Pattern in Diff | Exploit Mechanism | Required Rust 2024 Fix |
| :--- | :--- | :--- |
| `sandbox_dir.join(user_filename)` | `"/etc/passwd"` or `"../.."` escapes `sandbox_dir` (`SVC-9`) | Validate `Component::Normal`-only segments or use `cap_std::fs::Dir` (`>= 4.0.3`) |
| `#[derive(Debug)] struct Creds { api_key: String }` | Leaks credentials to `tracing` / crash logs (`AUD-7`) | Wrap in `secrecy::SecretString` + custom redacted `Debug` (`zeroize` on drop) |
| `computed_mac == wire_mac` on byte slices | Variable-time early-exit leaks MAC byte-by-byte (`AUD-8`) | `hmac::Mac::verify_slice` or `subtle::ConstantTimeEq::ct_eq` |
| `BufWriter::new(file)` dropped without `.flush()?` | `Drop` silently discards final write I/O failure | Explicit `writer.flush()?` + `file.sync_all()?` + atomic `fs::rename` |

### E. Zero-Dread Documentation & Reviewability (`Medium`)

| Anti-Pattern in Diff | Why It Causes Reviewer Dread | Required Rust 2024 Fix |
| :--- | :--- | :--- |
| Complex lifetime `'a` / borrow-split struct with zero comments | Reviewer must reverse-engineer borrow-checker error that forced the split | Add `//!` module story + `// WHY:` explaining the disjoint borrow / lifetime tie |
| `pub fn` / `pub async fn` missing `# Errors` or `# Cancel Safety` | Callers guess failure variants and `select!` safety | Add `# Errors`, `# Panics`, `# Safety` (`unsafe fn`), and `# Cancel Safety` |
| Struct with FFI/arena fields lacking drop-order note | Reordering fields later causes UAF (Rust drops top-to-bottom!) | Add `// INVARIANT:` and `// WHY: Drop order:` directly above dependent fields |

### F. Cargo, Build Scripts & Edition 2024 Hygiene (`Medium` / `Low`)

| Anti-Pattern in Diff | Downstream Breakage | Required Rust 2024 Fix |
| :--- | :--- | :--- |
| `#![deny(warnings)]` in `src/lib.rs` | Breaks consumers on newer `rustc` releases | Remove attribute; set `CARGO_BUILD_WARNINGS=deny` (`1.97`) in CI |
| `#[cfg(target_os = "windows")]` inside `build.rs` | Checks *build host* OS, breaking cross-compilation | Check `std::env::var("CARGO_CFG_TARGET_OS")` at runtime |
| Virtual `[workspace]` without `resolver = "3"` | Uses legacy feature/MSRV resolution | Set `resolver = "3"` explicitly under `[workspace]` |
| `#[allow(clippy::...)]` without reason | Stale suppressions linger forever | `#[expect(clippy::..., reason = "...")]` |

---

## 3. Standard PR Review Finding Template

```markdown
### [Severity: Blocker | High | Medium | Low] <Short Title> — `<file>:<line>`
- **Hazard:** <1-2 sentences explaining the exact UB, panic, cancel-loss, deadlock, or SemVer failure>
- **Minimal Fix:**
  ```rust
  // Replacement Rust 2024 snippet
  ```
```
