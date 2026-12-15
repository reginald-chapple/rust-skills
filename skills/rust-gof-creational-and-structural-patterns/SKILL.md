---
name: rust-gof-creational-and-structural-patterns
description: >-
  Guides idiomatic Rust Edition 2024 (rustc 1.100.1) Gang-of-Four creational
  and structural design patterns using static dispatch by default and explicit
  dynamic dispatch only at runtime boundaries: Static Creation Methods, Simple
  & Factory Method, multi-crate Abstract Factory (associated types vs.
  Box<dyn>), GoF Director + trait Builder for multi-representation outputs,
  Clone & dyn Prototype (clone_box), Edition 2024 Singleton replacements
  (root-DI, const Mutex, std::sync::OnceLock/LazyLock without static mut),
  orphan-rule Adapter, M+N Bridge, Composite (enum vs. Box<dyn>), zero-cost
  generic Decorator vs. rate-limiting/caching Proxy, atomic Facade, and
  zero-clone-hit Arc/handle-interned Flyweight caches. Use when structuring
  Rust object construction, multi-backend abstractions, middleware wrappers,
  recursive trees, or memory-shared caches.
---

# Rust GoF Creational & Structural Design Patterns (Edition 2024)

Static-dispatch-first Rust 2024 adaptations of the classic GoF **creational** and **structural** patterns distilled from **Fadeev's *Design Patterns in Rust* (`refs/design-patterns-rust`)**, modernized to `rustc 1.100.1` (`std::sync::OnceLock` / `LazyLock`, zero `unwrap()`, zero `static mut`).

> **Scope Distinction:** Use **`rust-gof-creational-and-structural-patterns`** for object creation families, multi-representation builders, safe globals, wrappers, trees, and memory-sharing caches. Use **`rust-gof-behavioral-and-ownership-patterns`** for Top-Down Ownership `Mediator`, undoable `Command`, `Memento`, `Observer`, `State`, `Chain of Responsibility`, `Strategy`, `Template Method`, and `Visitor`. Use **`rust-design-patterns-and-ddd-architecture`** for Rust anti-pattern elimination, Typestate builders, `mem::take` enum transitions, and Hexagonal / DDD `UnitOfWork`.

## Core Engineering Rules

1. **Default to Static Dispatch for Creational & Structural Patterns:**
   - Express **Factory Method** and **Abstract Factory** with associated types (`type Button: Button;`) and `impl Factory` so the compiler monomorphizes and inlines product families with zero heap allocation. Switch to `Box<dyn Product>` (`GuiFactoryDynamic`) only when the concrete family is chosen from runtime config, plugins, or heterogeneous collections.
2. **Distinguish GoF `Director + trait Builder` from Single-Struct Fluent/Typestate Builders:**
   - Use `&mut Self` or Typestate builders for configuring one complex struct; use **GoF `trait Builder { type Output; }`** + `Director` when **one construction recipe** must emit **multiple unrelated product types** (e.g., an executable `Pipeline` vs. an audit `ExecutionPlan`).
3. **Never Port OOP `Singleton` with `static mut` or Legacy Crates:**
   - Edition 2024 denies references to `static mut` (`static_mut_refs`). Prefer **root-level dependency injection** created in `main()` and passed down by `&T` / `&mut T`. When a true process-wide facade is justified (e.g., global logging/telemetry), use **`const Mutex::new`**, **`std::sync::LazyLock`**, or **`std::sync::OnceLock<Box<dyn Trait + Send + Sync>>`**—never `lazy_static!` or `once_cell` in new std code.
4. **Match Structural Wrappers to Intent (`Adapter` vs. `Bridge` vs. `Decorator` vs. `Proxy` vs. `Facade`):**
   - **Adapter** translates an incompatible foreign interface (respecting Rust's Orphan Rule via a newtype wrapper). **Bridge** splits orthogonal hierarchies (`Abstraction<D: Device>`) into `M + N` types. **Decorator** stacks composable generic layers (`BufReader<R>`, `Layer<S>`). **Proxy** preserves the exact trait to add rate-limiting, caching, or lazy init. **Facade** orchestrates subsystems atomically—always validate all preconditions *before* mutating state.
5. **Choose `enum` vs. `Box<dyn>` for `Composite` and Intern Zero-Clone-Hit `Flyweight`s:**
   - Use a recursive `enum` for closed tree node sets; use `Vec<Box<dyn Component>>` only for open plugin hierarchies. In **Flyweight** caches, separate immutable shared *intrinsic* state from per-instance *extrinsic* coordinates, using `HashMap`/`HashSet` lookup before allocating `Arc<Intrinsic>` (or `u32` interner handles) so cache hits allocate zero bytes.

## Verification Commands

```sh
CARGO_BUILD_WARNINGS=deny cargo clippy --all-targets --all-features -- \
  -D warnings -D clippy::unwrap_used -D clippy::indexing_slicing
RUSTDOCFLAGS="-D warnings" cargo test --doc
```

## Reference Guides

- **[Creational Patterns: Factories, Director Builders, Prototypes & Edition 2024 Safe Globals](./references/creational-factories-builders-prototypes-and-safe-globals.md)** — Decision matrix for all 7 creational patterns, static vs. `dyn` Abstract Factory, GoF `Director` + `trait Builder`, `dyn Clone` `clone_box` Prototype, and `OnceLock`/`const Mutex` logger facade.
- **[Structural Patterns: Adapters, Bridges, Decorators, Proxies, Facades, Composites & Flyweights](./references/structural-adapters-bridges-wrappers-facades-and-flyweights.md)** — Decision matrix for all 7 structural patterns, orphan-rule `Adapter`, `M + N` `Bridge`, generic `Decorator` vs. `RateLimitedServer` `Proxy`, atomic `WalletFacade`, `Composite`, and zero-clone-hit `Arc` `Flyweight`.
