# `const fn` Algorithms, Inline `const { ... }` Guards & `.rodata` Lookup Tables

Distilled from **The Rust Reference (`const_eval`, `items/constant-items`, `items/static-items`)** and **`RELEASES.md` (`1.88`, `1.93`, `1.94`, `1.95`)**.

## 1. `const` vs. `static` vs. `const { ... }` Semantics Matrix

| Construct | Binary Storage & Address | Interior Mutability (`Atomic*`/`Cell`)? | Best Use Case |
| :--- | :--- | :--- | :--- |
| **`const X: T = ...;`** | Inlined at each use site (may duplicate large arrays if referenced by value!) | **FORBIDDEN** (`1.93` `const_item_interior_mutations` warns: mutates a dead temporary copy!) | Scalar constants, small thresholds, ZST config tokens |
| **`static TABLE: [u32; 256] = build();`** | **Single `.rodata` symbol** with stable `&'static` address, zero startup cost! | Allowed *only* via `Sync` types (`Atomic*`, `Mutex`, `LazyLock`) | Precomputed CRC/crypto/DSP lookup tables baked at compile time |
| **`const fn compute(...) -> T`** | Runs at compile time inside `const`/`static`/`const {}`, *or* at runtime when called normally | Local `Cell` allowed inside `const fn` body (`1.88` const `Cell::get`/`set`/`replace`!) | Pure parsers, bitmask/table generators, validated newtype constructors |
| **`const { expr }`** | Forced compile-time evaluation per monomorphized generic instantiation | No | `const { assert!(align_of::<T>() <= 64); }` zero-overhead type invariants |

---

## 2. Baking a Zero-Startup-Cost `.rodata` CRC-32 Table via `const fn`

Because `for` loops over iterators are not yet `const` in stable Rust `1.100`, write compile-time loops with **`while`** and index bounds—producing a 1 KiB `.rodata` table with **zero `LazyLock` branch and zero startup CPU cycles**:

```rust
//! Zero-startup `.rodata` CRC-32 table via `const fn` and generic `const { assert! }` guards.

/// Precomputed IEEE 802.3 CRC-32 table placed in `.rodata` (`static`, never duplicated per call site).
pub static CRC32_IEEE_TABLE: [u32; 256] = generate_crc32_table(0xEDB8_8320);

const fn generate_crc32_table(reflected_poly: u32) -> [u32; 256] {
    let mut table = [0_u32; 256];
    let mut byte = 0_usize;
    while byte < 256 {
        let mut crc = byte as u32;
        let mut bit = 0;
        while bit < 8 {
            // Branchless reflected polynomial step:
            let mask = (crc & 1).wrapping_neg();
            crc = (crc >> 1) ^ (reflected_poly & mask);
            bit += 1;
        }
        table[byte] = crc;
        byte += 1;
    }
    table
}

// Compile-time sanity check (`const _:` without `pub` per Rust 1.94 `unused_visibilities`):
const _: () = assert!(CRC32_IEEE_TABLE[1] == 0x7707_3096);

/// Computes IEEE CRC-32 in `const` or runtime contexts using [`CRC32_IEEE_TABLE`].
///
/// # Examples
///
/// ```
/// # use tier3_macros_const::crc32_ieee;
/// // Verified both at compile time (`const {}`) and runtime (`8` ASCII bytes `"123456789"`):
/// const CHECK: u32 = crc32_ieee(b"123456789");
/// assert_eq!(CHECK, 0xCBF4_3926);
/// assert_eq!(crc32_ieee(b"123456789"), 0xCBF4_3926);
/// ```
#[must_use]
pub const fn crc32_ieee(bytes: &[u8]) -> u32 {
    let mut crc = 0xFFFF_FFFF_u32;
    let mut i = 0;
    while i < bytes.len() {
        let idx = ((crc as u8) ^ bytes[i]) as usize;
        crc = (crc >> 8) ^ CRC32_IEEE_TABLE[idx];
        i += 1;
    }
    !crc
}
```

---

## 3. Monomorphization-Time Layout & Alignment Proofs (`const { assert!(...) }`)

Placing `assert!(size_of::<T>() <= 64)` at runtime still emits error strings or relies on optimizer dead-code elimination. Wrapping it in **`const { assert!(...); }`** turns invalid generic instantiations into **hard compile-time errors** during monomorphization!

```rust
/// Copies `val` into a fixed 64-byte inline cache-line slot, rejecting oversized `T` at compile time.
///
/// # Examples
///
/// ```
/// # use tier3_macros_const::pack_small_pod;
/// let slot = pack_small_pod(0x1122_3344_u32);
/// assert_eq!(&slot[..4], &0x1122_3344_u32.to_ne_bytes());
/// ```
#[must_use]
pub fn pack_small_pod<T: Copy>(val: T) -> [u8; 64] {
    // WHY: Fails compilation if anyone calls `pack_small_pod::<[u8; 128]>(...)`!
    const {
        assert!(
            core::mem::size_of::<T>() <= 64,
            "T exceeds 64-byte inline cache-line slot"
        );
    }
    let mut out = [0_u8; 64];
    let size = core::mem::size_of::<T>();
    if size > 0 {
        // SAFETY: `val` is `Copy` and initialized for `size <= 64` bytes, `out` is 64 initialized
        // bytes, `u8` has alignment 1, and `val` / `out` are disjoint stack allocations.
        unsafe {
            core::ptr::copy_nonoverlapping((&raw const val).cast::<u8>(), out.as_mut_ptr(), size);
        }
    }
    out
}
```
