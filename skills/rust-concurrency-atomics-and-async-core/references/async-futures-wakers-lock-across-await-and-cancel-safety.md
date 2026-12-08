# `Future` & `Waker` Contracts, Sync-Lock-Before-`.await` Scoping & Cancel-Safe State

Distilled from **`core::future::Future`**, **`core::task::{Context, Poll, Waker}`**, and **Clippy (`await_holding_lock`)**.

## 1. Custom `Future::poll` & `Waker::clone_from` Readiness Contract

Whenever authoring a low-level `Future`, every return of `Poll::Pending` **must** have recorded the latest `cx.waker()` so an external completion event wakes the executor task:

```rust
//! Manual `Future::poll` + `Waker::clone_from`, `await_holding_lock` elimination, and cancel-safe framing.

use core::future::Future;
use core::pin::Pin;
use core::task::{Context, Poll, Waker};
use std::collections::HashMap;
use std::sync::{Arc, Mutex};

/// Shared state backing a runtime-agnostic [`ReadyLatchFuture`].
#[derive(Debug, Default)]
pub struct SharedLatch<T> {
    inner: Mutex<LatchInner<T>>,
}

#[derive(Debug)]
struct LatchInner<T> {
    value: Option<T>,
    waker: Option<Waker>,
}

impl<T> Default for LatchInner<T> {
    fn default() -> Self {
        Self {
            value: None,
            waker: None,
        }
    }
}

impl<T> SharedLatch<T> {
    /// Stores `value` and wakes any waiting task *after* releasing the mutex.
    ///
    /// # Panics
    ///
    /// Panics if the internal mutex was poisoned.
    pub fn resolve(&self, value: T) {
        let waker = {
            let mut guard = self.inner.lock().expect("latch poisoned");
            guard.value = Some(value);
            guard.waker.take()
        };
        // WHY: Drop the mutex guard BEFORE calling `waker.wake()` so an inline/fast-path
        // executor re-polling immediately on the current thread cannot self-deadlock!
        if let Some(w) = waker {
            w.wake();
        }
    }

    /// Returns a [`Future`] resolving once [`Self::resolve()`] supplies a value.
    #[must_use]
    pub fn wait(self: &Arc<Self>) -> ReadyLatchFuture<T> {
        ReadyLatchFuture {
            latch: Arc::clone(self),
        }
    }
}

/// Future returned by [`SharedLatch::wait()`].
pub struct ReadyLatchFuture<T> {
    latch: Arc<SharedLatch<T>>,
}

impl<T> Future for ReadyLatchFuture<T> {
    type Output = T;

    fn poll(self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<Self::Output> {
        let mut guard = self.latch.inner.lock().expect("latch poisoned");
        if let Some(val) = guard.value.take() {
            return Poll::Ready(val);
        }
        // WHY: `Waker::clone_from` internally checks `will_wake` and avoids vtable clone churn
        // when re-polled by the same task executor!
        match &mut guard.waker {
            Some(existing) => existing.clone_from(cx.waker()),
            None => guard.waker = Some(cx.waker().clone()),
        }
        Poll::Pending
    }
}
```

---

## 2. Eliminating `clippy::await_holding_lock`: Scope Sync Guards *Before* `.await`

A `std::sync::Mutex` is **fast and ideal inside async services** *provided* its `MutexGuard` never crosses an `.await` suspension point! Extract or clone what you need inside a lexical block, drop the guard, perform the async `.await`, and re-acquire briefly to commit:

```rust
/// Thread-safe endpoint cache safe to query from multithreaded async tasks.
#[derive(Debug, Default)]
pub struct EndpointCache {
    entries: Mutex<HashMap<String, String>>,
}

impl EndpointCache {
    /// Looks up `host`, fetching via `resolver` on cache miss **without** holding `MutexGuard` across `.await`.
    ///
    /// # Cancel Safety
    ///
    /// **Cancel-safe:** If cancelled while awaiting `resolver`, no mutex is held and `self.entries`
    /// remains unmodified.
    ///
    /// # Panics
    ///
    /// Panics if `self.entries` was poisoned.
    ///
    /// # Examples
    ///
    /// ```
    /// # use core::future::Future;
    /// # use core::pin::pin;
    /// # use core::task::{Context, Poll, Waker};
    /// # use tier2_concurrency::EndpointCache;
    /// let cache = EndpointCache::default();
    /// let fut = cache.get_or_resolve("api.internal", async { String::from("10.0.0.8:443") });
    /// # let mut pinned = pin!(fut);
    /// # let mut cx = Context::from_waker(Waker::noop());
    /// # let Poll::Ready(addr) = pinned.as_mut().poll(&mut cx) else { panic!("expected ready") };
    /// assert_eq!(addr, "10.0.0.8:443");
    /// ```
    pub async fn get_or_resolve<F>(&self, host: &str, resolver: F) -> String
    where
        F: Future<Output = String>,
    {
        // Phase 1: Synchronous critical section ends BEFORE `.await`:
        {
            let guard = self.entries.lock().expect("cache poisoned");
            if let Some(hit) = guard.get(host) {
                return hit.clone();
            }
        } // <--- `MutexGuard` dropped here!

        // Phase 2: Suspension point runs completely lock-free:
        let resolved = resolver.await;

        // Phase 3: Re-lock briefly and honor any concurrent winner via `Entry`:
        let mut guard = self.entries.lock().expect("cache poisoned");
        guard
            .entry(host.to_owned())
            .or_insert(resolved)
            .clone()
    }
}
```

---

## 3. Designing Cancel-Safe Async State Machines (`select!` Survival)

**Why naive multi-`.await` functions lose data on cancel:**
```text
// CANCEL-UNSAFE ANTI-PATTERN:
async fn bad_read_frame(src: &mut Stream) -> Frame {
    let len = src.read_u32().await;      // Step 1 consumes 4 bytes from socket
    let body = src.read_n(len).await;    // <--- If `select!` cancels here, `len` vanishes on Drop!
    Frame(body)
}
```
**Cancel-safe pattern:** Keep in-flight partial frame state **inside the `FrameDecoder` struct** (which outlives each `select!` iteration), so dropping `next_frame(&mut self)` mid-`.await` leaves already-buffered bytes intact for the next call!

```rust
/// Stateful frame accumulator that survives `.await` cancellation without losing partial bytes.
#[derive(Debug, Default)]
pub struct CancelSafeAccumulator {
    // INVARIANT: Bytes read before a cancelled `.await` remain buffered in `staged` across retries.
    staged: Vec<u8>,
    target_len: usize,
}

impl CancelSafeAccumulator {
    /// Creates an accumulator targeting `target_len`-byte frames.
    #[must_use]
    pub fn with_frame_len(target_len: usize) -> Self {
        Self {
            staged: Vec::with_capacity(target_len),
            target_len,
        }
    }

    /// Pulls chunks from `next_chunk` until `target_len` bytes are assembled.
    ///
    /// # Cancel Safety
    ///
    /// **Cancel-safe:** All chunks received prior to a cancelled `next_chunk` `.await`
    /// remain stored in `self.staged` and resume seamlessly on the next `read_frame` call.
    pub async fn read_frame<F, Fut>(&mut self, mut next_chunk: F) -> Vec<u8>
    where
        F: FnMut() -> Fut,
        Fut: Future<Output = Vec<u8>>,
    {
        while self.staged.len() < self.target_len {
            let chunk = next_chunk().await;
            if chunk.is_empty() {
                break;
            }
            self.staged.extend_from_slice(&chunk);
        }
        let split_at = self.target_len.min(self.staged.len());
        let remainder = self.staged.split_off(split_at);
        core::mem::replace(&mut self.staged, remainder)
    }
}
```
