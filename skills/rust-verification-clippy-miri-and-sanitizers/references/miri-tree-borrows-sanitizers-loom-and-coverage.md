# Miri (Stacked & Tree Borrows), FFI Sanitizers, `loom` & `-C instrument-coverage`

Distilled from **Miri Official Guide (`src/tools/miri/README.md`)**, **Awesome Rust Security Guide (`TOOL-1`–`TOOL-6`, `SUP-6`)**, and **`rustc` Coverage & Sanitizer Docs**.

## 1. Which Dynamic / Symbolic Tool Catches Which Rust Bug?

| Bug Class | Primary Oracle | Blind Spots (Pair With) |
| :--- | :--- | :--- |
| **`unsafe` UB: aliasing, UAF, OOB, uninit reads, invalid discriminant, memory leaks** | **Miri (`cargo +nightly miri test`)** | Cannot execute external C/C++ FFI or real OS sockets → pair with **ASan** |
| **Strict Provenance & incidental alignment luck** | **`MIRIFLAGS="-Zmiri-strict-provenance -Zmiri-symbolic-alignment-check"`** | Only inspects executed test inputs → pair with **`proptest` / `cargo-fuzz`** |
| **Stacked vs. Tree Borrows aliasing edge cases** | **Default Miri** (Stacked) + **`-Zmiri-tree-borrows -Zmiri-tree-borrows-implicit-writes`** | Tree Borrows is more permissive than final Rust spec may be—aim to pass **both**! |
| **Big-endian wire/bitfield bugs on little-endian laptops** | **`cargo +nightly miri test --target s390x-unknown-linux-gnu`** | Zero hardware required—Miri cross-interprets big-endian memory layouts natively! |
| **Atomic memory-ordering & lock-free concurrency races** | **Miri (`-Zmiri-many-seeds=0..16`)** + **`loom`** (exhaustive) + **TSan** | Miri explores random schedules; `loom` explores all C11 weak-memory schedules of bounded size |
| **C / C++ FFI boundary buffer overflows, double-free, data races** | **LLVM Sanitizers (`-Zsanitizer=address`, `-Zsanitizer=thread`)** | Uninstrumented prebuilt C `.so`s need sanitizer-compiled C deps too |

---

## 2. Production Miri Workflows & Critical CI Secret Hygiene

```sh
# 1. Strict Provenance + Symbolic Alignment + Stacked Borrows (default) + Leak detection:
MIRIFLAGS="-Zmiri-strict-provenance -Zmiri-symbolic-alignment-check" \
  cargo +nightly miri test

# 2. Tree Borrows + Implicit `&mut` writes + 16 randomized thread/weak-memory seeds:
MIRIFLAGS="-Zmiri-tree-borrows -Zmiri-tree-borrows-implicit-writes -Zmiri-many-seeds=0..16" \
  cargo +nightly miri test

# 3. Cross-interpret big-endian layout & byte-swap correctness on x86_64/ARM hosts:
MIRIFLAGS="-Zmiri-strict-provenance" \
  cargo +nightly miri test --target s390x-unknown-linux-gnu

# 4. Randomize unspecified `#[repr(Rust)]` field ordering to catch illegal layout assumptions:
RUSTFLAGS="-Zrandomize-layout" MIRIFLAGS="-Zmiri-strict-provenance" \
  cargo +nightly miri test
```

### Three Essential Miri Rules

1. **Gate OS-only / Tokio epoll tests cleanly:** Miri isolates from host networking; annotate socket/epoll integration tests with `#[cfg_attr(miri, ignore)]` while keeping pure state-machine, allocator, and `unsafe` data-structure tests running under Miri!
2. **Backtraces under isolation:** Miri strips host environment variables by default, so `RUST_BACKTRACE=1 cargo miri test` is ignored! Pass `MIRIFLAGS="-Zmiri-backtrace=full"` (or `-Zmiri-env-set=RUST_BACKTRACE=1`, without disabling isolation unless host FS access is actually needed).
3. **CI Security Warning (`2026-09-21` Miri Cache Disclosure):** **Never** run Miri in a CI job holding cloud/publish secrets that saves `target/` to a shared PR cache—Miri build artifacts can record environment state into `target/`! Run Miri in a credential-free `permissions: { contents: read }` job.

---

## 3. Native FFI Sanitizers (`ASan` / `TSan`), `loom` Atomics & LLVM Source Coverage

### Native Sanitizers for FFI & Multithreaded Binaries (`nightly` `-Zsanitizer`)

```sh
# AddressSanitizer + LeakSanitizer across Rust <-> C/C++ FFI (`HOST=$(rustc -vV | sed -n 's/^host: //p')`):
HOST=$(rustc -vV | sed -n 's/^host: //p')
RUSTFLAGS="-Zsanitizer=address -Cforce-frame-pointers=yes" \
RUSTDOCFLAGS="-Zsanitizer=address" \
  cargo +nightly test --target "$HOST" --all-features

# ThreadSanitizer (requires rebuilding std with `-Zbuild-std` so std sync primitives are instrumented):
RUSTFLAGS="-Zsanitizer=thread" \
RUSTDOCFLAGS="-Zsanitizer=thread" \
  cargo +nightly test -Zbuild-std --target "$HOST" --all-features
```

### Dual `std::sync::atomic` / `loom` Conditional Module Pattern

To exhaustively model-check lock-free queues without paying runtime cost in production, swap `core::sync::atomic` and `loom::sync::atomic` behind `#[cfg(loom)]` (declaring `check-cfg = ['cfg(loom)']` in `Cargo.toml`):

```rust
// Inside `src/sync_primitives.rs`:
#[cfg(loom)]
pub(crate) use loom::sync::atomic::{AtomicUsize, Ordering};

#[cfg(not(loom))]
pub(crate) use core::sync::atomic::{AtomicUsize, Ordering};

// Run exhaustive schedule exploration with:
// RUSTFLAGS="--cfg loom" cargo test --test loom_spsc --release
```

### Deterministic LLVM Source-Based Coverage (`-C instrument-coverage`, Stable Rust)

```sh
# 1. Clean prior profraw files and run tests + doctests with stable LLVM source instrumentation:
rm -rf target/llvm-cov-prof && mkdir -p target/llvm-cov-prof
LLVM_PROFILE_FILE="target/llvm-cov-prof/rust-%p-%m.profraw" \
RUSTFLAGS="-C instrument-coverage" \
RUSTDOCFLAGS="-C instrument-coverage -Z unstable-options --persist-doctests target/llvm-cov-prof/doctests" \
  cargo test --workspace --lib --bins --tests

# (Without nightly doctest persistence, omit RUSTDOCFLAGS and run standard stable `cargo test`!)
# Or use `cargo-llvm-cov` wrapper (`cargo llvm-cov --workspace --all-features --fail-under-lines 85`).
```
