# Overflow-Safe Integer Math, IEEE-754 Floats & `From` / `TryFrom` Conversions

Distilled from **`core::num`**, **`core::convert`**, **The Rust Reference (`type-cast-expr`)**, and **Clippy Pedantic Cast/Arithmetic Lints**.

## 1. Integer Overflow Policy Matrix (Never Guess Release Behavior)

Standard `+`, `-`, `*`, `<<` panic on overflow when `debug_assertions` are enabled, **and silently wrap two's-complement in `--release`** unless `overflow-checks = true` is configured. State intent explicitly at every arithmetic site handling external data:

| Operation Family | Behavior on Overflow / Underflow | Mandatory Domain Use Case |
| :--- | :--- | :--- |
| **`checked_add` / `checked_sub` / `checked_mul` / `checked_shl`** | Returns `None` | **Untrusted wire lengths, array capacities (`rows * cols * stride`), byte offsets, financial totals** |
| **`saturating_add` / `saturating_sub` / `saturating_mul`** | Clamps at `T::MIN` or `T::MAX` | Retry backoffs, rate-limiter token buckets, pixel intensities, telemetry counters (`len.saturating_sub(1)`) |
| **`wrapping_add` / `wrapping_sub` / `Wrapping<T>`** | Modular $2^N$ two's-complement | Checksums, PRNGs, TCP/RTP sequence numbers, power-of-two ring indices |
| **`strict_add` / `strict_mul`** | **Panics unconditionally** in both debug & release | Internal invariant assertions where overflow indicates memory corruption or logic bug |
| **`overflowing_add` / `carrying_add`** | Returns `(val, bool)` | Multi-limb big-integer or fixed-point arithmetic |

---

## 2. Overflow- & Truncation-Proof Buffer Sizing (`checked_*` + `TryFrom`)

A classic vulnerability in 32-bit/Wasm targets (`usize` = 32 bits) is casting a `u64` wire length with `len as usize`, silently truncating `0x1_0000_0010` to `16` bytes before copying! Combine `TryFrom` and `checked_mul`:

```rust
//! Lossless/fallible numeric conversions and overflow-checked buffer sizing.

/// Errors returned when validating matrix buffer dimensions from wire headers.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LayoutError {
    /// Dimension or byte size exceeded target `usize` or overflowed multiplication.
    SizeOverflow,
    /// Allocation exceeded configured safety ceiling.
    ExceedsLimit {
        /// Computed total byte count.
        bytes: usize,
        /// Configured byte ceiling.
        max_bytes: usize,
    },
}

/// Computes validated total byte size for a `rows × cols` grid of `elem_size`-byte elements.
///
/// Uses [`usize::try_from`] (zero `as` casts) and [`usize::checked_mul`] so 32-bit/Wasm
/// and 64-bit targets both reject overflow deterministically.
///
/// # Errors
///
/// - Returns [`LayoutError::SizeOverflow`] if `rows` or `cols` exceeds `usize::MAX` or `rows * cols * elem_size` overflows.
/// - Returns [`LayoutError::ExceedsLimit`] if total bytes exceed `max_bytes`.
///
/// # Examples
///
/// ```
/// # use tier1_types::{LayoutError, checked_grid_bytes};
/// assert_eq!(checked_grid_bytes(16, 32, 4, 4096)?, 2048);
/// assert_eq!(checked_grid_bytes(u64::MAX, 2, 4, 4096), Err(LayoutError::SizeOverflow));
/// assert_eq!(
///     checked_grid_bytes(64, 64, 4, 4096),
///     Err(LayoutError::ExceedsLimit { bytes: 16384, max_bytes: 4096 })
/// );
/// # Ok::<(), LayoutError>(())
/// ```
pub fn checked_grid_bytes(
    rows: u64,
    cols: u64,
    elem_size: usize,
    max_bytes: usize,
) -> Result<usize, LayoutError> {
    let r = usize::try_from(rows).map_err(|_| LayoutError::SizeOverflow)?;
    let c = usize::try_from(cols).map_err(|_| LayoutError::SizeOverflow)?;
    let bytes = r
        .checked_mul(c)
        .and_then(|cells| cells.checked_mul(elem_size))
        .ok_or(LayoutError::SizeOverflow)?;

    if bytes > max_bytes {
        return Err(LayoutError::ExceedsLimit { bytes, max_bytes });
    }
    Ok(bytes)
}
```

---

## 3. Banning Lossy `as` Casts & Taming IEEE-754 Floats

| Dangerous `as` Cast | Hidden Behavior | Safe Rust 2024 Replacement |
| :--- | :--- | :--- |
| `x_u64 as u32`, `x_usize as u16` | Silently drops upper bits | `u32::try_from(x_u64)?` |
| `x_i32 as usize`, `x_i64 as u64` | Negative values wrap to `usize::MAX - ...` (`cast_sign_loss`) | `usize::try_from(x_i32)?` (rejects `< 0`!) or `x_i32.unsigned_abs()` |
| `x_u16 as u64`, `x_u8 as usize` | Safe today, **breaks silently if source type widens during refactor** | `u64::from(x_u16)`, `usize::from(x_u8)` (compile error if `x` widens past target!) |
| `x_u64 as f64` | Loses integer precision above $2^{53}$ (`cast_precision_loss`) | Document precision trade-off or check `u32::try_from` → `f64::from(u32_val)` |
| `x_f64 as u64` | Saturates out-of-range values; **`NaN as u64 == 0`**! | Validate `x.is_finite()`, `.round()`, range `[0.0, u64::MAX as f64)`, then convert |

### Finite Float Newtype & Total-Order Sorting (`f64::total_cmp`)

Never call `.sort_by(|a, b| a.partial_cmp(b).unwrap())`—a single `NaN` crashes the process! Either sort raw floats with `f64::total_cmp` (`-NaN < -inf < ... < -0.0 < +0.0 < ... < +inf < +NaN`), or validate finiteness once at construction:

```rust
use core::cmp::Ordering;

/// Validated finite `f64` (`!is_nan() && !is_infinite()`) implementing full [`Ord`].
#[repr(transparent)]
#[derive(Debug, Clone, Copy)]
pub struct FiniteF64(f64);

impl FiniteF64 {
    /// Wraps `val` after rejecting `NaN` and `±infinity`, canonicalizing `-0.0` to `+0.0`.
    ///
    /// # Errors
    ///
    /// Returns `Err("value must be finite")` if `!val.is_finite()`.
    ///
    /// # Examples
    ///
    /// ```
    /// # use tier1_types::FiniteF64;
    /// let mut scores = [FiniteF64::try_new(3.5)?, FiniteF64::try_new(-0.0)?, FiniteF64::try_new(1.2)?];
    /// scores.sort();
    /// assert_eq!(scores.map(FiniteF64::get), [0.0, 1.2, 3.5]);
    /// assert!(FiniteF64::try_new(f64::NAN).is_err());
    /// # Ok::<(), &'static str>(())
    /// ```
    pub fn try_new(val: f64) -> Result<Self, &'static str> {
        if !val.is_finite() {
            return Err("value must be finite");
        }
        // WHY: Canonicalizing `-0.0 + 0.0 == +0.0` ensures `PartialEq` (`-0.0 == +0.0`)
        // agrees with `f64::total_cmp` (`-0.0 < +0.0`), upholding `Eq` + `Ord` consistency!
        Ok(Self(if val == 0.0 { 0.0 } else { val }))
    }

    /// Returns the guaranteed-finite `f64`.
    #[must_use]
    pub const fn get(self) -> f64 {
        self.0
    }
}

impl PartialEq for FiniteF64 {
    fn eq(&self, other: &Self) -> bool {
        self.0.total_cmp(&other.0) == Ordering::Equal
    }
}

impl Eq for FiniteF64 {}

impl PartialOrd for FiniteF64 {
    fn partial_cmp(&self, other: &Self) -> Option<Ordering> {
        Some(self.cmp(other))
    }
}

impl Ord for FiniteF64 {
    fn cmp(&self, other: &Self) -> Ordering {
        self.0.total_cmp(&other.0)
    }
}
```
