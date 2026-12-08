# Idiomatic Rust Patterns: Builders, On-Stack `dyn`, `mem::replace`, Fold & Anti-Patterns

Distilled from **Rust Design Patterns (`rust-unofficial/patterns` §§2–4)** and **Williams's *Design Patterns and Best Practices in Rust* (Ch. 2–12)**.

## 1. GoF OOP Pattern → Idiomatic Rust 2024 Translation Matrix

| Classic OOP Pattern / Habit | Idiomatic Rust 2024 Equivalent | Anti-Pattern Trap to Avoid |
| :--- | :--- | :--- |
| **Inheritance / Template Method** | Trait default methods + composition (or closed `enum`) | **`Deref` polymorphism (`§4.3`)**: implementing `Deref<Target = Base>` on a non-pointer struct |
| **Observer / Shared Mutable Graph** | Bounded channels (`mpsc`), callbacks, or arena `SlotKey` IDs | **`Rc<RefCell<Node>>` soup (`ch3`)** causing runtime `BorrowMutError` panics & cycles |
| **Strategy / Policy** | Generic type param `S: RetryPolicy` (static) or `&dyn RetryPolicy` | Over-boxing stateless strategies that compile to 0 bytes as ZST generics |
| **State Machine** | Owned sum type `enum State` (`mem::replace`) or compile-time Typestate | Boolean flags + `Option` fields that permit illegal combinations |
| **Builder** | `&mut Self` (reusable) or Typestate `Builder<S>` (compile-time required args) | Two-phase `new()` + `init()` leaving half-initialized objects valid |
| **AST Visitor / Transformer** | Immutable `Visitor` (`&Node`) or consuming `Fold` (`Node -> Node`) | Spreading recursive mutation logic across 15 coupled methods |

---

## 2. Owned Enum State Transitions (`mem::replace`), On-Stack `dyn` & Consumed-Arg Error Recovery

When advancing an `enum` behind `&mut self`, you cannot move an owned `Vec` or `String` directly out of `*self` unless you leave a valid value in its place. `core::mem::replace` (or `mem::take` when `#[derive(Default)]` exists) performs that transition with **zero heap cloning**:

```rust
//! Owned-enum `mem::replace` transitions, consumed-value error recovery, on-stack `dyn`, and `Fold`.

use core::mem;
use std::io::Write;

/// Error returning an unconsumed `T` back to the caller on transient failure (`§2.15`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Rejected<T> {
    /// Original value preserved untouched so caller can retry without cloning upfront.
    pub value: T,
    /// Rejection reason.
    pub reason: &'static str,
}

/// Batching job lifecycle advancing owned buffers via [`mem::replace`] with zero `.clone()`!
#[derive(Debug, Default, PartialEq, Eq)]
pub enum BatchStage {
    /// Empty or post-flush idle state.
    #[default]
    Idle,
    /// Accumulating items prior to sealing.
    Collecting(Vec<String>),
    /// Sealed batch ready for downstream transmission.
    Sealed {
        /// Immutable finalized batch items.
        items: Box<[String]>,
    },
}

impl BatchStage {
    /// Transitions `Collecting(items)` -> `Sealed { items }` in place without cloning strings!
    ///
    /// # Errors
    ///
    /// Returns `Err("cannot seal empty or already-sealed batch")` leaving `self` valid.
    ///
    /// # Examples
    ///
    /// ```
    /// # use tier4_ddd_patterns::BatchStage;
    /// let mut stage = BatchStage::Collecting(vec![String::from("job-1"), String::from("job-2")]);
    /// stage.seal()?;
    /// assert!(matches!(stage, BatchStage::Sealed { ref items } if items.len() == 2));
    /// # Ok::<(), &'static str>(())
    /// ```
    pub fn seal(&mut self) -> Result<(), &'static str> {
        // WHY: `mem::take` swaps `*self` with `BatchStage::Idle` temporarily so we own `Vec<String>` by value!
        match mem::take(self) {
            Self::Collecting(items) if !items.is_empty() => {
                *self = Self::Sealed {
                    items: items.into_boxed_slice(),
                };
                Ok(())
            }
            other => {
                *self = other; // Restore original state cleanly on failure!
                Err("cannot seal empty or already-sealed batch")
            }
        }
    }
}

/// Attempts to accept `payload`, returning ownership inside [`Rejected<String>`] when capacity is `0`.
///
/// # Errors
///
/// Returns [`Rejected`] containing the unconsumed `payload` when `slots_remaining == 0`.
pub fn try_accept_payload(payload: String, slots_remaining: usize) -> Result<usize, Rejected<String>> {
    if slots_remaining == 0 {
        return Err(Rejected {
            value: payload,
            reason: "no slots remaining",
        });
    }
    Ok(payload.len())
}

/// Demonstrates zero-`Box` **on-stack dynamic dispatch (`§2.8`)** across distinct concrete `Write` sinks.
///
/// # Errors
///
/// Propagates `std::io::Error` from the chosen stack sink.
///
/// # Examples
///
/// ```
/// # use tier4_ddd_patterns::format_tag_on_stack_dyn;
/// assert_eq!(format_tag_on_stack_dyn(true, "ok")?, b"[UPPER:OK]");
/// assert_eq!(format_tag_on_stack_dyn(false, "ok")?, b"[raw:ok]");
/// # Ok::<(), std::io::Error>(())
/// ```
pub fn format_tag_on_stack_dyn(uppercase: bool, tag: &str) -> std::io::Result<Vec<u8>> {
    let mut out = Vec::with_capacity(16);
    // Deferred stack bindings: only ONE branch initializes its concrete adapter, with ZERO `Box<dyn Write>`!
    let (mut direct_sink, mut cursor_sink);
    let writer: &mut dyn Write = if uppercase {
        direct_sink = &mut out;
        &mut direct_sink
    } else {
        cursor_sink = std::io::Cursor::new(&mut out);
        &mut cursor_sink
    };

    if uppercase {
        write!(writer, "[UPPER:{}]", tag.to_ascii_uppercase())?;
    } else {
        write!(writer, "[raw:{tag}]")?;
    }
    Ok(out)
}
```

---

## 3. Functional `Fold` AST Rewriting Pattern (`§3.2.2`)

Instead of mutating tree pointers through `Rc<RefCell<Expr>>`, consume an owned tree via a `Fold` trait that maps constants/subtrees cleanly into a new tree:

```rust
/// Arithmetic expression tree transformed cleanly without interior mutability.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Expr {
    /// Constant integer literal.
    Lit(i64),
    /// Sum of two sub-expressions.
    Add(Box<Expr>, Box<Expr>),
}

/// Constant-folds `Add(Lit(a), Lit(b))` -> `Lit(a + b)` bottom-up by value.
///
/// # Examples
///
/// ```
/// # use tier4_ddd_patterns::{Expr, fold_constants};
/// let ast = Expr::Add(Box::new(Expr::Lit(20)), Box::new(Expr::Lit(22)));
/// assert_eq!(fold_constants(ast), Expr::Lit(42));
/// ```
#[must_use]
pub fn fold_constants(expr: Expr) -> Expr {
    match expr {
        Expr::Lit(n) => Expr::Lit(n),
        Expr::Add(lhs, rhs) => match (fold_constants(*lhs), fold_constants(*rhs)) {
            (Expr::Lit(a), Expr::Lit(b)) => Expr::Lit(a.saturating_add(b)),
            (l, r) => Expr::Add(Box::new(l), Box::new(r)),
        },
    }
}
```
