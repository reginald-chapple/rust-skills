# Moves, `Drop` Order (`DropGuard`), Borrow Splitting, HRTB & Variance

Distilled from **The Rust Reference (`destructors`, `subtyping`)**, **The Rustonomicon (`ownership`, `borrow-splitting`, `hrtb`, `subtyping`, `dropck`, `phantom-data`)**, and **`RELEASES.md` (`1.89`, `1.91`, `1.98`, `1.100`)**.

## 1. Deterministic `Drop` Order & Rust 1.100 `core::mem::DropGuard`

| Scope / Aggregate Construct | Exact `Drop` Execution Order | Critical Trap to Avoid |
| :--- | :--- | :--- |
| **Local `let` bindings** | **Reverse** declaration order (LIFO, matching C++ stack unwind) | `let _ = lock();` drops **immediately** on that line (`let_underscore_drop`); write `let _guard = lock();` |
| **`struct` / tuple / `enum` fields** | **Top-to-bottom** declaration order (**opposite** of C++ member destruction!) | Declare child FFI handles/views **above** the parent context/allocator slab they reference |
| **Destructured patterns (`1.91+`)** | Lowered and dropped based on written primary-binding order | Avoid relying on obscure sub-pattern evaluation side effects |
| **`ManuallyDrop<T>` / `mem::forget`** | **Never** dropped automatically (safe in Rust—leaking is not UB, so never rely on `Drop` running for soundness!) | `mem::forget(guard)` leaks *everything* inside `guard`; use `DropGuard::dismiss(guard)` (`1.100`) instead |

### Transaction Rollback Guard with `core::mem::DropGuard` (`1.100`)

```rust
//! Deterministic rollback via `core::mem::DropGuard` and NLL borrow splitting.

use core::mem::DropGuard;

/// Executes `step` on `counter`, rolling back to the initial value on early `Err` or unwind.
///
/// # Errors
///
/// Propagates any error returned by `step` after restoring `*counter`.
///
/// # Examples
///
/// ```
/// # use tier1_ownership::transactional_update;
/// let mut balance = 100_u64;
/// assert!(transactional_update(&mut balance, |b| { *b += 50; Err("abort") }).is_err());
/// assert_eq!(balance, 100); // rolled back automatically
///
/// transactional_update(&mut balance, |b| { *b += 25; Ok(()) })?;
/// assert_eq!(balance, 125); // committed via `DropGuard::dismiss`
/// # Ok::<(), &'static str>(())
/// ```
pub fn transactional_update<E>(
    counter: &mut u64,
    step: impl FnOnce(&mut u64) -> Result<(), E>,
) -> Result<(), E> {
    let snapshot = *counter;
    // WHY: `DropGuard` derefs to `&mut u64` during `step` and restores `snapshot` if `?`
    // exits early or `step` unwinds, while `DropGuard::dismiss` cancels rollback cleanly.
    let mut guarded = DropGuard::new(counter, move |target| {
        *target = snapshot;
    });
    step(&mut guarded)?;
    let _committed: &mut u64 = DropGuard::dismiss(guarded);
    Ok(())
}
```

---

## 2. NLL Borrow Splitting, `mem::replace` & `1.89` `mismatched_lifetime_syntaxes`

When `&mut self.helper()` conflicts with an active `&self.field` borrow, **methods lock the entire `self` signature**. Split state across disjoint fields or sub-structs, and always annotate borrowed return structs with `'_` (`mismatched_lifetime_syntaxes`):

```rust
use core::mem;

/// Read-only dictionary paired with mutable emission statistics for disjoint field borrows.
#[derive(Debug, Default)]
pub struct PacketCodec {
    dictionary: Vec<String>,
    emitted_bytes: u64,
}

/// Borrowed view over a dictionary entry (`'_` visible at call sites per `1.89` lint).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DictEntry<'a> {
    /// Entry index in the codec table.
    pub id: usize,
    /// Borrowed symbol text.
    pub symbol: &'a str,
}

impl PacketCodec {
    /// Appends a symbol and returns its borrowed [`DictEntry<'_>`].
    pub fn intern(&mut self, symbol: impl Into<String>) -> DictEntry<'_> {
        let id = self.dictionary.len();
        self.dictionary.push(symbol.into());
        DictEntry {
            id,
            symbol: &self.dictionary[id],
        }
    }

    /// Borrows `self.dictionary` immutably while mutating `self.emitted_bytes` simultaneously.
    ///
    /// # Examples
    ///
    /// ```
    /// # use tier1_ownership::PacketCodec;
    /// let mut codec = PacketCodec::default();
    /// let id = codec.intern("PING").id;
    /// assert_eq!(codec.encode_and_account(id), Some("PING"));
    /// assert_eq!(codec.take_emitted_bytes(), 4);
    /// assert_eq!(codec.take_emitted_bytes(), 0);
    /// ```
    pub fn encode_and_account(&mut self, id: usize) -> Option<&str> {
        // WHY: Direct field projections (`&self.dictionary` + `&mut self.emitted_bytes`)
        // prove disjointness to NLL without cloning the symbol string.
        let sym = self.dictionary.get(id)?.as_str();
        self.emitted_bytes += sym.len() as u64;
        Some(sym)
    }

    /// Atomically extracts accumulated byte count and resets it to `0` via [`mem::take`].
    pub fn take_emitted_bytes(&mut self) -> u64 {
        mem::take(&mut self.emitted_bytes)
    }
}
```

---

## 3. Subtyping Variance, `PhantomData` & Higher-Ranked Trait Bounds (`for<'a>`)

`'long: 'short` means `'long` is a **subtype** of `'short` (any `'long` reference works where `'short` is expected). Know how type constructors transform variance:

| Type Constructor / Marker | Variance in `'a` | Variance in `T` | `dropck` Owns `T`? | Primary Use Case |
| :--- | :---: | :---: | :---: | :--- |
| **`&'a T`** | Covariant | Covariant | No | Shared immutable borrow |
| **`&'a mut T`** | Covariant | **Invariant** | No | Exclusive mutable borrow (blocks writing short-lived refs into `'static` slots) |
| **`Box<T>` / `Vec<T>` / `NonNull<T>`** | — | Covariant | Yes (`Box`/`Vec`), No (`NonNull`) | Owned heap pointers (`NonNull<T>` is covariant unlike `*mut T`!) |
| **`Cell<T>` / `UnsafeCell<T>` / `*mut T`** | — | **Invariant** | No (`*mut T`) | Interior mutability & raw mutable aliasing |
| **`PhantomData<T>`** | — | Covariant | **Yes** (may access `T` in `Drop`) | Raw-pointer container that owns and drops `T` |
| **`PhantomData<fn() -> T>`** | — | Covariant | **No** | Covariant typed handle without `dropck` ownership |
| **`PhantomData<fn(T) -> T>`** | — | **Invariant** | **No** | Invariant branded token/handle ID without `dropck` |
| **`PhantomData<&'a T>` / `PhantomData<&'a mut T>`** | Covariant | Covariant / **Invariant** | **No** | Zero-size lifetime-bound FFI slice/cursor views |

### HRTB (`for<'a>`) When the Callee Owns the Scratch Buffer

```rust
/// Feeds a stack scratch line into `decoder` without leaking borrows outside each call.
///
/// # Errors
///
/// Propagates any parse error returned by `decoder`.
///
/// # Examples
///
/// ```
/// # use tier1_ownership::decode_trimmed_frame;
/// let first_word = decode_trimmed_frame(b"  OK 200  ", |line| {
///     line.split_whitespace().next().ok_or("empty")
/// })?;
/// assert_eq!(first_word, "OK");
/// # Ok::<(), &'static str>(())
/// ```
pub fn decode_trimmed_frame<F, E>(raw: &[u8], mut decoder: F) -> Result<String, E>
where
    // WHY: `scratch` lives inside `decode_trimmed_frame`, so no caller-chosen `'a` can name it;
    // `for<'a>` proves `decoder` works for ANY transient borrow lifetime `'a` and returns owned data.
    F: for<'a> FnMut(&'a str) -> Result<&'a str, E>,
{
    let scratch = String::from_utf8_lossy(raw);
    let token = decoder(scratch.trim())?;
    Ok(token.to_owned())
}
```
