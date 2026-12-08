# Edition 2024 `extern "C"` Hourglass ABIs, Panic Firewalls, `cxx` & `bindgen`

Distilled from **The Rust Edition Guide (`unsafe-extern`, `unsafe-attributes`)**, **Comprehensive Rust (`chromium/interoperability-with-cpp`, `android/interoperability`)**, and **`RELEASES.md` (`1.86`, `1.88`, `1.98`, `1.99`, `1.100`)**.

## 1. Sound Opaque-Handle Hourglass C ABI (`Box::into_raw` + `catch_unwind`)

Follow five ironclad rules at every `extern "C"` boundary:
1. **Opaque handles over exposed Rust fields:** Export an empty/private Rust struct via `*mut EngineHandle` (`Box::into_raw` / `Box::from_raw`); **never** free a `Box`/`Vec`/`CString` on the C side with `free()` (always export a matching `engine_destroy` function!).
2. **Null-check every pointer & reject zero-length null slice UB:** `core::slice::from_raw_parts(ptr, 0)` is **still UB if `ptr` is null or unaligned**! Map `(null, 0)` to `&[]` explicitly before calling `from_raw_parts`.
3. **Accept raw integers for C enums:** Never put `#[repr(C)] enum Mode` in an incoming `extern "C"` parameter—if C passes `99`, Rust triggers immediate invalid-discriminant UB before your `match` even runs! Accept `u32` / `c_int` and convert via `TryFrom`.
4. **Wrap every body in `catch_unwind`:** Unwinding out of `extern "C"` aborts/corrupts C callers.
5. **Edition 2024 attributes:** Use `#[unsafe(no_mangle)]` and `unsafe extern "C" {}`.

```rust
//! Complete Edition 2024 opaque-handle C ABI with null-safe slices and a `catch_unwind` firewall.

use core::ffi::c_int;
use std::panic::{self, AssertUnwindSafe};

/// Opaque Rust state exposed to C callers strictly behind `*mut AccumulatorHandle`.
pub struct AccumulatorHandle {
    total: u64,
}

/// Status codes returned across the C ABI (`0` = OK, `< 0` = typed failure or trapped panic).
pub const FFI_OK: c_int = 0;
/// Null pointer or invalid argument error code.
pub const FFI_ERR_INVALID_ARG: c_int = -1;
/// Arithmetic overflow error code.
pub const FFI_ERR_OVERFLOW: c_int = -2;
/// Trapped Rust panic error code (prevents UB across `extern "C"`).
pub const FFI_ERR_PANIC: c_int = -100;

/// Allocates a new [`AccumulatorHandle`], writing it into `*out_handle`.
///
/// # Safety
///
/// `out_handle` must be a non-null, aligned pointer writable for one `*mut AccumulatorHandle`.
// SAFETY: Symbol prefix `rskills_acc_` avoids global C linker namespace collisions.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rskills_acc_create(out_handle: *mut *mut AccumulatorHandle) -> c_int {
    if out_handle.is_null() {
        return FFI_ERR_INVALID_ARG;
    }
    match panic::catch_unwind(|| Box::into_raw(Box::new(AccumulatorHandle { total: 0 }))) {
        Ok(raw) => {
            // SAFETY: Caller guarantees `out_handle` is non-null, aligned, and valid for writes.
            unsafe {
                out_handle.write(raw);
            }
            FFI_OK
        }
        Err(_) => FFI_ERR_PANIC,
    }
}

/// Adds `len` bytes from `data_ptr` into `handle`, writing the updated sum to `*out_total`.
///
/// Safely handles `(NULL, 0)` C empty-buffer conventions without triggering `slice::from_raw_parts` UB!
///
/// # Safety
///
/// - `handle` must be a live pointer returned by [`rskills_acc_create()`] with no concurrent alias.
/// - If `len > 0`, `data_ptr` must be non-null and valid for reads of `len` initialized bytes.
/// - `out_total` must be non-null, aligned, and writable for one `u64`.
///
/// # Examples
///
/// ```
/// use core::ptr;
/// # use tier3_unsafe_ffi::{
/// #     AccumulatorHandle, FFI_OK, rskills_acc_add_bytes, rskills_acc_create, rskills_acc_destroy,
/// # };
/// let mut handle: *mut AccumulatorHandle = ptr::null_mut();
/// // SAFETY: Passing valid stack out-pointers and destroying `handle` once at teardown.
/// unsafe {
///     assert_eq!(rskills_acc_create(&raw mut handle), FFI_OK);
///     let mut sum = 0_u64;
///     assert_eq!(rskills_acc_add_bytes(handle, ptr::null(), 0, &raw mut sum), FFI_OK); // (NULL, 0) safe!
///     assert_eq!(rskills_acc_add_bytes(handle, [10_u8, 20].as_ptr(), 2, &raw mut sum), FFI_OK);
///     assert_eq!(sum, 30);
///     rskills_acc_destroy(handle);
/// }
/// ```
// SAFETY: Symbol prefix `rskills_acc_` avoids global C linker namespace collisions.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rskills_acc_add_bytes(
    handle: *mut AccumulatorHandle,
    data_ptr: *const u8,
    len: usize,
    out_total: *mut u64,
) -> c_int {
    if handle.is_null() || out_total.is_null() || (len > 0 && data_ptr.is_null()) {
        return FFI_ERR_INVALID_ARG;
    }

    let outcome = panic::catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: Checked `handle` non-null and caller guarantees exclusive validity.
        let acc = unsafe { &mut *handle };
        let bytes: &[u8] = if len == 0 {
            &[]
        } else {
            // SAFETY: Checked `len > 0 && !data_ptr.is_null()`, `u8` has alignment 1, and caller guarantees `len` readable bytes.
            unsafe { core::slice::from_raw_parts(data_ptr, len) }
        };

        let delta: u64 = bytes.iter().copied().map(u64::from).sum();
        let Some(next) = acc.total.checked_add(delta) else {
            return FFI_ERR_OVERFLOW;
        };
        acc.total = next;
        // SAFETY: Checked `out_total` non-null and caller guarantees writable `u64` slot.
        unsafe {
            out_total.write(next);
        }
        FFI_OK
    }));

    outcome.unwrap_or(FFI_ERR_PANIC)
}

/// Frees an [`AccumulatorHandle`] allocated by [`rskills_acc_create()`] (no-op if `handle` is null).
///
/// # Safety
///
/// `handle` must either be null or a live pointer returned by [`rskills_acc_create()`] not yet freed.
// SAFETY: Symbol prefix `rskills_acc_` avoids global C linker namespace collisions.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn rskills_acc_destroy(handle: *mut AccumulatorHandle) {
    if !handle.is_null() {
        drop(panic::catch_unwind(AssertUnwindSafe(|| {
            // SAFETY: Caller guarantees `handle` came from `Box::into_raw` in `rskills_acc_create` and is freed once.
            let _owned = unsafe { Box::from_raw(handle) };
        })));
    }
}
```

---

## 2. C++ Interop (`cxx`) vs. C Header Generation (`bindgen` / `cbindgen`)

| Interop Scenario | Canonical Tool | Mandatory Soundness & Build Rules (`comprehensive-rust`) |
| :--- | :---: | :--- |
| **Bidirectional C++ ↔ Rust leaf modules** | **`cxx` (`#[cxx::bridge]`)** | Both sides compile against generated headers, eliminating ABI drift and empty-slice `nullptr` bugs (`&[T]` ↔ `rust::Slice<const T>`, `Box<R>` ↔ `rust::Box<R>`, `UniquePtr<C>`). **Exception trap:** `cxx` maps Rust `Result<T, E>` to C++ `try`/`catch` exceptions—if C++ builds with **`-fno-exceptions`**, return an error code/enum + `&mut UniquePtr<T>` out-parameter instead! |
| **Calling existing C headers from Rust** | **`bindgen`** | Scope strictly with `.allowlist_function(...)` / `.allowlist_type(...)`, set **`.default_enum_style(EnumVariation::NewType { is_bitfield: false, is_global: false })`** so unknown C integers never cause Rust enum UB, and keep generated `Layout` size/offset tests enabled! |
| **Exposing a Rust Hourglass C library to C / `.NET` / Python / Swift** | **`cbindgen`** (or manual C header) | Export opaque handle pointers, `#[repr(C)]` POD value structs, explicit error codes, and `catch_unwind` firewalls (as in Section 1). |
| **Cycle counters / syscalls / boot stubs (`1.88–1.100`)** | **`core::arch::asm!` & `#[unsafe(naked)]`** | Keep `asm!` blocks minimal (`options(nostack, nomem, preserves_flags)` only when proven!); inside `#[unsafe(naked)] extern "C" fn` (`1.88`, C-variadic naked `1.99`), the body must consist of a single `core::arch::naked_asm!(...)` block with zero Rust prologue/epilogue assumptions. |
