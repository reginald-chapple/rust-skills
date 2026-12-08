# `leanfran` IR Codegen & Sound Lean 4 ↔ Rust C FFI (`@[export]`, `lean-sys`, `@&` & `lean_mark_mt`)

Distilled from **Conao3 *Three Ways to Combine Lean 4 and Rust* (`leanfran v0.15`)** and **`circuit-lean-rust-ffi` (audited and hardened against `@&` refcount leaks and multithreaded `!Send` races)**.

## 1. Decision Matrix: Three Ways to Combine Lean 4 & Rust

| Approach | Source of Truth | Lean Needed by `cargo build` Consumers? | Supports `wasm32` / Pure Safe Rust? | Best Fit |
| :--- | :--- | :---: | :---: | :--- |
| **1. `Charon + Aeneas` / `Hax` / `#[leanfran::model]`** | **Rust crate** | **No** (proof-time only) | **Yes** | Proving existing Rust crypto (`Plonky3`), parsers, and `h5i`/DDD domain kernels |
| **2. `leanfran` (`lean!` / `leanfran generate`)** | **Lean 4 (`Lean.IR` → `.rs`)** | **No** (commit `.leanfran/` or `src/generated/`) | **Yes** (Linux, macOS, Wasm) | Writing verified AST simplifiers, statutory rule engines, or state machines in Lean 4 and shipping a zero-C-dep Rust crate |
| **3. `@[export]` + `lean-sys` C FFI** | **Lean 4 static lib (`lake build :static`)** | **Yes** (`elan` + `libleanshared` / `libStd.a` + C++ runtime) | No (native OS C ABI) | Calling full `Mathlib4` or existing Lean 4 engines directly without subset restrictions |

---

## 2. `leanfran` Workflow: Inline `lean!` Proofs & `#[leanfran::model]` + `proptest`

### Path A: Inline Verified Lean 4 Functions Compiled to Pure Rust (`lean!`)

```rust,ignore
// Proof terms are erased after Lean kernel verification; `.leanfran/rust/cache/` holds pure safe Rust!
leanfran::lean! {
    pub mod triangular;
    r#"
    def sumTo : Nat → Nat
      | 0 => 0
      | n + 1 => sumTo n + (n + 1)

    theorem sumTo_closed (n : Nat) : 2 * sumTo n = n * (n + 1) := by
      induction n with
      | zero => rfl
      | succ n ih => simp only [sumTo]; omega
    "#
}
```

### Path B: Differential `proptest` + Aeneas Proof Lock on Existing Rust (`#[leanfran::model]`)

- Annotate pure Rust functions with `#[leanfran::model(ensures(...))]`:
  1. `cargo test` immediately runs **`proptest`** (200 random + boundary cases) against your Lean postcondition—catching false conjectures in 1 second before spending hours on Lean proofs!
  2. `leanfran --lang rust check` runs `Charon + Aeneas`, verifies `lean/Proofs/*.lean` with the Lean 4 kernel, and records hashes in `leanfran.lock`.
  3. Gate CI with **`LEANFRAN_REQUIRE=proved cargo test`** so any PR editing a verified Rust function without updating its Lean proof fails the build!

---

## 3. Hardened Lean 4 ↔ Rust C FFI (`@[export]` + `lean-sys`)

When linking a `lake build MyPkg:static` library directly into Rust (`circuit-lean-rust-ffi` pattern), **two subtle Lean 4 C-runtime rules** must be obeyed or your Rust wrapper will leak memory and segfault under `cargo test` multithreading:

### Rule 1: Owned `(x : T)` vs. Borrowed `(x : @& T)` Reference-Count Contract

In Lean 4's `@[export]` ABI:
- **Owned parameter `(a : Expr)` (no `@&`):** The Lean callee **consumes 1 reference count** (`lean_dec` inside Lean). If your Rust `&self` wrapper retains `self.ptr`, Rust **MUST call `lean_inc(self.ptr)`** before calling the FFI function!
- **Borrowed parameter `(e : @& Expr)` (`@&` annotation!):** The Lean callee **borrows `e` without decrementing its refcount**. Rust **MUST NOT call `lean_inc(self.ptr)`** before calling a `@&` export—doing so permanently leaks 1 refcount on every call!
- **Scalar optimization (`lean_is_scalar`):** Small unboxed values (`ptr & 1 == 1`) carry no heap header; `lean_inc` / `lean_dec` check `!lean_is_scalar(ptr)`.

```lean
-- lean/ArithCircuit/FFI.lean
@[export arith_expr_add]
def mkAdd (a b : Expr) : Expr := .add a b          -- OWNED: consumes `a` and `b` (Rust MUST `lean_inc` if borrowing `&Expr`!)

@[export arith_expr_simplify]
def simplifyExpr (e : @& Expr) : Expr := e.simplify -- BORROWED (`@&`): does NOT consume `e` (Rust MUST NOT `lean_inc`!)
```

### Rule 2: Multithreaded Safety Requires `lean_mark_mt` + Per-Thread `lean_initialize_thread`

By default, newly allocated Lean heap objects have **`m_rc > 0` (single-threaded non-atomic refcount!)** and Lean uses thread-local allocator heaps:
- **Never write `unsafe impl Send for LeanExpr {}` on raw single-threaded Lean objects!** Without `lean_mark_mt`, cloning/dropping across Rust threads corrupts `m_rc` non-atomically!
- To share an immutable Lean object safely across Rust threads (`Send + Sync`):
  1. Initialize the Lean runtime once via `Once::call_once` (`lean_initialize_runtime_module()`, module `initialize_*`, `lean_io_mark_end_initialization()`).
  2. Call **`lean_mark_mt(ptr)`** before exposing `ptr` in a `Send + Sync` Rust wrapper (`lean_mark_mt` recursively flips `m_rc < 0`, activating **atomic** `fetch_add`/`fetch_sub` refcounting in `lean_inc`/`lean_dec`!).
  3. Ensure every non-main Rust OS thread that calls into Lean FFI initializes its thread-local Lean heap once via a `thread_local!` RAII guard calling **`lean_initialize_thread()`** on construction and **`lean_finalize_thread()`** on `Drop`!

```rust,ignore
use std::ptr::NonNull;
use std::sync::Once;

static LEAN_RUNTIME_INIT: Once = Once::new();

struct LeanThreadAttachment;
impl Drop for LeanThreadAttachment {
    fn drop(&mut self) {
        // SAFETY: Paired 1-to-1 with `lean_initialize_thread()` on this OS thread.
        unsafe { lean_sys::lean_finalize_thread() };
    }
}

thread_local! {
    static LEAN_TLS_GUARD: LeanThreadAttachment = {
        ensure_lean_runtime();
        // SAFETY: Global Lean runtime is initialized above before per-thread heap setup.
        unsafe { lean_sys::lean_initialize_thread() };
        LeanThreadAttachment
    };
}

pub fn ensure_lean_thread_ready() {
    LEAN_TLS_GUARD.with(|_| {});
}

/// Thread-safe (`Send + Sync`) RAII wrapper around a `lean_mark_mt`-promoted Lean 4 object.
pub struct SharedLeanExpr {
    ptr: NonNull<lean_sys::lean_object>,
}

// SAFETY: Every `SharedLeanExpr` calls `lean_mark_mt` at construction so `lean_inc`/`lean_dec`
// use atomic refcounting (`m_rc < 0`), and Lean functional values are immutable once constructed.
unsafe impl Send for SharedLeanExpr {}
unsafe impl Sync for SharedLeanExpr {}

impl SharedLeanExpr {
    /// Wraps a newly returned owned `*mut lean_object` and promotes its object graph to atomic MT refcounting.
    unsafe fn from_owned_raw(raw: *mut lean_sys::lean_object) -> Self {
        let ptr = NonNull::new(raw).expect("Lean FFI constructor returned null");
        // SAFETY: `raw` is a valid owned Lean object; `lean_mark_mt` promotes non-scalar nodes to atomic RC.
        unsafe {
            if !lean_sys::lean_is_scalar(ptr.as_ptr()) {
                lean_sys::lean_mark_mt(ptr.as_ptr());
            }
        }
        Self { ptr }
    }

    /// Calls `@[export arith_expr_simplify] def simplifyExpr (e : @& Expr) : Expr` (`@&` BORROWED — zero `lean_inc`!).
    #[must_use]
    pub fn simplify(&self) -> Self {
        ensure_lean_thread_ready();
        // SAFETY: `arith_expr_simplify` takes `@& Expr` (borrowed, 0 RC consumed) and returns a fresh owned `Expr`.
        unsafe { Self::from_owned_raw(ffi::arith_expr_simplify(self.ptr.as_ptr())) }
    }
}

impl Clone for SharedLeanExpr {
    fn clone(&self) -> Self {
        // SAFETY: `ptr` was promoted via `lean_mark_mt`, so `lean_inc` performs an atomic increment.
        unsafe { lean_sys::lean_inc(self.ptr.as_ptr()) };
        Self { ptr: self.ptr }
    }
}

impl Drop for SharedLeanExpr {
    fn drop(&mut self) {
        // SAFETY: Releases this handle's single owned reference count atomically.
        unsafe { lean_sys::lean_dec(self.ptr.as_ptr()) };
    }
}
```
