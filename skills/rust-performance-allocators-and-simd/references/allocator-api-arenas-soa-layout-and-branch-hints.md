# Stabilized `std::alloc::Allocator` (`1.100`) Arenas, SoA Layout & Branch Hints

Distilled from **`std::alloc::{Allocator, AllocError, Layout}` (`1.100`)**, **`core::hint` (`1.88`)**, and **Data-Oriented Design Layout Principles**.

## 1. Scoped Bump Arena Implementing `std::alloc::Allocator` (Stabilized in Rust `1.100`)

Rust `1.100` stabilized `std::alloc::Allocator`, `Box::new_in`, and `Vec::new_in` / `Vec::with_capacity_in` (plus `impl<A: Allocator> Allocator for &A`). Notice three mandatory soundness details:
1. **Immovable backing buffer:** Never store an inline `[u8; N]` inside an unpinned movable `Allocator` struct (moving the struct would invalidate pointers handed out to `Vec`!). Back the arena with a heap `Box<[UnsafeCell<u8>]>` so moving/borrowing `&BumpArena` never moves the slab bytes.
2. **Zero-sized `Layout`s (`layout.size() == 0`):** Return `NonNull::slice_from_raw_parts(layout.dangling_ptr(), 0)` (`1.95` `dangling_ptr()`).
3. **Aligned bump math with `checked_*`:** Align upward cleanly without overflow!

```rust
//! Rust `1.100` `std::alloc::Allocator` bump arena, struct-of-arrays hot/cold layout, and `1.88` `select_unpredictable`.

use core::cell::{Cell, UnsafeCell};
use core::hint::{black_box, select_unpredictable};
use core::ptr::NonNull;
use std::alloc::{AllocError, Allocator, Layout};

/// Single-threaded bump arena compatible with standard `Vec<T, &BumpArena>` and `Box<T, &BumpArena>`.
pub struct BumpArena {
    // INVARIANT: Heap-allocated fixed slab never moves or reallocates until `BumpArena` drops.
    slab: Box<[UnsafeCell<u8>]>,
    offset: Cell<usize>,
}

impl BumpArena {
    /// Allocates a reusable arena slab of `capacity` bytes once from the global allocator.
    #[must_use]
    pub fn with_capacity(capacity: usize) -> Self {
        let slab: Vec<UnsafeCell<u8>> = (0..capacity).map(|_| UnsafeCell::new(0)).collect();
        Self {
            slab: slab.into_boxed_slice(),
            offset: Cell::new(0),
        }
    }

    /// Resets the arena cursor in $O(1)$ once all `&self`-borrowed `Vec`/`Box` values have dropped!
    pub fn reset(&mut self) {
        // WHY: Taking `&mut self` statically proves via borrowck that ZERO `Vec<T, &BumpArena>`
        // or `Box<T, &BumpArena>` values borrowing `&self` are still alive!
        self.offset.set(0);
    }

    /// Bytes currently bumped in the active epoch.
    #[must_use]
    pub fn used_bytes(&self) -> usize {
        self.offset.get()
    }
}

// SAFETY: Every returned block is a disjoint, properly aligned sub-slice of `self.slab` valid until
// `&BumpArena` borrows end; `deallocate` is a sound no-op for bump allocators.
unsafe impl Allocator for BumpArena {
    fn allocate(&self, layout: Layout) -> Result<NonNull<[u8]>, AllocError> {
        if layout.size() == 0 {
            return Ok(NonNull::slice_from_raw_parts(layout.dangling_ptr(), 0));
        }
        let align_mask = layout.align() - 1;
        let current = self.offset.get();
        let aligned_start = current.checked_add(align_mask).ok_or(AllocError)? & !align_mask;
        let next_offset = aligned_start.checked_add(layout.size()).ok_or(AllocError)?;

        if next_offset > self.slab.len() {
            return Err(AllocError);
        }
        self.offset.set(next_offset);

        let base_ptr = self.slab[aligned_start].get();
        // SAFETY: `self.slab` is non-null heap memory and `aligned_start..next_offset` is in bounds.
        let non_null = unsafe { NonNull::new_unchecked(base_ptr) };
        Ok(NonNull::slice_from_raw_parts(non_null, layout.size()))
    }

    unsafe fn deallocate(&self, _ptr: NonNull<u8>, _layout: Layout) {
        // Bump allocator reclaims all memory together in `BumpArena::reset(&mut self)`.
    }
}

/// Scratch-allocates a `Vec` and `Box` inside [`BumpArena`], then resets in $O(1)$!
///
/// # Examples
///
/// ```
/// # use tier3_perf_simd::{BumpArena, sum_in_arena};
/// let mut arena = BumpArena::with_capacity(1024);
/// assert_eq!(sum_in_arena(&arena, 8), 38);
/// assert!(arena.used_bytes() >= 8 * 4);
/// arena.reset(); // Borrowck guarantees all arena Vecs/Boxes dropped before reset!
/// assert_eq!(arena.used_bytes(), 0);
/// ```
#[must_use]
pub fn sum_in_arena(arena: &BumpArena, count: u32) -> u32 {
    let mut scratch = Vec::with_capacity_in(count as usize, arena);
    for i in 1..=count {
        scratch.push(i);
    }
    let bias = Box::new_in(2_u32, arena);
    scratch.iter().copied().sum::<u32>() + *bias
}
```

---

## 2. Hot/Cold Splitting, SoA Layout & Padding Inspection (`#[cold]`, `1.88` `select_unpredictable`)

- **Struct padding audit:** Run `llvm-dwarfdump --debug-info target/release/<bin>` (or inspect DWARF/PDB `DW_AT_data_member_location` offsets via `gimli`/`pdb` tooling) to spot unexpected alignment holes in large `#[repr(C)]` or nested enum types.
- **Hot/Cold + Branchless Clamp Example:**

```rust
/// Cold diagnostic details boxed out of the 16-byte hot order struct so 4 orders fit per 64B cache line!
#[derive(Debug)]
pub struct ColdAuditTrail {
    /// Verbose client user-agent or rejection reason.
    pub origin_note: String,
}

/// Cache-dense 16-byte hot record (`Option<Box<ColdAuditTrail>>` uses null-pointer niche = 8 bytes!).
#[derive(Debug)]
pub struct HotOrder {
    /// Price ticks.
    pub price_ticks: i32,
    /// Remaining quantity.
    pub qty: u32,
    /// Rarely populated cold diagnostic pointer (`None` in 99.9% of live orders).
    pub cold: Option<Box<ColdAuditTrail>>,
}

const _: () = assert!(core::mem::size_of::<HotOrder>() == 16);

/// Out-of-line slow error builder keeping L1 instruction cache compact in hot callers.
#[cold]
#[inline(never)]
#[must_use]
pub fn format_slow_violation(limit: i32, actual: i32) -> String {
    format!("order tick {actual} exceeded risk band ±{limit}")
}

/// Branchlessly clamps symmetric outliers using Rust `1.88` [`select_unpredictable`].
///
/// # Examples
///
/// ```
/// # use tier3_perf_simd::branchless_clamp_ticks;
/// assert_eq!(branchless_clamp_ticks(&[-50, 10, 80], 25), 10);
/// ```
#[must_use]
pub fn branchless_clamp_ticks(ticks: &[i32], band: i32) -> i64 {
    let mut acc = 0_i64;
    for &t in black_box(ticks) {
        let hi_clamped = select_unpredictable(t > band, band, t);
        let clamped = select_unpredictable(hi_clamped < -band, -band, hi_clamped);
        acc += i64::from(clamped);
    }
    acc
}
```
