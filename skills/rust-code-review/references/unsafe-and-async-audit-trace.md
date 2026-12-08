# Line-by-Line `unsafe`, Ownership & `.await` Cancellation Audit Trace

Distilled from **The Rustonomicon (`safe-unsafe-meaning`, `dropck`)**, **Miri Stacked/Tree Borrows**, and **Oxide RFD 400 Async Cancellation Analysis**.

## 1. Mandatory Symbolic Audit Table (When Reviewing Uncompilable Snippets or `unsafe`/Async Diffs)

Whenever reviewing a PR diff without full workspace compilation—or auditing any module containing `unsafe`, raw pointers, `Drop`, or `select!` loops—construct this 4-column trace table before approving:

| Handle / Pointer / Future | Backing Owner / Invariant | Active Scope / `.await` Suspension | Invalidation / Drop Hazard |
| :--- | :--- | :--- | :--- |
| `ptr: *mut Node` | `Arena::chunks` (`Box<[Node]>`) | Lines 42–58 | **SAFE** (`chunks` never reallocates; `Arena` outlives `'a`) |
| `guard: MutexGuard<State>` | `self.state` (`std::sync::Mutex`) | Crosses `socket.write_all().await` (L88) | **`BLOCKER`** (`await_holding_lock` stalls worker / deadlocks!) |
| `read_exact(&mut hdr)` | Local stack `hdr: [u8; 8]` | Inside `tokio::select!` branch (L114) | **`HIGH`** (Cancelled mid-header drops partial bytes from TCP stream!) |

---

## 2. Worked Audit Example 1: Catching Subtle Stacked/Tree Borrows & `Drop` Order UB

### Vulnerable Diff Under Review (`REJECT — 3 Blockers`)

```text
pub struct ArenaView<'a> {
    arena: Box<RawArena>,          // Field 1
    active_handle: RawHandle,      // Field 2 (references `arena`!)
    _lt: PhantomData<&'a ()>,
}

pub unsafe fn alias_swap(x: &mut u32) -> u32 {
    let raw1 = x as *mut u32;
    let shared: &u32 = &*x;        // Reborrows `x` as shared `&u32`!
    *raw1 = 99;                    // Writes through `raw1`, invalidating `shared` / violating Stacked Borrows!
    *shared
}
```

### Reviewer Trace & Remediation

1. **`Blocker 1` — Struct Field `Drop` Order Use-After-Free (`ArenaView`):**
   - Rust drops struct fields **top-to-bottom** (`arena` drops *before* `active_handle::drop()` runs!). When `active_handle` unregisters itself from `arena` during `Drop`, `arena` is already freed!
   - **Fix:** Declare `active_handle` **first** (above `arena`) and add a `// WHY: Drop order:` comment.
2. **`Blocker 2` — Stacked/Tree Borrows Aliasing UB (`alias_swap`):**
   - Creating `raw1 = x as *mut u32` and then reborrowing `&*x` pops `raw1` off the borrow stack (or freezes `x`); writing `*raw1 = 99` while `shared` is live is **Undefined Behavior**!
   - **Fix:** Derive raw pointers directly via `&raw mut *x` without interleaving `&u32` references across writes, and document `# Safety` + single-op `// SAFETY:`.

```rust
//! Sound field-drop order and aliasing-clean raw-pointer mutation verified against Miri/Clippy rules.

/// Resource handle whose [`Drop`] unregisters cleanly *before* its backing slab drops.
#[derive(Debug)]
pub struct SoundOrderedOwner {
    // WHY: Drop order: Rust drops fields top-to-bottom! `child_slot` MUST appear above
    // `backing_slab` so child teardown completes while `backing_slab` remains allocated.
    child_slot: Option<usize>,
    backing_slab: Box<[u8; 16]>,
}

impl SoundOrderedOwner {
    /// Creates an owner with an active slot index into `backing_slab`.
    ///
    /// # Examples
    ///
    /// ```
    /// # use tier4_review_demo::SoundOrderedOwner;
    /// let owner = SoundOrderedOwner::new(3);
    /// assert_eq!(owner.read_active(), Some(0));
    /// ```
    #[must_use]
    pub fn new(slot: usize) -> Self {
        Self {
            child_slot: (slot < 16).then_some(slot),
            backing_slab: Box::new([0_u8; 16]),
        }
    }

    /// Reads the byte at the active slot, if any.
    #[must_use]
    pub fn read_active(&self) -> Option<u8> {
        let idx = self.child_slot?;
        self.backing_slab.get(idx).copied()
    }
}

impl Drop for SoundOrderedOwner {
    fn drop(&mut self) {
        if let Some(idx) = self.child_slot.take()
            && let Some(byte) = self.backing_slab.get_mut(idx)
        {
            *byte = 0;
        }
    }
}
```

---

## 3. Worked Audit Example 2: Catching Silent Release-Build Bounds Bypass

### Vulnerable Diff Under Review (`REJECT — High`)

```text
pub fn slice_window(buf: &[u8], offset: usize, len: usize) -> Option<&[u8]> {
    if offset + len <= buf.len() {   // <--- `offset + len` WRAPS in `--release`!
        Some(&buf[offset..offset + len])
    } else {
        None
    }
}
```

- **Exploit trace:** Caller passes `offset = usize::MAX - 3`, `len = 8` on a 16-byte `buf`. In `--release` (without `overflow-checks = true`), `offset + len` wraps to `4 <= 16` (`true`!), and `&buf[usize::MAX - 3 .. 4]` **panics** (`slice index starts at ... but ends at 4`), crashing the server thread!
- **Canonical Fix:**

```rust
/// Bounds-checks `offset..offset + len` without overflow wrap or panicking slice indexing.
///
/// # Examples
///
/// ```
/// # use tier4_review_demo::slice_window_checked;
/// assert_eq!(slice_window_checked(b"RUST2024", 4, 4), Some(&b"2024"[..]));
/// assert_eq!(slice_window_checked(b"RUST2024", usize::MAX - 2, 8), None);
/// ```
#[must_use]
pub fn slice_window_checked(buf: &[u8], offset: usize, len: usize) -> Option<&[u8]> {
    let end = offset.checked_add(len)?;
    buf.get(offset..end)
}
```
