---
name: rust-collections-iterators-and-slices
description: >-
  Guides Rust 2024 collection selection, pre-sizing, slice manipulation,
  zero-allocation HashMap lookups, and zero-cost Iterator pipelines: Vec
  with_capacity/try_reserve/1.100 Vec::from_fn/swap_remove, sorted slice binary
  search, 1.88 [T]::as_chunks and 1.100 trim_prefix/trim_suffix, SwissTable
  HashMap Entry API, Borrow<Q> heterogeneous lookup, HashDoS SipHash vs fast
  internal hashers, 1.87-1.91 extract_if, BTreeMap ranges, VecDeque rings,
  O(N) BinaryHeap<Reverse<T>>, Result-short-circuit collect, try_fold, and
  ExactSizeIterator size_hint. Use when choosing data structures, eliminating
  map/iterator allocations, or writing slice and streaming algorithms.
---

# Rust Collections, Slices & Zero-Cost `Iterator` Pipelines

Data-structure selection, allocation control, slice windowing, and iterator optimization distilled from **`alloc::vec`**, **`alloc::collections`**, **`std::collections::hash_map` (`hashbrown` SwissTable)**, **`core::iter`**, and **`RELEASES.md` (`1.87`–`1.100.1`)**.

> **Scope Distinction:** Use **`rust-collections-iterators-and-slices`** for stdlib containers, slice algorithms, `HashMap` lookup/hashing, and synchronous `Iterator` pipelines. Use **`rust-traits-generics-and-coherence`** for GAT lending iterators, **`rust-performance-allocators-and-simd`** for custom `std::alloc::Allocator` arenas and SoA SIMD layouts, and **`rust-strings-formatting-io-and-fs`** for UTF-8 `str`/`Path`/`OsStr` text handling.

## Core Collection, Slice & Iterator Rules

### 1. Default to `Vec<T>`, Guard Untrusted Sizes (`try_reserve`) & Reuse Capacity
- **Contiguous memory wins:** Default to `Vec<T>` (and sorted `Vec<(K, V)>` + `binary_search_by_key` for small, read-mostly tables $\le 64$ items). Avoid `LinkedList<T>`—use `VecDeque<T>` for double-ended queues and `Vec<Node>` index arenas for graphs.
- **Pre-size & survive hostile wire lengths:** Pre-allocate known sizes with `Vec::with_capacity(n)` or `Vec::from_fn(n, |idx| ...)` (`1.100`). Before reserving attacker-controlled lengths from network/file headers, call **`vec.try_reserve_exact(len)`** so impossible allocations return `Err(TryReserveError)` instead of aborting the process on OOM!
- **Reuse & prune in place:** Call `buf.clear()` across loop iterations to retain heap capacity; prune in `O(N)` single-pass via `retain` or `extract_if(.., pred)` (`1.87`), and delete unordered elements in `O(1)` via `swap_remove(i)`.

### 2. Fixed-Array Slice Chunking (`as_chunks` `1.88`) & Delimiter Trimming (`1.100`)
- **Prefer `slice.as_chunks::<N>()` (`1.88`) over `chunks_exact(N)`:** `as_chunks::<4>()` returns `(&[[T; 4]], &[T])`, giving LLVM compile-time `[T; 4]` lengths with **zero inner bounds checks** (and never risking `chunks(0)` / `windows(0)` runtime panics, flagged by `1.99` `unconditional_panic`).
- **Prefix/suffix slice hygiene:** Use `strip_prefix` / `strip_suffix` (`Option<&[T]>`) when presence alters control flow, and `[T]::trim_prefix` / `trim_suffix` (`1.100`) for idempotent framing cleanup.

### 3. `HashMap` SwissTable: `Entry` API, Zero-Alloc `Borrow<Q>` & HashDoS Safety
- **One probe per mutation:** Replace `contains_key` + `insert` with **`map.entry(key).and_modify(...).or_insert_with(...)`**, and drain matching entries in place with **`HashMap::extract_if` (`1.88`)**.
- **Zero-allocation lookups (`Borrow<Q>`):** Query `HashMap<String, V>` with `&str` and `HashMap<Vec<u8>, V>` with `&[u8]`. For composite keys (`(String, String)`), avoid `format!("{a}:{b}")` on every `.get()`—define a custom key struct + trait object `Borrow<dyn CompositeKey + '_>` (ensuring `Hash` and `Eq` match identically!).
- **HashDoS boundary:** Keep `std::collections::HashMap`'s default seeded SipHash-1-3 whenever keys originate from external clients (HTTP headers, JSON maps, query params); substitute faster unseeded hashers (`FxHash`) *only* on trusted internal IDs/ASTs.

### 4. `BTreeMap` Ranges, `VecDeque` Rings & `O(N)` `BinaryHeap<Reverse<T>>`
- Use **`BTreeMap` / `BTreeSet`** (`extract_if` in `1.91`) for ordered keys, prefix/window queries (`range(lo..=hi)`), and deterministic serialization output.
- Use **`VecDeque<T>`** for ring queues (`make_contiguous()` yields `&mut [T]` when linear slices are needed).
- **`BinaryHeap<T>` is a max-heap:** Wrap items in `core::cmp::Reverse<T>` for min-heaps (timers, Dijkstra), and construct initial heaps via **`BinaryHeap::from(vec)` (`O(N)` Floyd heapify)** rather than `N` `.push()` calls (`O(N log N)`).

### 5. Zero-Cost `Iterator` Pipelines (`Result` Short-Circuiting & `size_hint`)
- **Never `.collect::<Vec<_>>()` mid-pipeline (`clippy::needless_collect`):** Chain `.filter(...)`, `.map(...)`, `.flat_map(...)` directly into the consumer or into **`collect::<Result<Vec<T>, E>>()`**, which halts on the first `Err` without scanning remaining items.
- **Custom iterators:** Implement accurate `size_hint(&self)` (and `ExactSizeIterator` + `FusedIterator` whenever exact) so `.collect::<Vec<_>>()` performs a **single** allocation.

## Collection & Iterator Verification Commands

```sh
# Flag redundant intermediate collects, double map lookups, and sub-optimal container operations
cargo clippy --all-targets --all-features -- \
  -D warnings -W clippy::needless_collect -W clippy::map_entry \
  -W clippy::or_fun_call -W clippy::iter_overeager_cloned
```

## References
- [Container Selection, `try_reserve`, `as_chunks` Slices & Zero-Alloc `HashMap` Lookups](./references/container-selection-presizing-slices-and-hashmap-lookup.md) — Big-O/cache matrix, OOM-safe `try_reserve` + `1.100` `Vec::from_fn`, `1.88` `as_chunks`, `Entry`/`extract_if`, and zero-alloc composite `Borrow` key lookup.
- [Zero-Cost `Iterator` Pipelines, `try_fold` & Custom `ExactSizeIterator` Adapters](./references/zero-cost-iterators-try-fold-and-custom-adapters.md) — Short-circuit `collect::<Result<Vec<_>, E>>()`, `try_fold` streaming aggregation, `BinaryHeap<Reverse<T>>` top-$K$, and `size_hint`-accurate custom iterators.
