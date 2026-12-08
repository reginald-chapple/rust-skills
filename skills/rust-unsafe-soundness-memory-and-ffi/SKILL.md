---
name: rust-unsafe-soundness-memory-and-ffi
description: >-
  Guides sound unsafe Rust 2024, Strict Provenance, Stacked/Tree Borrows,
  uninitialized memory, #[repr] layout, C ABI panic firewalls, inline assembly,
  and C++ (cxx/bindgen) interop: module-wide safety invariants, 1-op-per-block
  // SAFETY: proofs, &raw const/&raw mut on packed/union/aliased memory,
  NonNull, ptr::map_addr provenance tagging, MaybeUninit + DropGuard unwind
  cleanup, #[repr(C/transparent)], Edition 2024 unsafe extern "C" and
  #[unsafe(no_mangle)], FFI catch_unwind firewalls, 1.88-1.100 #[unsafe(naked)]
  / C-variadics / extern "custom", and cxx (-fno-exceptions) + bindgen rules.
  Use when writing or auditing unsafe Rust, raw pointers, C/C++ FFI, or asm!.
---

# Rust `unsafe` Soundness, Memory Model, Provenance & C / C++ FFI

Low-level memory soundness, pointer provenance, ABI layout, and C/C++ FFI boundaries distilled from **The Rustonomicon**, **The Rust Reference (`behavior-considered-undefined`, `abi`, `inline-assembly`)**, **Miri (`Stacked`/`Tree Borrows`)**, **Comprehensive Rust (`chromium`/`android` `cxx` & `bindgen`)**, and **`RELEASES.md` (`1.84`–`1.100.1`)**.

> **Scope Distinction:** Use **`rust-unsafe-soundness-memory-and-ffi`** for `unsafe` soundness proofs, raw pointers, Strict Provenance, `MaybeUninit`/`ManuallyDrop`, `#[repr]`, C/C++ FFI (`cxx`/`bindgen`), and `asm!`. Use **`rust-ownership-borrowing-lifetimes-and-pin`** for safe borrow splitting and `Pin` projections, **`rust-no-std-and-embedded`** for bare-metal `volatile` MMIO and ISRs, and **`rust-verification-clippy-miri-and-sanitizers`** for Miri/ASan CI gates.

## Core `unsafe` Soundness & FFI Rules

### 1. Module-Scoped Invariants & Single-Op `// SAFETY:` Proofs
- **The privacy boundary is the true `unsafe` boundary:** Keep fields relied upon by `unsafe` code private (`// INVARIANT:`), audit every *safe* method in that module that mutates those fields, and deny `unsafe_op_in_unsafe_fn`, `clippy::undocumented_unsafe_blocks`, and `clippy::multiple_unsafe_ops_per_block`.
- **Preconditions vs. Proofs:** Put `# Safety` exclusively on `unsafe fn` / `unsafe trait` (telling callers what *they* must uphold), and place `// SAFETY:` directly above each single-operation `unsafe { ... }` block (proving how local invariants satisfy the callee's `# Safety` list).

### 2. `&raw const` / `&raw mut`, `NonNull<T>`, Strict Provenance & Aliasing
- **Never form transient references to unaligned, packed, uninitialized, or aliased places:** Use **`&raw const place` / `&raw mut place`** (`1.84` safe on `*ptr`, `1.92` safe on `union` fields; `1.89` `dangerous_implicit_autorefs` denies accidental `(*raw_ptr).field` autorefs) and `ptr::read_unaligned` / `write_unaligned`. Use `NonNull<T>` (`NonNull::dangling()` for ZSTs, never null!) for covariant non-null storage.
- **Strict Provenance (`integer_to_ptr_transmutes`):** Never cast `addr as *mut T`! Tag or align pointers via **`ptr.map_addr(|a| ...)` / `ptr.with_addr(a)`**, reserving `expose_provenance` / `with_exposed_provenance_mut` strictly for C APIs that erase pointers into `uintptr_t`.
- **Stacked & Tree Borrows:** Materializing `&mut T` asserts exclusive access over `T` (invalidating sibling pointers in Miri!). Keep raw-pointer graphs in `*mut T` / `NonNull<T>` until the instant a leaf borrow is needed.

### 3. `MaybeUninit<T>`, `ManuallyDrop<T>` & `#[repr(*)]` Layout Hygiene
- **Zero `uninit().assume_init()`:** Initialize `MaybeUninit<T>` buffers via `.write(val)` or `ptr::copy_nonoverlapping`, guarding partially initialized arrays with a `DropGuard` so unwinding mid-loop drops already-initialized prefix elements without leaking or dropping uninit slots!
- **Explicit FFI layouts:** Rust `#[repr(Rust)]` layout is unspecified! Mandate `#[repr(C)]` for FFI structs (`1.100` lints repeated `#[repr]` and `aligned_fields_in_packed`) and `#[repr(transparent)]` for single-field ABI wrappers. **Never accept a Rust `enum` directly from C inputs**—an out-of-range C integer bit-pattern causes instant discriminant UB! Accept `u32`/`c_int` across `extern "C"` and validate via `TryFrom`.

### 4. Edition 2024 `unsafe extern "C"`, Panic Firewalls, C-Variadics & `asm!`
- **Edition 2024 FFI syntax:** Write `unsafe extern "C" { ... }` on foreign blocks (`missing_abi` warns on bare `extern`; omit `-> ()` rather than returning `c_void` per `1.98` `c_void_returns`) and `#[unsafe(no_mangle)] pub unsafe extern "C" fn ...` on exported symbols.
- **Mandatory FFI panic firewall:** Unwinding out of `extern "C"` into C/C++ is fatal/UB! Wrap every fallible Rust FFI entrypoint body in `std::panic::catch_unwind`, translating panics and `Err`s into C integer error codes or null pointers (use `"C-unwind"` only when cross-language unwinding is intentionally engineered).
- **Naked & variadic FFI (`1.88–1.100`):** Use `#[unsafe(naked)]` + `core::arch::naked_asm!` (`1.88`), Rust-defined C-variadics (`1.99`), and `extern "custom"` (`1.100`) only for low-level ABI thunks.

### 5. C++ (`cxx`) & C Header (`bindgen`) Interop Discipline
- **Prefer `#[cxx::bridge]` for C++:** Generates compile-time ABI-checked thunks for shared POD structs, opaque types, `UniquePtr<T>`, `CxxString`, and `&[T]` slices (handling empty-slice non-null Rust pointer invariants automatically!). **Crucial `-fno-exceptions` rule:** `cxx` maps Rust `Result<T, E>` to **C++ exceptions**—in `-fno-exceptions` C++ builds (Chromium, embedded, game engines), pass status codes + `&mut UniquePtr<T>` out-parameters instead!
- **`bindgen` safety:** Always pass `--allowlist-function`/`--allowlist-type` and `--default-enum-style newtype` (or `rust_non_exhaustive` only on trusted outputs) so unknown C enum values cannot trigger Rust UB.

## `unsafe` & FFI Verification Commands

```sh
# Enforce single-op documented unsafe blocks, provenance/autoref lints, and Miri Tree Borrows
cargo clippy --all-targets --all-features -- \
  -D warnings -D unsafe_op_in_unsafe_fn -D clippy::undocumented_unsafe_blocks \
  -D clippy::multiple_unsafe_ops_per_block -D clippy::transmute_ptr_to_ptr \
  -D integer_to_ptr_transmutes -D dangerous_implicit_autorefs
```

## References
- [Strict Provenance, `&raw` Borrows, `MaybeUninit` Unwind Safety & `#[repr]`](./references/strict-provenance-raw-borrows-maybeuninit-and-repr.md) — `ptr::map_addr` provenance tagging, `&raw const` on packed/union fields (`1.92`), unwind-safe fallible `[MaybeUninit<T>; N]` initialization, and FFI enum/layout traps.
- [Edition 2024 `extern "C"` Hourglass ABIs, Panic Firewalls, `cxx` & `bindgen`](./references/c-abi-firewalls-cxx-cpp-interop-and-inline-asm.md) — Complete `Box::into_raw`/`from_raw` opaque-handle C ABI with `catch_unwind` firewall, `cxx` `-fno-exceptions` C++ bridge rules, `bindgen` config, and `asm!`/`#[unsafe(naked)]`.
