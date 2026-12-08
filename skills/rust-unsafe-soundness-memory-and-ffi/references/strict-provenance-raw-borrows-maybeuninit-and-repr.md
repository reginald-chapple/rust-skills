# Strict Provenance, `&raw` Borrows, `MaybeUninit` Unwind Safety & `#[repr]`

Distilled from **The Rustonomicon (`data`, `uninitialized`)**, **`core::ptr`**, **`core::mem::MaybeUninit`**, and **`RELEASES.md` (`1.84`, `1.89`, `1.91`, `1.92`, `1.100`)**.

## 1. Strict Provenance Pointer Tagging (Zero `usize as *mut T` Casts)

Pointers in Rust carry hidden **provenance** (which allocation + borrow tag they are allowed to access) alongside their numeric address. Casting `ptr as usize` and later `(addr & !TAG_MASK) as *const T` (`integer_to_ptr_transmutes`) destroys provenance tracking for LLVM and Miri! Use `map_addr` / `addr`:

```rust
//! Strict Provenance tagged pointers, `&raw const` packed/union access, and unwind-safe `MaybeUninit`.

use core::marker::PhantomData;
use core::mem::{DropGuard, MaybeUninit};
use core::ptr::NonNull;

/// Alignment-tagged non-null reference preserving Strict Provenance across low-bit tag round-trips.
#[derive(Debug)]
pub struct TaggedRef<'a, T> {
    // INVARIANT: `align_of::<T>() >= 2`; bit 0 stores `tag` while bits `1..` hold valid `&'a T` provenance.
    raw: NonNull<u8>,
    _marker: PhantomData<&'a T>,
}

impl<'a, T> TaggedRef<'a, T> {
    /// Packs `reference` and a 1-bit boolean `flag` into a single word without exposing provenance.
    ///
    /// # Examples
    ///
    /// ```
    /// # use tier3_unsafe_ffi::TaggedRef;
    /// let val = 0xABCD_1234_u32;
    /// let tagged = TaggedRef::new(&val, true);
    /// assert!(tagged.flag());
    /// assert_eq!(*tagged.get(), 0xABCD_1234);
    /// ```
    #[must_use]
    pub fn new(reference: &'a T, flag: bool) -> Self {
        const {
            assert!(
                core::mem::align_of::<T>() >= 2,
                "TaggedRef requires align_of::<T>() >= 2 so bit 0 is always free"
            );
        }
        let base = NonNull::from(reference).cast::<u8>();
        // WHY: `map_addr` modifies the address bits while preserving `reference`'s exact provenance!
        let tagged = base.map_addr(|addr| {
            // SAFETY: `align_of::<T>() >= 2` guarantees `addr.get() & 1 == 0`, and `reference` is non-null,
            // so `addr.get() | usize::from(flag)` is guaranteed non-zero.
            unsafe { core::num::NonZeroUsize::new_unchecked(addr.get() | usize::from(flag)) }
        });
        Self {
            raw: tagged,
            _marker: PhantomData,
        }
    }

    /// Reads the low-bit boolean tag using `.addr()` (never exposes provenance).
    #[must_use]
    pub fn flag(&self) -> bool {
        (self.raw.addr().get() & 1) != 0
    }

    /// Strips the low-bit tag via `map_addr` and recovers `&'a T`.
    #[must_use]
    pub fn get(&self) -> &'a T {
        let untagged = self.raw.map_addr(|addr| {
            // SAFETY: Clearing bit 0 restores the original non-null ` &'a T` address (`align >= 2`).
            unsafe { core::num::NonZeroUsize::new_unchecked(addr.get() & !1_usize) }
        });
        // SAFETY: `untagged` has exact provenance and lifetime `'a` of the original `&'a T`.
        unsafe { untagged.cast::<T>().as_ref() }
    }
}
```

---

## 2. Safe `&raw const` / `&raw mut` on Packed Structs & Unions (`1.92`)

Taking `&packed.unaligned_u32` is **instant Undefined Behavior** even if you never dereference that reference! Always project directly to a raw pointer with `&raw const` and call `read_unaligned`:

```rust
/// Wire header packed to 1-byte alignment (no padding inserted between `tag` and `seq`).
#[repr(C, packed)]
#[derive(Clone, Copy)]
pub struct PackedWireHeader {
    /// Single-byte packet tag.
    pub tag: u8,
    /// Unaligned 32-bit big-endian sequence number at byte offset `1`.
    pub seq_be: u32,
}

/// Reads `seq_be` from [`PackedWireHeader`] without ever forming an unaligned `&u32` reference.
///
/// # Examples
///
/// ```
/// # use tier3_unsafe_ffi::{PackedWireHeader, read_packed_seq};
/// let hdr = PackedWireHeader { tag: 0x01, seq_be: 42_u32.to_be() };
/// assert_eq!(read_packed_seq(&hdr), 42);
/// ```
#[must_use]
pub fn read_packed_seq(hdr: &PackedWireHeader) -> u32 {
    // `&raw const hdr.seq_be` computes `*const u32` directly without creating an UB `&u32`!
    let seq_ptr: *const u32 = &raw const hdr.seq_be;
    // SAFETY: `seq_ptr` points within initialized `hdr` (valid for 4 bytes), and `read_unaligned` accepts align 1.
    let raw_be = unsafe { seq_ptr.read_unaligned() };
    u32::from_be(raw_be)
}
```

---

## 3. Unwind- & Error-Safe `[MaybeUninit<T>; N]` Array Initialization

When initializing `[MaybeUninit<T>; N]` fallibly (or with a closure that might panic), returning `Err` or unwinding at index `k` without dropping elements `0..k` **leaks all `k` already-constructed `T` values** (and dropping `0..N` would drop uninitialized memory = **instant UB**!). Pair `MaybeUninit` with `DropGuard`:

```rust
/// Fallibly initializes `[T; N]` element-by-element, dropping `0..initialized` on `Err` or panic!
///
/// # Errors
///
/// Returns the first `Err(e)` produced by `init`, after dropping all previously initialized elements.
///
/// # Examples
///
/// ```
/// use std::rc::Rc;
/// # use tier3_unsafe_ffi::try_init_array;
/// let alive = Rc::new(());
/// let err = try_init_array::<Rc<()>, 4, _>(|i| {
///     if i == 2 { Err("boom at 2") } else { Ok(Rc::clone(&alive)) }
/// });
/// assert_eq!(err, Err("boom at 2"));
/// // Proof that elements 0 and 1 were properly dropped on early error:
/// assert_eq!(Rc::strong_count(&alive), 1);
/// ```
pub fn try_init_array<T, const N: usize, E>(
    mut init: impl FnMut(usize) -> Result<T, E>,
) -> Result<[T; N], E> {
    struct PartialSlots<T, const N: usize> {
        slots: [MaybeUninit<T>; N],
        init_count: usize,
    }

    let partial = PartialSlots {
        slots: [const { MaybeUninit::uninit() }; N],
        init_count: 0,
    };

    // Rollback guard drops ONLY `0..state.init_count` if `init(i)` returns `Err` or panics!
    let mut guard = DropGuard::new(partial, |mut state| {
        for slot in &mut state.slots[..state.init_count] {
            // SAFETY: `state.init_count` tracks the exact prefix `[0..init_count)` written via `slot.write(...)`.
            unsafe {
                slot.assume_init_drop();
            }
        }
    });

    while guard.init_count < N {
        let idx = guard.init_count;
        let val = init(idx)?;
        guard.slots[idx].write(val);
        guard.init_count += 1;
    }

    let completed = DropGuard::dismiss(guard);
    // SAFETY: Loop terminated with `completed.init_count == N`, so every `[MaybeUninit<T>; N]`
    // element is initialized, and `[MaybeUninit<T>; N]` has identical layout to `[T; N]`.
    Ok(unsafe { (&raw const completed.slots).cast::<[T; N]>().read() })
}
```
