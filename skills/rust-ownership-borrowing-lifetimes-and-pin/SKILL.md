---
name: rust-ownership-borrowing-lifetimes-and-pin
description: >-
  Guides Rust 2024 ownership, NLL borrow splitting, lifetimes, variance,
  single-threaded smart pointers, interior mutability, and Pin<P>: destructive
  moves vs Copy/Clone, deterministic Drop order (reverse locals, top-to-bottom
  struct fields, 1.91 pattern order, let _ trap, 1.100 core::mem::DropGuard),
  disjoint field/slice borrow splitting, mem::take/replace, reborrowing,
  1.89 mismatched_lifetime_syntaxes, HRTB (for<'a>), subtyping variance and
  PhantomData, Box/Cow/Rc/Weak, Cell/OnceCell/RefCell, and Pin/Unpin structural
  projection invariants. Use when solving borrow-checker or lifetime errors,
  designing zero-copy views, breaking Rc cycles, or working with Pin.
---

# Rust Ownership, Borrowing, Lifetimes, Smart Pointers & `Pin<P>`

Ownership, aliasing, region-inference, and pinning rules distilled from **The Rust Reference (`destructors`, `subtyping`)**, **The Rustonomicon (`ownership`, `hrtb`, `subtyping`, `dropck`, `phantom-data`, `borrow-splitting`)**, and **`core` (`mem::DropGuard`, `pin`, `cell`, `borrow::Cow`)** (`1.100.1`).

> **Scope Distinction:** Use **`rust-ownership-borrowing-lifetimes-and-pin`** for ownership/move/drop semantics, borrow-checker factoring, lifetimes, variance, single-threaded pointers (`Box`/`Rc`/`Cow`/`Cell`/`RefCell`), and `Pin<P>`. Use **`rust-concurrency-atomics-and-async-core`** for multi-threaded `Arc`/`Mutex`/`OnceLock`/`Send`/`Sync` and `Future` polling, **`rust-unsafe-soundness-memory-and-ffi`** for raw pointers and Tree Borrows, and **`rust-performance-allocators-and-simd`** for custom `Allocator` arenas.

## Core Ownership, Borrowing & Lifetime Rules

### 1. Destructive Moves, `Copy` Discipline & Deterministic `Drop` Order
- **Moves vs. `Copy`:** Every move is a bitwise `memcpy` that statically uninitializes the source slot. Implement `Copy` only on small, pure value types without resource identity (`Copy` and `Drop` are mutually exclusive, and removing `Copy` later is SemVer-breaking).
- **Exact `Drop` ordering:** Locals drop in **reverse declaration order**; struct, tuple, and enum fields drop in **top-to-bottom declaration order** (RFC 1857—annotate order-sensitive FFI/arena fields with `// WHY: Drop order:`); Rust `1.91` lowers pattern bindings and drops primary bindings in written source order.
- **`let _` trap & `1.100` `DropGuard`:** `let _ = guard();` drops the temporary **immediately on that line** (`let_underscore_drop`); bind `let _guard = guard();` to hold until scope exit. Use `core::mem::DropGuard::new(val, |v| rollback(v))` and `DropGuard::dismiss(guard)` (`1.100`) for transaction rollback without `mem::forget` closure-capture leaks.

### 2. NLL Borrow Splitting, Reborrowing & `mem::take` / `mem::replace`
- **Never `.clone()` purely to appease borrowck without understanding the alias conflict:** Factor hot structs so methods project disjoint fields (`&mut self.cursor` + `&self.storage`), split slices via `split_at_mut` / `split_first_mut`, or perform two-phase index/key lookup before mutation.
- **Explicit reborrowing in generics:** `&mut T` is *not* `Copy`; coercion sites implicitly reborrow (`&mut *r`), but unconstrained generic parameters (`fn use_it<R>(r: R)`) **move** `r` unless passed as `&mut *r`.
- **Owned state transitions behind `&mut T`:** Extract or advance owned enum/field state without `Option` overhead using `core::mem::take(&mut self.buf)` or `core::mem::replace(&mut self.state, next)`.

### 3. Lifetime Elision (`mismatched_lifetime_syntaxes`), HRTB & Variance
- **Make borrowed return structs visually obvious (`1.89` `mismatched_lifetime_syntaxes`):** Never hide a lifetime in a return type (`fn iter(&self) -> Iter` warns); write `fn iter(&self) -> Iter<'_>` so callers immediately see the returned value borrows `self`.
- **Variance trap on `&'a mut T`:** `&'a T` is covariant in both `'a` and `T`; `&'a mut T` is covariant in `'a` **but invariant in `T`** (so `&mut &'static str` *cannot* be passed where `&mut &'short str` is expected, preventing dangling write-back!). Encode zero-size variance/dropck markers explicitly with `PhantomData` (`PhantomData<fn(T) -> T>` for invariance without `dropck` ownership).
- **Higher-Ranked Trait Bounds (`for<'a>`):** When a closure/adapter must accept references whose lifetime is chosen *inside* the callee (e.g., borrowing a local buffer per iteration), constrain with `for<'a> FnMut(&'a [u8]) -> Result<Out, Err>`, not an outer `'a` parameter.

### 4. Smart Pointers & Single-Threaded Interior Mutability (`!Sync`)
- **`Cow<'a, B>` for read-mostly paths:** Accept or return `Cow<'a, str>` / `Cow<'a, [T]>` when 95% of inputs need zero mutation and only escaped/unaligned edge cases allocate via `.to_mut()`.
- **`Cell<T>` & `OnceCell<T>` before `RefCell<T>`:** `Cell<T>` mutates `Copy` fields (`get`/`set`/`update`) and swaps non-`Copy` fields (`take`/`replace`) with **zero runtime borrow flags and zero panic paths**. Use `OnceCell<T>` for single-init caches. Reserve `RefCell<T>` for multi-field graph borrows, drop `Ref`/`RefMut` guards before invoking callbacks, and prefer `try_borrow_mut()`.
- **Break `Rc<T>` cycles with `Rc::downgrade` (`Weak<T>`):** Parent→child owns `Rc<Child>`; child→parent holds `Weak<Parent>` upgraded transiently via `.upgrade()`.

### 5. `Pin<P>` & `Unpin` Structural Pinning Contracts
- `Pin<Ptr>` enforces address stability **only when `Ptr::Target: !Unpin`** (e.g., `async` futures or structs containing `core::marker::PhantomPinned`). Once `Pin<&mut T>` is exposed for `T: !Unpin`: (1) every byte of `T` must have `Drop::drop` run before its memory is reused/deallocated, (2) pinned fields may only be projected to `Pin<&mut Field>` (never `&mut Field` unless that field is *not* structurally pinned), and (3) `Drop::drop(&mut self)` receives plain `&mut Self`—treat `self` inside `drop` as **still pinned**!

## Ownership & Borrow Verification Commands

```sh
# Catch immediate-drop `let _`, hidden lifetime return syntax (1.89), and clone-to-appease anti-patterns
cargo clippy --all-targets --all-features -- \
  -D warnings -D mismatched_lifetime_syntaxes -D let_underscore_drop \
  -W clippy::redundant_clone -W clippy::needless_pass_by_value
```

## References
- [Moves, `Drop` Order (`DropGuard`), Borrow Splitting, HRTB & Variance](./references/moves-drop-order-borrow-splitting-and-variance.md) — `Drop` order & `1.100` `DropGuard`, NLL struct/slice splitting, `mem::take`/`replace`, `mismatched_lifetime_syntaxes`, `for<'a>` HRTBs, and the `PhantomData` variance matrix.
- [Interior Mutability (`Cell`/`OnceCell`/`RefCell`), `Cow`, `Rc`/`Weak` & `Pin<P>`](./references/interior-mutability-cow-rc-and-pin-projections.md) — Pointer/cell selection matrix, zero-alloc `Cow<'a, str>` scanner, panic-free `Cell` vs. `RefCell` guards, and sound `Pin<&mut Self>` structural projection.
