# Decision Comments (`INVARIANT` / `WHY` / `SAFETY`) & Zero-Dread Explanation Walkthroughs

Distilled from **`core`/`std` `// SAFETY:` & `Drop` Conventions**, **Rust Nomicon (`safe-unsafe-meaning`, `drop-flags`)**, **Clippy (`undocumented_unsafe_blocks`, `multiple_unsafe_ops_per_block`)**, and human-first Rust PR review practices.

## 1. Greppable Inline Decision Markers ("Why, Never What")

AI-generated comments that narrate syntax (`// clone the arc`, `// match on result`) add visual noise while hiding the exact reasoning a Rust reviewer actually needs to verify. Restrict inline comments to three high-signal, greppable categories:

| Marker | Where Placed | What It Must Answer for the Reviewer |
| :--- | :--- | :--- |
| **`// INVARIANT:`** | Private struct fields, enum variants, or module state | What property is *always* true between public method calls (e.g., `0 < head <= cap`, UTF-8 boundary, sorted non-overlapping ranges), and which constructors/mutators maintain it. |
| **`// WHY:`** | Borrow-split sub-structs, `'a` vs. `Cow`/`Arc`, `Drop` field order, lock order, `#[repr]`/cache alignment | Why a simpler signature failed borrowck or hurt latency/correctness (e.g., *"Fields declared before `arena` so `Drop` releases handles before freeing backing slab"*). |
| **`// SAFETY:`** | Immediately above every single-operation `unsafe { ... }` block (and `unsafe impl`) | Point-by-point proof that *this specific call site's* local invariants satisfy each `# Safety` precondition of the `unsafe` operation—never vague claims like `// SAFETY: checked above`. |

### Anti-Patterns That Trigger Reviewer Dread vs. Self-Explaining Rust

- **Dread Anti-Pattern 1 — Mystery Borrow Gymnastics:** Splitting a struct into `EngineState` and `EngineBuffers` or converting `&str` to `Arc<str>` with zero explanation, forcing the reviewer to guess whether it was an NLL borrow-split necessity or accidental complexity. -> *Fix: One `// WHY:` comment naming the simultaneous `&mut` + `&` borrow path.*
- **Dread Anti-Pattern 2 — Silent `Drop` Order Dependency:** Rust drops struct fields in **top-to-bottom declaration order** (RFC 1857). Reordering fields during cleanup can cause use-after-free across FFI handles! -> *Fix: Explicit `// WHY: Drop order:` block directly above dependent fields.*
- **Dread Anti-Pattern 3 — Multi-Op `unsafe` Blocks:** Wrapping 15 lines (3 pointer offsets, a dereference, and an FFI call) inside one `unsafe { ... }` block with one generic comment. -> *Fix: Enforce `clippy::multiple_unsafe_ops_per_block = "deny"` so every `unsafe` operation gets its own focused `// SAFETY:` proof.*

---

## 2. Benchmark Annotated Rust 2024 Slice

Notice how module `//!` narrative, `///` contracts, `// INVARIANT:`, `// WHY:`, and single-op `// SAFETY:` proofs work together so every non-obvious line explains itself:

```rust
//! Contiguous ring window with borrow-split reader/cursor state.
//!
//! Separates immutable backing storage ([`RingStorage`]) from mutable read progress
//! ([`ReadCursor`]) so callers can hold zero-copy `&[u8]` slices into storage while
//! advancing independent cursor metadata without `Rc`/`RefCell` overhead.

/// Immutable contiguous byte slab backing one or more [`ReadCursor`] views.
#[derive(Debug)]
pub struct RingStorage {
    // INVARIANT: `buf.len() >= 1`; validated at construction and never resized.
    buf: Box<[u8]>,
}

/// Mutable read-offset tracker paired with a [`RingStorage`] of matching capacity.
#[derive(Debug)]
pub struct ReadCursor {
    // INVARIANT: `offset <= capacity` at all times.
    offset: usize,
    capacity: usize,
}

/// Errors returned when constructing or advancing a [`ReadCursor`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum CursorError {
    /// Storage slice passed to [`RingStorage::new()`] was empty.
    EmptyStorage,
    /// [`ReadCursor`] was paired with a [`RingStorage`] of a different byte length.
    StorageMismatch,
    /// Requested byte count exceeded remaining unread bytes.
    UnexpectedEof {
        /// Bytes requested by caller.
        requested: usize,
        /// Unread bytes remaining in cursor.
        remaining: usize,
    },
}

impl RingStorage {
    /// Copies `bytes` into an immutable, non-empty heap slab.
    ///
    /// # Errors
    ///
    /// Returns [`CursorError::EmptyStorage`] if `bytes.is_empty()`.
    pub fn new(bytes: &[u8]) -> Result<Self, CursorError> {
        if bytes.is_empty() {
            return Err(CursorError::EmptyStorage);
        }
        Ok(Self {
            buf: Box::from(bytes),
        })
    }

    /// Creates a fresh [`ReadCursor`] positioned at byte `0` of this slab.
    #[must_use]
    pub fn cursor(&self) -> ReadCursor {
        ReadCursor {
            offset: 0,
            capacity: self.buf.len(),
        }
    }
}

impl ReadCursor {
    /// Consumes `count` bytes from `storage`, returning a borrow tied only to `'s`.
    ///
    /// # Errors
    ///
    /// - Returns [`CursorError::StorageMismatch`] if `storage` length differs from this cursor's capacity.
    /// - Returns [`CursorError::UnexpectedEof`] if `count` exceeds remaining unread bytes.
    ///
    /// # Examples
    ///
    /// ```
    /// # use doc_verify::ring::{CursorError, RingStorage};
    /// let storage = RingStorage::new(b"RUST2024")?;
    /// let mut cursor = storage.cursor();
    ///
    /// // Borrow `head` from `storage` while mutating `cursor` again on the next line:
    /// let head = cursor.take(&storage, 4)?;
    /// let tail = cursor.take(&storage, 4)?;
    /// assert_eq!((head, tail), (&b"RUST"[..], &b"2024"[..]));
    /// # Ok::<(), CursorError>(())
    /// ```
    pub fn take<'s>(
        &mut self,
        storage: &'s RingStorage,
        count: usize,
    ) -> Result<&'s [u8], CursorError> {
        // WHY: Returning `&'s [u8]` tied strictly to `storage` (not `&mut self`) lets
        // callers keep multiple zero-copy slices alive across subsequent `cursor.take()` calls.
        if storage.buf.len() != self.capacity {
            return Err(CursorError::StorageMismatch);
        }
        let remaining = self.capacity - self.offset;
        if count > remaining {
            return Err(CursorError::UnexpectedEof {
                requested: count,
                remaining,
            });
        }
        let start = self.offset;
        self.offset += count;

        // SAFETY: `storage.buf.len() == self.capacity`, `start == old offset <= capacity`,
        // and `count <= capacity - start`, so `start..start + count` is in-bounds of `storage.buf`.
        let slice = unsafe { storage.buf.get_unchecked(start..start + count) };
        Ok(slice)
    }
}
```

---

## 3. Zero-Dread Agent Explanation Template (How to Present Rust Code to Humans)

Whenever delivering non-trivial Rust edits or explaining an existing Rust module, present a concise **4-Block Rust Design Walkthrough** alongside your summary so the human engineer can audit intent in seconds:

1. **Ownership & Lifetime Topology**
   - *Who owns the allocation?* (e.g., "`RingStorage` owns `Box<[u8]>` once; zero reallocations after `new()`.")
   - *Why this borrow/sharing shape?* (e.g., "`ReadCursor` is split from `RingStorage` so `take<'s>(&mut self, storage: &'s RingStorage) -> &'s [u8]` ties returned slices solely to `'s`, avoiding self-referential lifetimes or `Arc` refcount churn.")
2. **Type-Driven vs. Runtime Invariants**
   - *Compile-time:* What invalid states are impossible? (e.g., "`RingStorage` exposes no mutators, so its length cannot drift once allocated.")
   - *Runtime boundaries:* What invariants are checked and preserved? (e.g., "`offset <= capacity` and `storage.buf.len() == self.capacity` are checked before `get_unchecked`.")
3. **Hazard Surface (`Result` / `panic!` / `unsafe` / `.await` Cancellation)**
   - Call out every new `?` failure variant, confirm zero unguarded `.unwrap()`/indexing panics on untrusted input, list every `unsafe` block with its local invariant proof, and flag whether any `async fn` is cancel-safe inside `select!`.
4. **Executed Verification & Doc Proof**
   - Report exact commands run (`RUSTDOCFLAGS="-D warnings" cargo doc --no-deps --document-private-items`, `cargo test --doc`, `cargo clippy` doc/safety lints, and `cargo miri test` when `unsafe` is touched).
