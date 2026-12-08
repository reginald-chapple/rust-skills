# Zero-Cost `Iterator` Pipelines, `try_fold` & Custom `ExactSizeIterator` Adapters

Distilled from **`core::iter`**, **`alloc::collections::BinaryHeap`**, and **Clippy (`needless_collect`, `iter_overeager_cloned`)**.

## 1. Pipeline Rules That Keep `Iterator` Chains Zero-Cost

1. **Filter before cloning (`clippy::iter_overeager_cloned`):** Write `items.iter().filter(|x| x.is_active()).cloned()`—putting `.cloned()` *before* `.filter()` deep-clones discarded elements!
2. **Short-circuit fallible batches with `collect::<Result<Vec<T>, E>>()`:** `Result<V, E>` implements `FromIterator<Result<T, E>>` for every `V: FromIterator<T>`. Collecting into `Result<Vec<T>, E>` stops at the **first** `Err(e)` *and* forwards the underlying iterator's `size_hint` so the `Ok` path allocates once.
3. **Prefer `try_fold` over `for` loops with fragile boolean flags:** `try_fold` compiles to tighter loop state (`Iterator::fold` specialization avoids repeated `Option` tag checks on chained adapters like `Chain`/`Flatten`).
4. **Streaming Top-$K$ in $O(N \log K)$ Memory (`BinaryHeap<Reverse<T>>`):** Never `.collect::<Vec<_>>()` + `.sort()` a million-item stream just to read the top $K$ items ($O(N \log N)$ time, $O(N)$ RAM); maintain a bounded min-heap of size $K$:

```rust
//! Bounded $O(N \log K)$ min-heap top-$K$, short-circuit `Result` collection, and `ExactSizeIterator`.

use core::cmp::Reverse;
use core::iter::FusedIterator;
use std::collections::BinaryHeap;

/// Retains the largest `k` items from an arbitrary stream using $O(k)$ memory.
///
/// # Examples
///
/// ```
/// # use tier2_collections::top_k_largest;
/// let scores = [12_u32, 99, 4, 87, 45, 101, 23];
/// assert_eq!(top_k_largest(scores, 3), vec![101, 99, 87]);
/// ```
#[must_use]
pub fn top_k_largest<T: Ord>(stream: impl IntoIterator<Item = T>, k: usize) -> Vec<T> {
    if k == 0 {
        return Vec::new();
    }
    let mut iter = stream.into_iter();
    // Seed up to `k` elements and heapify in O(k):
    let seed: Vec<Reverse<T>> = iter.by_ref().take(k).map(Reverse).collect();
    let mut min_heap = BinaryHeap::from(seed);

    for candidate in iter {
        if let Some(mut smallest_top) = min_heap.peek_mut()
            && candidate > smallest_top.0
        {
            // WHY: `PeekMut` replaces the root and sifts down in ONE O(log k) pass
            // instead of `pop()` + `push()` (two heap restructurings)!
            *smallest_top = Reverse(candidate);
        }
    }

    let mut result: Vec<T> = min_heap.into_vec().into_iter().map(|Reverse(x)| x).collect();
    result.sort_unstable_by(|a, b| b.cmp(a));
    result
}

/// Parses trimmed non-comment lines into `u64` IDs, halting immediately on the first malformed line.
///
/// # Errors
///
/// Returns the 1-based line number and raw text of the first invalid entry.
///
/// # Examples
///
/// ```
/// # use tier2_collections::parse_id_manifest;
/// assert_eq!(parse_id_manifest("# header\n 10 \n20\n"), Ok(vec![10, 20]));
/// assert_eq!(parse_id_manifest("10\nbad\n30"), Err((2, "bad")));
/// ```
pub fn parse_id_manifest(manifest: &str) -> Result<Vec<u64>, (usize, &str)> {
    manifest
        .lines()
        .enumerate()
        .map(|(idx, raw)| (idx + 1, raw.trim()))
        .filter(|(_line_no, line)| !line.is_empty() && !line.starts_with('#'))
        .map(|(line_no, line)| line.parse::<u64>().map_err(|_| (line_no, line)))
        .collect()
}
```

---

## 2. Authoring a Custom `ExactSizeIterator + FusedIterator` Adapter

Whenever you expose a custom iterator over a known-length slice or stride, implement:
- **`size_hint(&self) -> (usize, Option<usize>)`:** Without this, `Iterator::size_hint` defaults to `(0, None)`, forcing `.collect::<Vec<_>>()` to start at capacity `0` and reallocate $\log_2(N)$ times!
- **`ExactSizeIterator`:** Promises `size_hint` returns `(exact, Some(exact))`.
- **`FusedIterator`:** Promises `next()` continues returning `None` forever once exhausted.

```rust
/// Strided zero-copy slice iterator yielding every `step`-th element with exact pre-allocation hints.
#[derive(Debug, Clone)]
pub struct Strided<'a, T> {
    slice: &'a [T],
    step: usize,
}

impl<'a, T> Strided<'a, T> {
    /// Creates a strided view over `slice`.
    ///
    /// # Panics
    ///
    /// Panics if `step == 0`.
    ///
    /// # Examples
    ///
    /// ```
    /// # use tier2_collections::Strided;
    /// let view = Strided::new(&[10, 20, 30, 40, 50], 2);
    /// assert_eq!(view.len(), 3); // `ExactSizeIterator` allocates once on `.collect()`!
    /// assert_eq!(view.copied().collect::<Vec<_>>(), vec![10, 30, 50]);
    /// ```
    #[must_use]
    pub const fn new(slice: &'a [T], step: usize) -> Self {
        assert!(step > 0, "stride step must be non-zero");
        Self { slice, step }
    }
}

impl<'a, T> Iterator for Strided<'a, T> {
    type Item = &'a T;

    fn next(&mut self) -> Option<Self::Item> {
        let first = self.slice.first()?;
        // Advance by `min(step, len)` so exhaustion leaves `self.slice` empty (naturally fused):
        let advance = self.step.min(self.slice.len());
        self.slice = &self.slice[advance..];
        Some(first)
    }

    fn size_hint(&self) -> (usize, Option<usize>) {
        let exact = self.slice.len().div_ceil(self.step);
        (exact, Some(exact))
    }
}

impl<T> ExactSizeIterator for Strided<'_, T> {}
impl<T> FusedIterator for Strided<'_, T> {}
```
