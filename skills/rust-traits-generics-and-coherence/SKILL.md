---
name: rust-traits-generics-and-coherence
description: >-
  Guides Rust 2024 trait architecture, coherence/orphan rules, GATs, RPIT/RPITIT
  precise capturing, dyn Trait upcasting, closures, and const generics:
  associated types vs generic parameters, sealed and extension traits,
  monomorphization bloat de-duplication, lending GATs, Edition 2024 RPIT and
  1.87 trait use<...> bounds, Send-safe async trait methods, dyn-compatibility
  (where Self: Sized) and 1.86 supertrait upcasting, FnOnce/FnMut/Fn and 1.85
  AsyncFn* closures, and const generics with const { assert! } and 1.89 _
  inference. Use when designing traits, generic APIs, vtable plugins, async
  callbacks, or fixed-size generic containers.
---

# Rust Traits, Generics, Coherence, `dyn` Dispatch & `const` Generics

Trait-system design, coherence, opaque return types, dynamic dispatch, and generic programming rules distilled from **The Rust Reference (`items/traits`, `types/trait-object`, `types/impl-trait`)**, **Rust API Guidelines (`C-SEALED`, `C-GENERIC`)**, **Edition 2024 RPIT Capture Rules**, and **`RELEASES.md` (`1.85`–`1.100.1`)**.

> **Scope Distinction:** Use **`rust-traits-generics-and-coherence`** for trait design, orphan rules, GATs, RPIT/RPITIT `use<...>` capturing, `dyn Trait` upcasting, `Fn*`/`AsyncFn*` bounds, and `const` generics. Use **`rust-ownership-borrowing-lifetimes-and-pin`** for borrow splitting and `PhantomData` variance, **`rust-concurrency-atomics-and-async-core`** for `Send`/`Sync` concurrency primitives, and **`rust-design-patterns-and-ddd-architecture`** for Hexagonal repository/adapter crate boundaries.

## Core Trait & Generic Design Rules

### 1. Associated Types vs. Type Parameters, Coherence & Sealed Traits
- **One impl per `Self` → associated type; many impls per `Self` → generic parameter:** Use `trait Parser { type Output; }` when a parser yields one canonical output type, and `trait From<T>` when a single type converts from many inputs.
- **Keep struct definitions unbound:** Place trait bounds (`where T: Hash + Eq`) on the `impl` blocks and methods that actually use them—never on `pub struct Table<T>` unless `Drop` requires the bound!
- **Orphan rule, extension traits & sealed traits (`C-SEALED`):** Bridge foreign traits + foreign types with a `#[repr(transparent)]` local newtype. Add methods to foreign types via a local **extension trait** (`pub trait SliceExt`), and seal closed public traits behind a private supertrait (`pub trait Driver: private::Sealed`) so adding trait methods or variants later cannot break external implementors.

### 2. GATs, RPIT/RPITIT & `use<...>` Precise Capturing (`1.87` / Edition 2024)
- **Zero-copy lending with GATs:** When a yielded item borrows from `&mut self` (impossible for `Iterator::Item`), define a GAT (`type Item<'a> where Self: 'a; fn next_item(&mut self) -> Option<Self::Item<'_>>;`).
- **Precise capturing (`+ use<...>`):** Edition 2024 free functions (`-> impl Trait`) and trait methods (`1.87` RPITIT) capture **all** in-scope type, const, and lifetime parameters by default. When a returned opaque type copies/clones all needed data out of a short-lived `&'a str` argument and must remain `'static`, exclude `'a` explicitly with **`-> impl Trait + use<Self, T>`** (never write legacy `Captures<'a>` dummy traits).
- **Public `async` trait `Send` bounds:** `async fn run(&self) -> Out` in a public trait does *not* guarantee the returned future is `Send`! For multithreaded work-stealing runtimes, desugar the trait signature to **`fn run(&self) -> impl Future<Output = Out> + Send;`** so implementors and callers share a compile-checked `Send` contract.

### 3. Monomorphization Hygiene, `dyn`-Compatibility & `1.86` Supertrait Upcasting
- **De-bloat generic entrypoints:** Accept ergonomic `impl AsRef<Path>` / `impl Into<String>` at the thin public boundary, immediately delegating to a non-generic `fn inner(path: &Path)` so LLVM compiles the heavy body once instead of per caller type.
- **`dyn`-compatibility & `1.86` native upcasting:** Keep plugin/port traits `dyn`-compatible by avoiding generic methods/RPITITs (or gating helper combinators with `where Self: Sized`). Since Rust `1.86`, `&dyn Sub` / `Box<dyn Sub>` / `Arc<dyn Sub>` **upcast directly** to `&dyn Super` / `Box<dyn Super>` / `Arc<dyn Super>` (including `trait Plugin: Any` → `&dyn Any`)—never write manual `as_super()` / `as_any()` trampoline methods!

### 4. Minimal Closure Bounds (`FnOnce` / `FnMut` / `Fn` / `1.85` `AsyncFn*`)
- Demand the weakest bound needed: **`FnOnce`** (single call, may consume captures), **`FnMut`** (sequential loop/retry calls, may mutate captures), **`Fn`** (concurrent or aliased `&F` calls only).
- For async callbacks/middleware, accept **`AsyncFnMut(Req) -> Result<Resp, Err>` (`1.85`)** instead of `FnMut(Req) -> Fut`—`AsyncFnMut` lets the returned future borrow directly from the closure's captured environment across `.await`!

### 5. `const` Generics, `const { assert!(...) }` & `1.89` `_` Argument Inference
- Replace heap-allocated small vectors and magic runtime sizes with `struct Ring<T, const N: usize>`, validating compile-time capacity/alignment invariants inside **`const { assert!(N.is_power_of_two()); }`** (evaluated at monomorphization time with zero runtime branch!). Use Rust `1.89` `_` const arguments (`concat_arrays::<_, _, _>(a, b)` or `[0_u8; _]`) where the compiler can infer lengths from context.

## Trait & Generic Verification Commands

```sh
# Enforce explicit `dyn`, flag redundant bounds / over-restrictive trait signatures, and check RPIT overcaptures
cargo clippy --all-targets --all-features -- \
  -D warnings -W impl_trait_overcaptures -W clippy::trait_duplication_in_bounds \
  -W clippy::extra_unused_type_parameters
```

## References
- [Coherence, Sealed Traits, GATs & Edition 2024 `use<...>` Precise Capturing](./references/coherence-sealed-traits-gats-and-rpit-capturing.md) — Associated types vs. generics, sealed/extension traits, non-generic inner de-bloating, lending GATs, `1.87` `use<...>`, and `Send`-safe async traits.
- [`dyn`-Compatibility, `1.86` Supertrait Upcasting, `AsyncFn*` & `const` Generics](./references/dyn-compatibility-upcasting-closures-and-const-generics.md) — `dyn` rules (`where Self: Sized`), `Arc<dyn Sub>` → `Arc<dyn Super>`/`Any` upcasting, `1.85` `AsyncFnMut` borrowing closures, and `const { assert! }` + `1.89` `_` inference.
