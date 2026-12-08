# Coherence, Sealed Traits, GATs & Edition 2024 `use<...>` Precise Capturing

Distilled from **Rust API Guidelines (`C-SEALED`, `C-GENERIC`)**, **The Rust Edition Guide (`rpit-lifetime-capture`)**, and **`RELEASES.md` (`1.87`, `1.100`)**.

## 1. Associated Types vs. Generic Parameters & Sealed/Extension Traits

| Design Question | Choose Associated Type (`type Out;`) | Choose Generic Parameter (`trait Op<Rhs>`) |
| :--- | :--- | :--- |
| How many impls exist for one concrete `Self`? | **At most 1** (`Iterator::Item`, `Future::Output`) | **1 or many** (`From<u8>` and `From<u16>` on `u32`, `Add<Meters>`) |
| Caller ergonomics | Zero turbofish (`iter.next()`) | Caller or return context must disambiguate `T` |
| `dyn` trait usage | Requires specifying `dyn Trait<Out = Foo>` | Requires specifying `dyn Op<Bar>` |

### Sealed Trait (`C-SEALED`) + Non-Generic Inner De-Bloating Pattern

```rust
//! Sealed trait hierarchy, GAT lending cursor, and `1.87` `use<...>` precise capturing.

mod private {
    pub trait Sealed {}
}

/// Closed checksum algorithm family—external callers can invoke it, never implement it.
pub trait Checksum: private::Sealed {
    /// Digest output type.
    type Digest: Copy + Eq;

    /// Computes digest over `bytes`.
    #[must_use]
    fn digest(bytes: &[u8]) -> Self::Digest;
}

/// Fast XOR-fold checksum implementation.
pub struct Xor8;
impl private::Sealed for Xor8 {}

impl Checksum for Xor8 {
    type Digest = u8;

    fn digest(bytes: &[u8]) -> u8 {
        bytes.iter().copied().fold(0_u8, |acc, b| acc ^ b)
    }
}

/// Computes a tagged frame checksum while avoiding monomorphization bloat across `AsRef<[u8]>` callers.
///
/// # Examples
///
/// ```
/// # use tier1_traits::{Xor8, tagged_digest};
/// assert_eq!(tagged_digest::<Xor8>(b"AB"), tagged_digest::<Xor8>(Vec::from(*b"AB")));
/// ```
#[must_use]
pub fn tagged_digest<C: Checksum>(payload: impl AsRef<[u8]>) -> C::Digest {
    // WHY: Thin generic shim converts `impl AsRef<[u8]>` (`&[u8]`, `Vec<u8>`, `&str`, `[u8; N]`)
    // immediately so `inner` is monomorphized per `C`, NOT per `C × PayloadType`!
    fn inner<C: Checksum>(bytes: &[u8]) -> C::Digest {
        C::digest(bytes)
    }
    inner::<C>(payload.as_ref())
}
```

---

## 2. Generic Associated Types (GATs) for Zero-Copy Lending Streams

Standard `Iterator::next(&mut self) -> Option<Self::Item>` forbids `Self::Item` from borrowing `self` (because callers can hold multiple yielded items simultaneously). Use a GAT whenever each advance mutates and lends an internal scratch buffer:

```rust
/// Zero-allocation lending reader whose yielded window borrows `&mut self`.
pub trait LendingWindow {
    /// Borrowed item tied to the duration of a single `next_window` borrow.
    type Window<'a>
    where
        Self: 'a;

    /// Advances internal state and lends the current window until the next call.
    fn next_window(&mut self) -> Option<Self::Window<'_>>;
}

/// Rolling in-place byte normalizer reusing a single fixed scratch array.
pub struct UpperWindow<'src> {
    source: &'src [u8],
    pos: usize,
    scratch: [u8; 4],
}

impl<'src> UpperWindow<'src> {
    /// Wraps `source` for 4-byte chunked ASCII uppercasing without heap allocation.
    #[must_use]
    pub const fn new(source: &'src [u8]) -> Self {
        Self {
            source,
            pos: 0,
            scratch: [0; 4],
        }
    }
}

impl LendingWindow for UpperWindow<'_> {
    type Window<'a>
        = &'a [u8]
    where
        Self: 'a;

    fn next_window(&mut self) -> Option<Self::Window<'_>> {
        if self.pos >= self.source.len() {
            return None;
        }
        let remain = &self.source[self.pos..];
        let len = remain.len().min(self.scratch.len());
        for (dst, &src) in self.scratch[..len].iter_mut().zip(&remain[..len]) {
            *dst = src.to_ascii_uppercase();
        }
        self.pos += len;
        Some(&self.scratch[..len])
    }
}
```

---

## 3. Edition 2024 RPIT & Rust `1.87` Trait `use<...>` Precise Capturing + `Send` Futures

In Edition 2024 (and in all trait RPITITs), `-> impl Trait` captures **every** lifetime in scope—even if the returned iterator/future copied all data it needed! Use `+ use<...>` (`1.87` stabilized `use<...>` inside traits!) to drop unused input lifetimes, and desugar public `async fn` trait methods to `+ Send` futures when targeting multi-threaded executors:

```rust
use core::future::Future;

/// Repository trait with `Send`-guaranteed async futures and `1.87` `use<Self>` precise capturing.
pub trait KeyStore: Send + Sync {
    /// Prefix-matches `prefix` eagerly, returning an iterator that **does not** borrow `prefix`!
    ///
    /// # Examples
    ///
    /// ```
    /// # use tier1_traits::{KeyStore, StaticStore};
    /// let store = StaticStore;
    /// let iter = {
    ///     let short_lived_prefix = String::from("usr:");
    ///     // WHY `use<Self>` matters: `iter` outlives `short_lived_prefix`!
    ///     store.matching_ids(&short_lived_prefix)
    /// };
    /// assert_eq!(iter.collect::<Vec<_>>(), vec![101, 102]);
    /// ```
    fn matching_ids(&self, prefix: &str) -> impl Iterator<Item = u64> + use<Self>;

    /// Fetches a record in a multi-threaded executor (`+ Send` enforced on the returned `Future`).
    fn fetch_count(&self, id: u64) -> impl Future<Output = Option<u64>> + Send;
}

/// Stateless demo store implementing [`KeyStore`].
pub struct StaticStore;

impl KeyStore for StaticStore {
    // WHY (`E0799`): In a `trait` header `Self` is a generic parameter (`use<Self>`), whereas in
    // a concrete `impl` block `Self` is a type alias—write `use<>` (or `use<T>` on generic types)!
    fn matching_ids(&self, prefix: &str) -> impl Iterator<Item = u64> + use<> {
        let matched = prefix == "usr:";
        let ids: &[u64] = if matched { &[101, 102] } else { &[] };
        ids.iter().copied()
    }

    // `async fn` in the `impl` cleanly satisfies the trait's `-> impl Future<...> + Send` contract:
    async fn fetch_count(&self, id: u64) -> Option<u64> {
        (id > 0).then_some(id * 10)
    }
}
```
