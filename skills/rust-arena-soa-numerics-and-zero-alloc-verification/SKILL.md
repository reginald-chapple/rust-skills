---
name: rust-arena-soa-numerics-and-zero-alloc-verification
description: >-
  Guides zero-allocation, `#![forbid(unsafe_code)]` Rust 2024 numerical engine substrates
  for mathematical planning and solver kernels: 3-tier compile-time arena lifetimes
  (`PermArena` `'plan`, `EpochArena` `'epoch` `&mut self` reset borrow-isolation,
  reborrowable `ScratchArena<'_>` + `faer::dyn_stack::MemStack`), 64-byte aligned
  `AlignedChunk` + `bytemuck::{Pod, Zeroable}` UB-free slice materialization, 64-byte
  padded `MatrixSoAView`/`MatrixSoAViewMut` bridging `faer::MatRef`/`MatMut` and `pulp`
  SIMD with safe `noalias`, arena `FlatMap<'a, K, V>`, `&mut dyn Trait` 16-byte callbacks,
  panic-free `PlanResult<T>`, RFC 3514 IEEE 754 `f64` / `const fn` float discipline, and
  CI zero-alloc verification (`nice-assert-no-alloc`, `dhat`, `proptest`, `approx`,
  `criterion`, `miri`). Use when building zero-heap mathematical solvers, arena-backed
  SoA numerical engines, or verifying strict IEEE 754 and zero-allocation invariants in Rust.
---

# Rust 2024 Arena Lifetimes, 64-Byte SoA Numerics & Zero-Alloc Verification

Distilled from the **Universal Mathematical Planning System Rust 2024 Specification (§§10, 13–14)**, **Rust RFC 3514 (IEEE 754 `f64` semantics)**, **`bytemuck` (`Pod`/`Zeroable`)**, **`faer::dyn_stack::MemStack`**, **`pulp`**, and **`nice-assert-no-alloc` / `dhat`** CI verification discipline.

> **Scope Distinction:** Use **`rust-arena-soa-numerics-and-zero-alloc-verification`** for `#![forbid(unsafe_code)]` 3-tier arena lifetimes, `bytemuck` POD slice materialization, 64-byte padded `MatrixSoAView` + `faer`/`pulp` interop, panic-free `PlanResult<T>`, and zero-heap CI gates. Use **`rust-numerical-and-scientific-computing`** for general CPU HPC (ILP/FMA, PDE stencils, `ndarray`, `rayon`, `PyO3`); **`rust-performance-allocators-and-simd`** for `std::alloc::Allocator` and manual `#[target_feature]` intrinsics; and **`rust-universal-plan-architecture-mpc-and-adaptation`** for top-level `Plan` aggregate orchestration.

## Core Engineering Rules

1. **Segregate Numerical Memory into Three Compile-Time Arena Lifetimes (`'plan` > `'epoch` > `'scratch`):**
   - Pre-allocate fixed-capacity `AlignedChunk` (`#[repr(C, align(64))]`) buffers once at engine initialization so unbudgeted global heap fallback is structurally impossible on hot paths.
   - **`PermArena` (`'plan`)** owns persistent model parameters, `faer` QR/Cholesky factors, `gauss-quad` node-weight tables, 64-bit Sobol direction numbers, `FlatMap` registries, and immutable revision snapshots.
   - **`EpochArena` (`'epoch`)** owns per-evaluation trajectories and scenario matrices; `EpochArena::reset(&mut self)` requires an exclusive `&mut` borrow, making it a **compile-time error** for any `'epoch` view to survive across MPC steps.
   - **`ScratchArena<'_>`** (paired with `faer::dyn_stack::MemStack`) passes shortened-lifetime cursors via `scratch.reborrow()` into nested solvers (e.g., inner L-BFGS-B inside outer dual Brent), reclaiming sub-workspaces in $O(1)$ on scope exit with zero destructors.
2. **Materialize Arena Slices in `#![forbid(unsafe_code)]` via `bytemuck::{Pod, Zeroable}`:**
   - Never cast raw byte buffers with `unsafe` pointer punning or `std::mem::transmute`. Derive `Pod` and `Zeroable` on 64-byte aligned `AlignedChunk([f64; 8])`, zero-fill aligned byte sub-slices (`raw.fill(0)`), and materialize `&mut [T]` via `bytemuck::try_cast_slice_mut`—proving at compile time no padding bytes, no `Drop`, and all-bit-pattern validity.
3. **Pad 2D SoA Row Strides to 8 `f64` Lanes (64 Bytes) for `pulp` SIMD & `faer` Zero-Copy Views:**
   - Index feature $j$ across $K$ candidate options as `data[j * row_stride + i]` where `row_stride % 8 == 0` and `(data.as_ptr() as usize) % 64 == 0`. Every `feature_row(j)` is 64-byte aligned with unit stride across $K$ options, bridges zero-copy to `faer::MatRef::from_row_major_slice`, and inherits LLVM `noalias` automatically from `&mut [f64]` exclusivity.
4. **Propagate Every Numerical & Capacity Failure via `PlanResult<T>`—Never Panic or Use Fast-Math:**
   - Alias `pub type Real = f64;` (RFC 3514 binary64, `const _: () = assert!(size_of::<Real>() == 8);`) with `[profile.release] panic = "abort"`, `lto = "thin"`, `codegen-units = 1`, and **no** fast-math intrinsics.
   - Return `Result<T, PlanError>` (`#[repr(u32)] PlanErrorCode`, `&'static str` context, `diagnostic_value: f64`) on `NaN`/`Inf`, dimension mismatches, rank-deficient QR/Cholesky, or arena exhaustion. Use `&mut dyn Trait` (16-byte fat pointer) instead of `Box<dyn FnMut>` for zero-alloc callbacks and sorted-slice `FlatMap<'a, K, V>` for $O(\log N)$ lookups.
5. **Gate Every Hot Path with Automated Zero-Alloc, Miri, Property, and Relative-Error Tests:**
   - Wrap solver and SoA evaluation hot paths in `nice-assert-no-alloc` / `dhat` `#[global_allocator]` traps asserting **0 heap allocations** and byte-exact `ScratchArena::reborrow` cursor restoration; verify zero UB under `cargo +nightly miri test`, numerical invariants under `proptest` + `approx`, and separate stage latencies under `criterion`.

## Verification & Benchmarking Commands

```sh
cargo clippy --all-targets -- -D warnings
cargo test --workspace --release
cargo +nightly miri test --lib
cargo bench --bench planner_bench
```

## Reference Guides

- **[Three-Tier Arenas, `bytemuck` POD Materialization & 64-Byte `MatrixSoAView`](./references/three-tier-arenas-bytemuck-and-soa-views.md)** — Complete `#![forbid(unsafe_code)]` implementation of `AlignedChunk`, `PlanError`/`PlanResult`, reborrowable `ScratchArena<'a>`, `EpochArena` borrow-isolation, `MatrixSoAView`/`MatrixSoAViewMut` (`faer`/`pulp`), and arena `FlatMap<'a, K, V>`.
- **[Strict IEEE 754 `f64`, Crate Setup Boundaries & Zero-Alloc CI Verification](./references/strict-ieee754-crates-and-zero-alloc-verification.md)** — Setup-vs-hot-path crate matrix (`faer`, `pulp`, `bytemuck`, `errorfunctions`, `libm`, `statrs`, `average`, `basin`, `clarabel`, `oximo`, `microlp`, `pumpkin-solver`, `pare`), `const fn` float rules, `Cargo.toml` release profile, and `nice-assert-no-alloc`/`dhat`/`proptest` acceptance gates.
