# `dyn`-Compatibility, `1.86` Supertrait Upcasting, `AsyncFn*` & `const` Generics

Distilled from **The Rust Reference (`types/trait-object`, `types/closure`)** and **`RELEASES.md` (`1.85`, `1.86`, `1.87`, `1.89`, `1.100`)**.

## 1. `dyn`-Compatibility Checklist & Rust `1.86` Supertrait Upcasting

Rust uses the diagnostic term **`dyn`-compatible** (formerly *object-safe*). A trait `Trait` can form `&dyn Trait` / `Box<dyn Trait>` / `Arc<dyn Trait>` iff:
- Every supertrait is also `dyn`-compatible, and `Trait` does **not** require `Self: Sized` at the trait header.
- Associated functions/methods available on `dyn Trait` take a valid receiver (`&self`, `&mut self`, `Box<Self>`, `Rc<Self>`, `Arc<Self>`, or `Pin<P>`), have **no type parameters**, **no RPITIT/`async fn`**, and do not mention `Self` outside the receiver—*or* opt out cleanly via **`where Self: Sized`** (and since Rust `1.87`, `impl Trait for dyn Other` no longer even has to implement `where Self: Sized` methods!).
- No associated constants or GATs appear on the vtable (specify concrete associated types: `dyn Lending<Item = u32>`).

### Native Trait-Object Supertrait & `Any` Upcasting (Stabilized in Rust `1.86`)

```rust
//! Native `1.86` `dyn` supertrait upcasting, `1.85` `AsyncFnMut`, and `1.89` `const` generics.

use core::any::Any;
use std::sync::Arc;

/// Base lifecycle supertrait (including `Any` for zero-boilerplate downcasting).
pub trait Component: Any + Send + Sync {
    /// Human-readable component identifier.
    fn name(&self) -> &str;
}

/// Subtrait extending [`Component`] with health probes and a `Sized`-gated builder helper.
pub trait HealthChecked: Component {
    /// Returns `true` when component dependencies are healthy.
    fn is_healthy(&self) -> bool;

    /// Ergonomic `Arc` constructor excluded from the `dyn` vtable via `where Self: Sized`.
    fn into_shared(self) -> Arc<dyn HealthChecked>
    where
        Self: Sized + 'static,
    {
        Arc::new(self)
    }
}

/// Concrete cache probe implementing [`HealthChecked`].
#[derive(Debug)]
pub struct CacheProbe {
    /// Cache cluster label.
    pub cluster: &'static str,
}

impl Component for CacheProbe {
    fn name(&self) -> &str {
        self.cluster
    }
}

impl HealthChecked for CacheProbe {
    fn is_healthy(&self) -> bool {
        true
    }
}

/// Upcasts `Arc<dyn HealthChecked>` directly to `Arc<dyn Component>` and `&dyn Any` (Rust `1.86`).
///
/// # Examples
///
/// ```
/// # use tier1_traits::{CacheProbe, HealthChecked, upcast_and_downcast_cluster};
/// let probe = CacheProbe { cluster: "redis-eu" }.into_shared();
/// assert_eq!(upcast_and_downcast_cluster(probe), ("redis-eu", Some("redis-eu")));
/// ```
#[must_use]
pub fn upcast_and_downcast_cluster(
    svc: Arc<dyn HealthChecked>,
) -> (&'static str, Option<&'static str>) {
    // WHY: Rust 1.86 coerces `Arc<dyn HealthChecked>` -> `Arc<dyn Component>` and `&dyn Any`
    // directly through the embedded supertrait vtable pointer—no `as_any()` trait method needed!
    let as_component: Arc<dyn Component> = svc;
    let as_any: &dyn Any = &*as_component;
    let recovered = as_any.downcast_ref::<CacheProbe>().map(|p| p.cluster);
    (recovered.unwrap_or("unknown"), recovered)
}
```

---

## 2. Closure Bounds & Rust `1.85` Borrowing `AsyncFnMut` Callbacks

Why `F: FnMut(Req) -> Fut, Fut: Future` failed for stateful async closures prior to `1.85`: `Fut` is a fixed external type parameter on the caller, so `Fut` **could not borrow `&mut` state captured inside `F`**! Rust `1.85`'s `AsyncFn` / `AsyncFnMut` / `AsyncFnOnce` models the returned future as a lending callable output:

```rust
/// Executes an async `handler` over `items`, allowing `handler` to mutate & borrow its own captures!
///
/// # Cancel Safety
///
/// Dropping the returned future mid-iteration stops processing remaining `items`; already-awaited
/// `handler` side effects remain committed.
///
/// # Examples
///
/// ```
/// # use core::future::Future;
/// # use core::pin::pin;
/// # use core::task::{Context, Poll, Waker};
/// # use tier1_traits::run_batch_async;
/// let mut log = Vec::<String>::new();
/// let total = {
///     // `async |item|` (Rust 1.85) borrows `&mut log` across `.await` cleanly:
///     let fut = run_batch_async(&["alpha", "beta"], async |item| {
///         log.push(format!("seen:{item}"));
///         log.len()
///     });
/// #   let mut pinned = pin!(fut);
/// #   let mut cx = Context::from_waker(Waker::noop());
/// #   let Poll::Ready(res) = pinned.as_mut().poll(&mut cx) else { panic!("expected ready") };
/// #   res
/// };
/// assert_eq!(total, 3);
/// assert_eq!(log, ["seen:alpha", "seen:beta"]);
/// ```
pub async fn run_batch_async<'a, F>(items: &[&'a str], mut handler: F) -> usize
where
    F: AsyncFnMut(&'a str) -> usize,
{
    let mut acc = 0;
    for &item in items {
        acc += handler(item).await;
    }
    acc
}
```

> **Note (`Waker::noop()`):** `core::task::Waker::noop()` lets zero-dependency unit tests and doctests poll ready/synchronous `Future` adapters cleanly without pulling in a full runtime crate.

---

## 3. `const` Generics, `const { assert!(...) }` & Rust `1.89` `_` Const Inference

Validate compile-time buffer invariants inside `const { assert!(...); }` blocks so invalid `N` values fail **at compile time** (during monomorphization) rather than panicking in production:

```rust
/// Power-of-two fixed ring buffer with compile-time capacity validation.
#[derive(Debug)]
pub struct StaticRing<T, const CAP: usize> {
    slots: [Option<T>; CAP],
    head: usize,
    len: usize,
}

impl<T, const CAP: usize> StaticRing<T, CAP> {
    /// Creates an empty ring, rejecting non-power-of-two `CAP` at compile time.
    ///
    /// # Examples
    ///
    /// ```
    /// # use tier1_traits::{StaticRing, pair_chunks};
    /// let mut ring: StaticRing<u32, 4> = StaticRing::new();
    /// assert!(ring.push(10).is_ok());
    /// assert_eq!(ring.pop(), Some(10));
    /// assert_eq!(pair_chunks(&[1_u8, 2, 3, 4]), (&[[1, 2], [3, 4]][..], &[][..]));
    /// ```
    #[must_use]
    pub const fn new() -> Self {
        // WHY: `const { ... }` evaluates at compile time for every concrete `CAP`,
        // turning `StaticRing::<u32, 3>::new()` into a hard compile-time error!
        const {
            assert!(CAP > 0 && CAP.is_power_of_two(), "CAP must be a non-zero power of two");
        }
        Self {
            slots: [const { None }; CAP],
            head: 0,
            len: 0,
        }
    }

    /// Pushes `item` if space remains, returning `Err(item)` when full.
    ///
    /// # Errors
    ///
    /// Returns `Err(item)` without dropping `item` when `self.len == CAP`.
    pub fn push(&mut self, item: T) -> Result<(), T> {
        if self.len == CAP {
            return Err(item);
        }
        // Power-of-two `CAP` makes `(head + len) & (CAP - 1)` a branchless wrap mask:
        let idx = (self.head + self.len) & (CAP - 1);
        self.slots[idx] = Some(item);
        self.len += 1;
        Ok(())
    }

    /// Pops the oldest item in FIFO order.
    pub fn pop(&mut self) -> Option<T> {
        if self.len == 0 {
            return None;
        }
        let item = self.slots[self.head].take();
        self.head = (self.head + 1) & (CAP - 1);
        self.len -= 1;
        item
    }
}

impl<T, const CAP: usize> Default for StaticRing<T, CAP> {
    fn default() -> Self {
        Self::new()
    }
}

/// Splits `bytes` into 2-byte chunks using Rust `1.88` `as_chunks` + `1.89` `_` const inference.
#[must_use]
pub fn pair_chunks(bytes: &[u8]) -> (&[[u8; 2]], &[u8]) {
    // Rust 1.89 infers `_` == `2` directly from the `&[[u8; 2]]` return type!
    bytes.as_chunks::<_>()
}
```
