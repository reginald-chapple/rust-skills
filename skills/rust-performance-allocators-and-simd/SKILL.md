---
name: rust-performance-allocators-and-simd
description: >-
  Guides high-performance Rust 2024 systems engineering, stabilized custom
  allocators (1.100 std::alloc::Allocator), cache-local data layout, branch/icache
  tuning, and SIMD vectorization: heap-churn elimination, BumpArena with
  Vec::with_capacity_in and Box::new_in (1.95 Layout::dangling_ptr),
  GlobalAlloc telemetry, SoA vs AoS and hot/cold struct splitting, DWARF/pdb/gimli
  padding audits, #[inline]/#[cold]/1.88 select_unpredictable/black_box,
  auto-vectorization bounds-check hoisting, 1.86 safe #[target_feature] +
  std_detect (AVX2/NEON), LTO, and 1.100 -Cprofile-sample-use PGO. Use when
  optimizing Rust latency/throughput, writing custom allocators, or vectorizing
  CPU hot loops.
---

# Rust Performance Engineering, `Allocator` (`1.100`) & SIMD

Low-latency memory management, cache-line data layout, vectorization, and whole-program compiler optimization distilled from **`std::alloc::Allocator` (`1.100`)**, **`core::arch` / `std::arch` (`std_detect`)**, **`core::hint`**, **`rustc` Codegen/PGO Guides**, and **`RELEASES.md` (`1.86`–`1.100.1`)**.

> **Scope Distinction:** Use **`rust-performance-allocators-and-simd`** for heap-churn elimination, `std::alloc::Allocator` / `GlobalAlloc` arenas, AoS→SoA & struct padding layout, `#[inline]`/`#[cold]`/`black_box`, `core::arch` SIMD dispatch, and LTO/PGO. Use **`rust-numerical-and-scientific-computing`** for IEEE-754 FMA/ILP accuracy, L1d/L2 matrix loop tiling, `ndarray`, and `rayon`, and **`rust-collections-iterators-and-slices`** for stdlib container selection.

## Core Performance, Allocator & SIMD Rules

### 1. Eliminate Heap Churn & Use Stabilized `std::alloc::Allocator` (`1.100`)
- **Zero-alloc steady state:** Hoist buffers outside loops and `.clear()` between turns. For per-request/per-frame dynamic trees or scratch vectors, allocate into a scoped bump/pool arena implementing **`std::alloc::Allocator` (`1.100`)** via **`Vec::with_capacity_in(cap, &arena)`** and **`Box::new_in(val, &arena)`** (`&A` implements `Allocator` automatically when `A: Allocator`!).
- **ZST & alignment soundness in `Allocator`:** Unlike `GlobalAlloc`, `Allocator::allocate` **must accept zero-sized `Layout`s** (`if layout.size() == 0 { return Ok(NonNull::slice_from_raw_parts(layout.dangling_ptr(), 0)); }` using `1.95` `Layout::dangling_ptr()`). Use `#[global_allocator]` (`mimalloc`/`jemalloc` or an atomic `CountingGlobalAlloc`) for process-wide contention or zero-allocation unit-test gates.

### 2. Data-Oriented Layout: SoA, Hot/Cold Splitting & Padding Audits
- **Lock hot struct sizes:** `#[repr(Rust)]` reorders fields automatically to pack alignment holes, whereas `#[repr(C)]` keeps source order—order `#[repr(C)]` fields largest-alignment-first and enforce cache budgets with `const _: () = assert!(size_of::<HotEntry>() <= 32);`.
- **Split cold metadata & transpose to SoA:** Move rare error strings/debug tags behind `Box<ColdInfo>` or a secondary `Vec` indexed by ID so hot loops scan dense primitives. Transpose `Vec<Particle>` (AoS) into parallel contiguous `Vec<f32>` planes (SoA) so SIMD loads pack 4–8 lanes without gather instructions. Audit binary padding across dependencies via `llvm-dwarfdump` / `gimli` / `pdb` debuginfo.

### 3. Icache Hygiene (`#[inline]`, `#[cold]`), `select_unpredictable` (`1.88`) & `black_box`
- **Restrained inlining:** Generic functions and `#[inline]` cross crate boundaries automatically; plain non-generic functions do *not* unless LTO is enabled. Mark tiny cross-crate accessors `#[inline]`, **never** scatter `#[inline(always)]` without assembly proof, and mark error formatters/slow paths **`#[cold]` + `#[inline(never)]`** so hot loops stay dense in L1i.
- **Branchless hot paths & honest benchmarks:** Replace unpredictable 50/50 data branches with **`core::hint::select_unpredictable(cond, a, b)` (`1.88`)**, and wrap benchmark inputs/outputs in **`core::hint::black_box`** so LLVM cannot elide work.

### 4. Auto-Vectorization First, Then Safe `#[target_feature]` (`1.86`) + `std_detect`
- **Hoist slice bounds before loops:** Assert `assert_eq!(dst.len(), src.len());` (or slice `&src[..n]` / `.as_chunks::<8>()`) **before** entering numeric loops so LLVM proves zero in-loop panic branches and emits clean `vpaddd` / `fmla` SIMD loops automatically!
- **Multi-versioned intrinsics (`1.86` safe `#[target_feature]`):** When auto-vectorization falls short, write arch-specific `core::arch` kernels annotated with `#[target_feature(enable = "avx2")]` (or `"neon"`/`"aes"`) on **safe** functions (`1.86`), dispatch at runtime via `std::arch::is_x86_feature_detected!` / `is_aarch64_feature_detected!`, and always test parity against a portable scalar fallback (`core::simd` remains nightly in `1.100`).

### 5. Whole-Program Codegen: LTO, `codegen-units = 1` & PGO (`1.100` Sample PGO)
- Ship latency-critical binaries with `lto = "thin"` (or `"fat"`), `codegen-units = 1`, and **Profile-Guided Optimization**—either instrumented (`-Cprofile-generate` → `llvm-profdata` → `-Cprofile-use`) or Rust `1.100`'s stabilized **`-Cprofile-sample-use=<profile.prof>`** from low-overhead production `perf` samples.

## Performance & Assembly Verification Commands

```sh
# Inspect release LLVM vectorization remarks and verify zero unexpected allocations/clones
RUSTFLAGS="-C target-cpu=native -C remark=loop-vectorize" cargo build --release
cargo clippy --all-targets --all-features -- -D warnings -W clippy::redundant_clone -W clippy::large_types_passed_by_value
```

## References
- [Stabilized `std::alloc::Allocator` (`1.100`) Arenas, SoA Layout & Branch Hints](./references/allocator-api-arenas-soa-layout-and-branch-hints.md) — Stack/slab `BumpArena` (`Vec::with_capacity_in`, `Box::new_in`, `Layout::dangling_ptr`), SoA + hot/cold splitting, DWARF/`gimli` struct-padding checks, and `#[cold]` + `1.88` `select_unpredictable`.
- [Bounds-Hoisted Auto-Vectorization, `1.86` Safe `#[target_feature]` SIMD & LTO/PGO](./references/autovectorization-safe-target-feature-simd-and-pgo-lto.md) — Auto-vectorizing slice patterns, `x86_64` AVX2 + `aarch64` NEON + scalar runtime dispatch, and `Cargo.toml` release LTO + `1.100` `-Cprofile-sample-use` setup.
