# Bounds-Hoisted Auto-Vectorization, `1.86` Safe `#[target_feature]` SIMD & LTO / PGO

Distilled from **`core::arch`**, **`std::arch` (`std_detect`)**, **`rustc` Profile-Guided Optimization Docs**, and **`RELEASES.md` (`1.86`, `1.88`, `1.100`)**.

## 1. Unlocking Deterministic LLVM Auto-Vectorization in Safe Rust

Why naive `for i in 0..n { out[i] = a[i] * gain + b[i]; }` often fails to vectorize: LLVM sees **three independent slice lengths** (`out.len()`, `a.len()`, `b.len()`) and must preserve the exact panic order if `i` goes out of bounds mid-loop! Hoisting a single slice reslice or `as_chunks::<8>()` eliminates every bounds check and unlocks full 128/256-bit SIMD generation:

```rust
//! Bounds-check-free auto-vectorization and `1.86` safe `#[target_feature]` cross-arch SIMD dispatch.

/// Computes `out[i] = a[i].wrapping_mul(scale).wrapping_add(b[i])` with zero in-loop bounds checks.
///
/// # Panics
///
/// Panics upfront before the loop if `a.len() < out.len()` or `b.len() < out.len()`.
///
/// # Examples
///
/// ```
/// # use tier3_perf_simd::saxpy_u32_autovec;
/// let mut out = [0_u32; 8];
/// saxpy_u32_autovec(&mut out, &[1, 2, 3, 4, 5, 6, 7, 8], &[10; 8], 3);
/// assert_eq!(out, [13, 16, 19, 22, 25, 28, 31, 34]);
/// ```
pub fn saxpy_u32_autovec(out: &mut [u32], a: &[u32], b: &[u32], scale: u32) {
    // WHY: Reslicing `a` and `b` to `out.len()` ONCE upfront proves equal lengths to LLVM,
    // eliding all per-iteration bounds checks and emitting clean unrolled SIMD vector instructions!
    let n = out.len();
    let a = &a[..n];
    let b = &b[..n];

    for ((dst, &lhs), &rhs) in out.iter_mut().zip(a).zip(b) {
        *dst = lhs.wrapping_mul(scale).wrapping_add(rhs);
    }
}
```

---

## 2. Multi-Arch SIMD Intrinsics with Rust `1.86` Safe `#[target_feature]` + `std_detect`

In Rust `1.86+`, `#[target_feature(enable = "...")]` can be applied to **safe functions**!
- Inside the `#[target_feature]` function, value-based `core::arch` vector intrinsics (and calls to sibling safe `#[target_feature]` helpers) require **no `unsafe` blocks** (only raw-pointer `load`/`store` intrinsics need `unsafe`).
- External callers without that target feature statically enabled invoke it via a runtime `is_x86_feature_detected!` / `is_aarch64_feature_detected!` check + minimal `unsafe { ... }` dispatch:

```rust
/// Sums absolute byte differences ($\sum |a_i - b_i|$, L1 SAD norm) using AVX2, NEON, or scalar fallback.
///
/// # Panics
///
/// Panics if `a.len() != b.len()`.
///
/// # Examples
///
/// ```
/// # use tier3_perf_simd::{sad_u8, sad_u8_scalar};
/// let a = [10_u8; 40];
/// let b = [25_u8; 40];
/// assert_eq!(sad_u8(&a, &b), 40 * 15);
/// assert_eq!(sad_u8(&a, &b), sad_u8_scalar(&a, &b));
/// ```
#[must_use]
pub fn sad_u8(a: &[u8], b: &[u8]) -> u64 {
    assert_eq!(a.len(), b.len(), "sad_u8 slices must have equal length");

    #[cfg(target_arch = "x86_64")]
    {
        if std::arch::is_x86_feature_detected!("avx2") {
            // SAFETY: Just verified CPU + OS support `"avx2"` via `std_detect`.
            return unsafe { sad_u8_avx2(a, b) };
        }
    }

    #[cfg(target_arch = "aarch64")]
    {
        if std::arch::is_aarch64_feature_detected!("neon") {
            // SAFETY: Just verified CPU supports `"neon"` via `std_detect`.
            return unsafe { sad_u8_neon(a, b) };
        }
    }

    sad_u8_scalar(a, b)
}

/// Portable scalar reference oracle—always keep public/testable to fuzz-check SIMD kernels!
///
/// # Panics
///
/// Panics if `a.len() != b.len()`.
#[must_use]
pub fn sad_u8_scalar(a: &[u8], b: &[u8]) -> u64 {
    assert_eq!(a.len(), b.len());
    a.iter()
        .zip(b)
        .map(|(&x, &y)| u64::from(x.abs_diff(y)))
        .sum()
}

#[cfg(target_arch = "x86_64")]
#[target_feature(enable = "avx2")]
fn sad_u8_avx2(a: &[u8], b: &[u8]) -> u64 {
    use core::arch::x86_64::{_mm256_add_epi64, _mm256_extract_epi64, _mm256_loadu_si256, _mm256_sad_epu8, _mm256_setzero_si256};

    let (a_chunks, a_rem) = a.as_chunks::<32>();
    let (b_chunks, b_rem) = b.as_chunks::<32>();
    let mut acc = _mm256_setzero_si256();

    for (ca, cb) in a_chunks.iter().zip(b_chunks) {
        // SAFETY: `ca` and `cb` are initialized `[u8; 32]` references; `_mm256_loadu_si256` accepts align 1.
        let va = unsafe { _mm256_loadu_si256(ca.as_ptr().cast()) };
        // SAFETY: `cb` is a valid 32-byte array.
        let vb = unsafe { _mm256_loadu_si256(cb.as_ptr().cast()) };
        acc = _mm256_add_epi64(acc, _mm256_sad_epu8(va, vb));
    }

    let lanes = [
        _mm256_extract_epi64::<0>(acc),
        _mm256_extract_epi64::<1>(acc),
        _mm256_extract_epi64::<2>(acc),
        _mm256_extract_epi64::<3>(acc),
    ];
    let simd_sum: u64 = lanes.into_iter().map(|x| u64::try_from(x).unwrap_or(0)).sum();
    simd_sum + sad_u8_scalar(a_rem, b_rem)
}

#[cfg(target_arch = "aarch64")]
#[target_feature(enable = "neon")]
fn sad_u8_neon(a: &[u8], b: &[u8]) -> u64 {
    use core::arch::aarch64::{vabdq_u8, vaddlvq_u8, vld1q_u8};

    let (a_chunks, a_rem) = a.as_chunks::<16>();
    let (b_chunks, b_rem) = b.as_chunks::<16>();
    let mut simd_sum = 0_u64;

    for (ca, cb) in a_chunks.iter().zip(b_chunks) {
        // SAFETY: `ca` is an initialized `[u8; 16]` array; `vld1q_u8` accepts byte alignment.
        let va = unsafe { vld1q_u8(ca.as_ptr()) };
        // SAFETY: `cb` is an initialized `[u8; 16]` array.
        let vb = unsafe { vld1q_u8(cb.as_ptr()) };
        // Notice: `vabdq_u8` & `vaddlvq_u8` require ZERO `unsafe` inside a Rust 1.86 safe `#[target_feature]` fn!
        let diff = vabdq_u8(va, vb);
        simd_sum += u64::from(vaddlvq_u8(diff));
    }

    simd_sum + sad_u8_scalar(a_rem, b_rem)
}
```

---

## 3. Production Release Profile, LTO & PGO (`1.100` `-Cprofile-sample-use`)

```toml
# Cargo.toml — high-throughput production service / CLI release profile
[profile.release]
opt-level = 3
lto = "thin"          # Cross-crate inlining at fraction of "fat" LTO link cost
codegen-units = 1     # Maximizes LLVM intra-crate optimization visibility
strip = "symbols"     # Or keep `"none"` + split debuginfo when running `perf` / Sample PGO
```

```sh
# Option A: Instrumented PGO (deterministic synthetic workload)
RUSTFLAGS="-Cprofile-generate=/tmp/pgo-data" cargo build --release
./target/release/my_service --benchmark-replay
llvm-profdata merge -o /tmp/pgo-data/merged.profdata /tmp/pgo-data
RUSTFLAGS="-Cprofile-use=/tmp/pgo-data/merged.profdata -Cllvm-args=-pgo-warn-missing-function" cargo build --release

# Option B: Sample PGO (Stabilized in Rust 1.100 — zero instrumentation binary needed!)
RUSTFLAGS="-Cprofile-sample-use=./prod-perf.prof" cargo build --release
```
