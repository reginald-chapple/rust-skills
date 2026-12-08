# Interior Mutability (`Cell` / `OnceCell` / `RefCell`), `Cow`, `Rc` / `Weak` & `Pin<P>`

Distilled from **`core::cell`**, **`core::pin`**, **`alloc::borrow::Cow`**, **`alloc::rc`**, and **`RELEASES.md` (`1.88`, `1.100`)**.

## 1. Single-Threaded Pointer & Interior-Mutability Selection Matrix

| Type | Heap Alloc? | Thread-Safe (`Send`/`Sync`)? | Runtime Failure Mode | Best Fit |
| :--- | :---: | :---: | :--- | :--- |
| **`Box<T>`** | 1 block | Follows `T` | None | Exclusive heap value, recursive ASTs, `Box<dyn Trait>`, `Box<[T]>` fixed slabs (`Box::take`/`map` in `1.100`) |
| **`Cow<'a, B>`** (`str`, `[T]`) | **0 on borrow**, 1 on `to_mut` | Follows `B` / `B::Owned` | None | Parsers, path/string normalizers, config defaults that rarely mutate |
| **`Cell<T>`** | 0 (inline) | `Send` if `T: Send`, **`!Sync`** | **None (cannot panic!)** | Counters, flags, `Copy` state (`Cell::update` `1.88`), or `Cell::take`/`replace` on `Default`/owned values |
| **`OnceCell<T>`** | 0 (inline) | `Send` if `T: Send`, **`!Sync`** | None (`get_or_init`) | Single-threaded lazy computed caches without `Option` unwrap noise |
| **`RefCell<T>`** | 0 (inline) | `Send` if `T: Send`, **`!Sync`** | **Panics** on overlapping `borrow_mut` | Cyclic graph/UI observers where multi-field `&mut T` views cannot use `Cell`; prefer `try_borrow_mut` |
| **`Rc<T>` + `Weak<T>`** | 1 control+data block | **`!Send + !Sync`** | `Weak::upgrade` returns `None` | Shared single-threaded DAGs (`Rc::map` in `1.100`); always break back-edges with `Weak<T>` |

---

## 2. Zero-Allocation `Cow<'a, str>` & Panic-Free `Cell<T>` Telemetry

```rust
//! Zero-copy `Cow<'a, str>` fast path and panic-free `Cell` telemetry.

use alloc::borrow::Cow;
use core::cell::Cell;

extern crate alloc;

/// Normalizes header names to lowercase, allocating **only** if uppercase bytes appear.
///
/// # Examples
///
/// ```
/// use std::borrow::Cow;
/// # use tier1_ownership::normalize_ascii_header;
/// assert!(matches!(normalize_ascii_header("content-type"), Cow::Borrowed("content-type")));
/// assert!(matches!(normalize_ascii_header("Content-Type"), Cow::Owned(_)));
/// assert_eq!(normalize_ascii_header("Content-Type"), "content-type");
/// ```
#[must_use]
pub fn normalize_ascii_header(name: &str) -> Cow<'_, str> {
    if name.bytes().all(|b| !b.is_ascii_uppercase()) {
        // Fast path: 0 heap allocations.
        Cow::Borrowed(name)
    } else {
        Cow::Owned(name.to_ascii_lowercase())
    }
}

/// Re-entrancy-safe connection stats using [`Cell`] instead of panic-prone `RefCell`.
#[derive(Debug, Default)]
pub struct LocalMetrics {
    frames_seen: Cell<u64>,
    last_error: Cell<Option<&'static str>>,
}

impl LocalMetrics {
    /// Increments frame count and invokes `observer`, which may safely re-enter `self`!
    pub fn record_frame(&self, observer: impl FnOnce(&Self)) {
        // WHY: `Cell::update` (Rust 1.88) reads and writes by value with no active borrow guard,
        // so `observer(self)` calling `self.frames()` or `self.record_error()` can NEVER panic.
        self.frames_seen.update(|n| n + 1);
        observer(self);
    }

    /// Records the latest static error tag, returning any previous unread tag.
    pub fn record_error(&self, tag: &'static str) -> Option<&'static str> {
        self.last_error.replace(Some(tag))
    }

    /// Returns total recorded frames.
    #[must_use]
    pub fn frames(&self) -> u64 {
        self.frames_seen.get()
    }
}
```

---

## 3. `Pin<P>`, `Unpin` & Structural Pin Projection Soundness

Why `Pin<P>` exists: compiler-generated `async` blocks and intrusive linked-list nodes store **pointers into their own fields**. Because every ordinary `&mut T` lets safe code call `core::mem::swap(a, b)` or `mem::replace`, exposing `&mut T` on a `!Unpin` value after its self-pointer is armed would immediately dangle that internal pointer!

### Four Non-Negotiable `Pin` Rules (`core::pin`)

1. **`Pin` restricts nothing if `T: Unpin`:** Almost all standard types (`u64`, `String`, `Vec<T>`, `&mut T`) implement `Unpin`, making `Pin<&mut T>` freely convertible back to `&mut T` via `Pin::into_inner`. Opt out explicitly with `PhantomPinned` for custom self-referential/intrusive structs.
2. **The Drop Guarantee:** Once a `T: !Unpin` value is pinned (`Box::pin(val)` or `core::pin::pin!(val)` on the stack), its memory bytes **must not be invalidated or repurposed until `Drop::drop` runs** (never overwrite pinned stack memory via `MaybeUninit` without dropping!).
3. **Structural vs. Non-Structural Projection:**
   - **Structurally pinned field** (e.g., child `Future` polled inside a wrapper `Future`): project `Pin<&mut Self>` → **`Pin<&mut Field>`** (requires `unsafe { self.map_unchecked_mut(|s| &mut s.child) }`, and forbids `impl Unpin for Self` unless `Field: Unpin`).
   - **Unpinned metadata field** (e.g., `polls: u64` counter): project `Pin<&mut Self>` → **`&mut u64`** safely because moving/swapping the `u64` breaks no address invariant.
4. **`Drop::drop(&mut self)` Trap:** `Drop::drop` takes `&mut self`, *not* `Pin<&mut Self>`. Inside `Drop` for a `!Unpin` type, **never move or `mem::swap` structurally pinned fields**!

```rust
use core::marker::PhantomPinned;
use core::pin::Pin;
use core::ptr::NonNull;

/// Self-referential buffer caching a pointer to its inline payload slice.
pub struct InlineSelfRef {
    buf: [u8; 8],
    // INVARIANT: Once `init()` runs on a pinned instance, `head` points to `self.buf[0]`.
    head: Option<NonNull<u8>>,
    // WHY: Opts out of auto-`Unpin` so safe callers can never obtain `&mut InlineSelfRef`
    // after pinning and invalidate `head` via `core::mem::swap`.
    _pin: PhantomPinned,
}

impl InlineSelfRef {
    /// Constructs an uninitialized instance safe to move prior to pinning.
    #[must_use]
    pub const fn new(buf: [u8; 8]) -> Self {
        Self {
            buf,
            head: None,
            _pin: PhantomPinned,
        }
    }

    /// Arms the internal self-pointer once `self` is pinned in memory.
    pub fn init(self: Pin<&mut Self>) {
        let ptr = NonNull::from(&self.buf[0]);
        // SAFETY: We only write `this.head` without moving `this` or `this.buf`,
        // preserving the structural address invariant of `buf`.
        let this = unsafe { self.get_unchecked_mut() };
        this.head = Some(ptr);
    }

    /// Reads the first byte via the armed internal self-pointer.
    ///
    /// # Examples
    ///
    /// ```
    /// use core::pin::pin;
    /// # use tier1_ownership::InlineSelfRef;
    /// let mut slot = pin!(InlineSelfRef::new(*b"RUST2024"));
    /// slot.as_mut().init();
    /// assert_eq!(slot.as_ref().first_byte(), Some(b'R'));
    /// ```
    #[must_use]
    pub fn first_byte(self: Pin<&Self>) -> Option<u8> {
        let ptr = self.get_ref().head?;
        // SAFETY: `self` is pinned after `init()`, so `ptr` still points to `self.buf[0]`,
        // which is initialized and immutably borrowed for the duration of this call.
        Some(unsafe { *ptr.as_ptr() })
    }
}
```
