# Container Selection, `try_reserve`, `as_chunks` Slices & Zero-Alloc `HashMap` Lookups

Distilled from **`alloc::vec`**, **`alloc::collections`**, **`std::collections::HashMap`**, and **`RELEASES.md` (`1.87`, `1.88`, `1.91`, `1.100`)**.

## 1. Standard Container Selection & Cache-Locality Matrix

| Container | Lookup | Insert / Remove | Cache Locality | Choose When |
| :--- | :---: | :---: | :---: | :--- |
| **`Vec<T>`** | $O(1)$ idx / $O(\log N)$ sorted | $O(1)$ amort tail / `swap_remove` | **Best (1 slab)** | Default sequence, stacks, index-based arenas, small sorted lookup tables ($\le 64$ items) |
| **`VecDeque<T>`** | $O(1)$ idx | $O(1)$ amort **both ends** | **High (1 ring slab)** | FIFO work queues, bounded sliding windows, ring buffers (`as_slices`, `make_contiguous`) |
| **`HashMap<K, V>`** | $O(1)$ expected | $O(1)$ expected | **Good (SwissTable)** | Unordered key-value lookup > 32–64 items (`Entry` single-probe, SipHash-1-3 HashDoS-safe) |
| **`BTreeMap<K, V>`** | $O(\log N)$ | $O(\log N)$ | **Medium ($B$-node arrays)** | Ordered iteration, `range(lo..=hi)` queries, `first_key_value`/`pop_first`, deterministic output |
| **`BinaryHeap<T>`** | $O(1)$ `peek` | $O(\log N)$ (`O(N)` `from(Vec)`) | **Best (backed by `Vec`)** | Priority queues, top-$K$ selection, deadline timers (wrap in `core::cmp::Reverse` for min-heap) |

---

## 2. OOM-Safe Wire Reservation (`try_reserve_exact`), `1.100` `Vec::from_fn` & `1.88` `as_chunks`

Never pass an untrusted `u32` count from a packet straight to `Vec::with_capacity(count)`—an attacker sending `u32::MAX` triggers an immediate allocator abort! Validate via `try_reserve_exact` and decode fixed records with `as_chunks`:

```rust
//! OOM-safe `try_reserve_exact`, `1.88` `as_chunks`, `1.100` `[T]::trim_prefix`, and zero-alloc `HashMap` lookup.

use std::collections::{HashMap, TryReserveError};

/// Decodes big-endian `u32` samples after stripping a magic Sync prefix, guarding against OOM.
///
/// # Errors
///
/// Returns `Err` if trailing bytes are not a multiple of `4` or the allocator rejects capacity.
///
/// # Examples
///
/// ```
/// # use tier2_collections::{build_stride_lut, decode_u32_stream};
/// let packet = [0xAA, 0x55, 0, 0, 0, 7, 0, 0, 0, 9];
/// assert_eq!(decode_u32_stream(&packet)?, vec![7, 9]);
/// assert_eq!(build_stride_lut(4, 16), vec![0, 16, 32, 48]);
/// # Ok::<(), &'static str>(())
/// ```
pub fn decode_u32_stream(raw: &[u8]) -> Result<Vec<u32>, &'static str> {
    // Rust 1.100 `[T]::trim_prefix` strips optional framing header cleanly:
    let body = raw.trim_prefix(&[0xAA, 0x55]);

    // Rust 1.88 `as_chunks::<4>()` yields `(&[[u8; 4]], &[u8])` with zero inner bounds checks:
    let (words, remainder) = body.as_chunks::<4>();
    if !remainder.is_empty() {
        return Err("truncated 4-byte sample in stream");
    }

    let mut out = Vec::new();
    // WHY: `try_reserve_exact` returns `Result<(), TryReserveError>` instead of aborting on OOM!
    out.try_reserve_exact(words.len())
        .map_err(|_: TryReserveError| "sample buffer allocation exceeded memory")?;

    out.extend(words.iter().copied().map(u32::from_be_bytes));
    Ok(out)
}

/// Builds an index-computed lookup table in one allocation using Rust `1.100` [`Vec::from_fn`].
#[must_use]
pub fn build_stride_lut(count: usize, stride: usize) -> Vec<usize> {
    Vec::from_fn(count, |idx| idx * stride)
}
```

---

## 3. Zero-Allocation Composite `HashMap` Lookup (`Borrow<dyn Key + '_>`) & `Entry` / `extract_if`

When a `HashMap` is keyed by `(String, String)` (e.g., `(tenant, route)`), calling `map.get(&(tenant.to_owned(), route.to_owned()))` allocates **two heap `String`s on every read**! Using a trait-object `Borrow` projection gives **`0`-allocation borrowed `&str` lookups** in standard `std::collections::HashMap`:

```rust
use core::borrow::Borrow;
use core::hash::{Hash, Hasher};

/// Owned composite map key storing `(tenant, route)`.
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct RouteKey {
    /// Owning tenant slug.
    pub tenant: String,
    /// HTTP route template.
    pub route: String,
}

/// Borrowed view over `(tenant, route)` used for zero-allocation [`HashMap::get`] queries.
trait RouteKeyRef {
    fn key_parts(&self) -> (&str, &str);
}

impl RouteKeyRef for RouteKey {
    fn key_parts(&self) -> (&str, &str) {
        (&self.tenant, &self.route)
    }
}

impl RouteKeyRef for (&str, &str) {
    fn key_parts(&self) -> (&str, &str) {
        *self
    }
}

impl PartialEq for dyn RouteKeyRef + '_ {
    fn eq(&self, other: &Self) -> bool {
        self.key_parts() == other.key_parts()
    }
}

impl Eq for dyn RouteKeyRef + '_ {}

impl Hash for dyn RouteKeyRef + '_ {
    fn hash<H: Hasher>(&self, state: &mut H) {
        // INVARIANT: Must hash fields in the EXACT same order as `#[derive(Hash)]` on `RouteKey`!
        let (tenant, route) = self.key_parts();
        tenant.hash(state);
        route.hash(state);
    }
}

impl<'a> Borrow<dyn RouteKeyRef + 'a> for RouteKey {
    fn borrow(&self) -> &(dyn RouteKeyRef + 'a) {
        self
    }
}

/// Rate-counter table supporting single-probe [`HashMap::entry`], `0`-alloc lookup, and `1.88` `extract_if`.
#[derive(Debug, Default)]
pub struct RouteHits {
    counts: HashMap<RouteKey, u64>,
}

impl RouteHits {
    /// Increments hit count for `(tenant, route)`, allocating strings **only** on first sight.
    ///
    /// # Examples
    ///
    /// ```
    /// # use tier2_collections::RouteHits;
    /// let mut hits = RouteHits::default();
    /// hits.record("acme", "/v1/orders");
    /// hits.record("acme", "/v1/orders");
    /// hits.record("acme", "/health");
    /// assert_eq!(hits.get("acme", "/v1/orders"), 2);
    /// assert_eq!(hits.evict_below(2), 1); // `/health` evicted in place via `extract_if`
    /// assert_eq!(hits.get("acme", "/health"), 0);
    /// ```
    pub fn record(&mut self, tenant: &str, route: &str) {
        // Fast path: 0 heap allocations when key already exists!
        if let Some(existing) = self.counts.get_mut(&(tenant, route) as &dyn RouteKeyRef) {
            *existing += 1;
            return;
        }
        self.counts
            .entry(RouteKey {
                tenant: tenant.to_owned(),
                route: route.to_owned(),
            })
            .and_modify(|c| *c += 1)
            .or_insert(1);
    }

    /// Queries hit count for `(tenant, route)` with **zero heap allocations**.
    #[must_use]
    pub fn get(&self, tenant: &str, route: &str) -> u64 {
        let query: &dyn RouteKeyRef = &(tenant, route);
        self.counts.get(query).copied().unwrap_or(0)
    }

    /// Drains entries with fewer than `min_hits` in place (`1.88` [`HashMap::extract_if`]).
    pub fn evict_below(&mut self, min_hits: u64) -> usize {
        self.counts.extract_if(|_k, hits| *hits < min_hits).count()
    }
}
```
