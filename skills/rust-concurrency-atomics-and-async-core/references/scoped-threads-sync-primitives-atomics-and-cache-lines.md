# Scoped Threads, `Condvar` Bounded Queues, `Acquire` / `Release` Atomics & Cache Padding

Distilled from **`std::thread::scope`**, **`std::sync`**, **`core::sync::atomic`**, and **The Rustonomicon (`send-and-sync`, `atomics`)**.

## 1. `Send` / `Sync` & Atomic `Ordering` Reference Matrix

| Construct / Ordering | Guarantees & Invariants | Common Bug / Misuse |
| :--- | :--- | :--- |
| **`std::thread::scope`** | Joins all scoped threads before `scope()` returns; borrows non-`'static` stack data directly | Spawning `'static` `Arc<Vec<T>>` clones when structured fork-join `thread::scope` needed `0` allocs |
| **`Ordering::Relaxed`** | Atomicity on that single variable only; **zero** cross-variable ordering | Using `Relaxed` on a `ready: AtomicBool` flag guarding a non-atomic payload write (**data-race UB!**) |
| **`Release` store + `Acquire` load** | All writes before `store(Release)` happen-before all reads after matching `load(Acquire)` | Pairing `Release` store with `Relaxed` load (breaks the happens-before edge!) |
| **`Ordering::AcqRel`** | Combines `Acquire` + `Release` on a single read-modify-write (`fetch_add`, `compare_exchange`) | Passing `AcqRel` to plain `load` or `store` (panics at runtime—only valid on RMW ops!) |
| **`Ordering::SeqCst`** | `AcqRel` + single global total order across *all* `SeqCst` operations on all threads | Cargo-culting `SeqCst` everywhere while mixing in one `Relaxed`/`Acquire` op that breaks total order |

---

## 2. Zero-`Arc` Data Parallelism with `std::thread::scope` & Cache-Aligned Counters

```rust
//! Zero-`Arc` `std::thread::scope`, `Condvar::wait_while` bounded channel, and `Acquire`/`Release` atomics.

use core::cell::UnsafeCell;
use core::mem::MaybeUninit;
use core::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::collections::VecDeque;
use std::sync::{Condvar, Mutex};
use std::thread;

/// Cache-line-isolated atomic counter preventing L1d false sharing across cores (128B covers x86_64 & Apple M-series).
#[repr(align(128))]
#[derive(Debug, Default)]
pub struct CachePaddedCounter(pub AtomicU64);

const _: () = assert!(core::mem::align_of::<CachePaddedCounter>() == 128);

/// Scales `values` in place across `workers` OS threads without `Arc`, `Mutex`, or heap copying!
///
/// # Examples
///
/// ```
/// # use tier2_concurrency::parallel_scale_in_place;
/// let mut data = vec![1_i64, 2, 3, 4, 5, 6];
/// assert_eq!(parallel_scale_in_place(&mut data, 10, 2), 6);
/// assert_eq!(data, vec![10, 20, 30, 40, 50, 60]);
/// ```
pub fn parallel_scale_in_place(values: &mut [i64], factor: i64, workers: usize) -> u64 {
    if values.is_empty() {
        return 0;
    }
    let threads = workers.max(1);
    let chunk_len = values.len().div_ceil(threads);
    let processed = CachePaddedCounter::default();

    // WHY: `thread::scope` proves all spawned threads terminate before `processed` or `values`
    // leave scope, letting each thread mutate its disjoint `&mut [i64]` slice safely!
    thread::scope(|s| {
        let counter_ref = &processed;
        for chunk in values.chunks_mut(chunk_len) {
            s.spawn(move || {
                for slot in chunk.iter_mut() {
                    *slot = slot.saturating_mul(factor);
                }
                // Standalone counter publishes no side buffer -> `Relaxed` is sufficient and fastest:
                counter_ref.0.fetch_add(chunk.len() as u64, Ordering::Relaxed);
            });
        }
    });

    processed.0.load(Ordering::Relaxed)
}
```

---

## 3. Spurious-Wakeup-Proof `Condvar` Bounded Queue & `Acquire`/`Release` One-Shot Slot

```rust
/// Bounded MPMC work queue using `Mutex` + `Condvar::wait_while` backpressure.
pub struct BoundedQueue<T> {
    state: Mutex<QueueState<T>>,
    not_empty: Condvar,
    not_full: Condvar,
    capacity: usize,
}

struct QueueState<T> {
    ring: VecDeque<T>,
    closed: bool,
}

impl<T> BoundedQueue<T> {
    /// Creates a bounded queue holding at most `capacity.max(1)` items before blocking producers.
    #[must_use]
    pub fn new(capacity: usize) -> Self {
        let cap = capacity.max(1);
        Self {
            state: Mutex::new(QueueState {
                ring: VecDeque::with_capacity(cap),
                closed: false,
            }),
            not_empty: Condvar::new(),
            not_full: Condvar::new(),
            capacity: cap,
        }
    }

    /// Enqueues `item`, blocking while full unless closed.
    ///
    /// # Errors
    ///
    /// Returns `Err(item)` if the queue has been closed.
    ///
    /// # Panics
    ///
    /// Panics if the internal mutex was poisoned.
    pub fn push(&self, item: T) -> Result<(), T> {
        let guard = self.state.lock().expect("queue lock poisoned");
        // WHY: `wait_while` re-checks the predicate in a loop across every spurious OS wakeup!
        let mut guard = self
            .not_full
            .wait_while(guard, |s| s.ring.len() == self.capacity && !s.closed)
            .expect("queue lock poisoned");

        if guard.closed {
            return Err(item);
        }
        guard.ring.push_back(item);
        drop(guard); // Release mutex BEFORE waking consumer so consumer doesn't immediately block on lock!
        self.not_empty.notify_one();
        Ok(())
    }

    /// Pops the next item, returning `None` once closed and drained.
    ///
    /// # Panics
    ///
    /// Panics if the internal mutex was poisoned.
    pub fn pop(&self) -> Option<T> {
        let guard = self.state.lock().expect("queue lock poisoned");
        let mut guard = self
            .not_empty
            .wait_while(guard, |s| s.ring.is_empty() && !s.closed)
            .expect("queue lock poisoned");

        let item = guard.ring.pop_front()?;
        drop(guard);
        self.not_full.notify_one();
        Some(item)
    }
}

/// Lock-free single-producer / single-consumer one-shot cell demonstrating `Release`/`Acquire` pairing.
pub struct AtomicOnceSlot<T> {
    ready: AtomicBool,
    written: AtomicBool,
    data: UnsafeCell<MaybeUninit<T>>,
}

// SAFETY: Cross-thread transfer and shared reference access of `T` are synchronized by
// `written` (`compare_exchange`) and `ready` (`Release` store -> `Acquire` load); requires `T: Send + Sync`.
unsafe impl<T: Send + Sync> Send for AtomicOnceSlot<T> {}
// SAFETY: Shared `&AtomicOnceSlot<T>` grants at most one writer (`written`) and read-only `&T` after `Acquire`.
unsafe impl<T: Send + Sync> Sync for AtomicOnceSlot<T> {}

impl<T> AtomicOnceSlot<T> {
    /// Creates an empty one-shot slot.
    #[must_use]
    pub const fn new() -> Self {
        Self {
            ready: AtomicBool::new(false),
            written: AtomicBool::new(false),
            data: UnsafeCell::new(MaybeUninit::uninit()),
        }
    }

    /// Publishes `val` if empty, establishing a `Release` happens-before edge for readers.
    ///
    /// # Errors
    ///
    /// Returns `Err(val)` if a value was already written.
    ///
    /// # Examples
    ///
    /// ```
    /// # use tier2_concurrency::AtomicOnceSlot;
    /// let slot = AtomicOnceSlot::new();
    /// assert_eq!(slot.get(), None);
    /// assert!(slot.try_set(String::from("ready")).is_ok());
    /// assert_eq!(slot.get().map(String::as_str), Some("ready"));
    /// ```
    pub fn try_set(&self, val: T) -> Result<(), T> {
        if self
            .written
            .compare_exchange(false, true, Ordering::Relaxed, Ordering::Relaxed)
            .is_err()
        {
            return Err(val);
        }
        // SAFETY: Winning `written` `false -> true` grants exclusive write access to `self.data` before `ready` is set.
        unsafe {
            (*self.data.get()).write(val);
        }
        // WHY: `Release` guarantees the `MaybeUninit::write` above is visible to any thread observing `ready == true` with `Acquire`!
        self.ready.store(true, Ordering::Release);
        Ok(())
    }

    /// Reads `&T` once published via a matching `Acquire` load.
    #[must_use]
    pub fn get(&self) -> Option<&T> {
        if !self.ready.load(Ordering::Acquire) {
            return None;
        }
        // SAFETY: `Acquire` load observed `ready == true`, so no writer mutates `self.data` until `Drop`.
        let slot_ref = unsafe { &*self.data.get() };
        // SAFETY: `try_set` wrote an initialized `T` into `self.data` before storing `ready = true` (`Release`).
        Some(unsafe { slot_ref.assume_init_ref() })
    }
}

impl<T> Default for AtomicOnceSlot<T> {
    fn default() -> Self {
        Self::new()
    }
}

impl<T> Drop for AtomicOnceSlot<T> {
    fn drop(&mut self) {
        // `&mut self` guarantees exclusive access—no atomic fence required (`get_mut`):
        if *self.ready.get_mut() {
            // SAFETY: `ready == true` proves `self.data` holds an initialized `T` that has not been dropped.
            unsafe {
                self.data.get_mut().assume_init_drop();
            }
        }
    }
}
```
