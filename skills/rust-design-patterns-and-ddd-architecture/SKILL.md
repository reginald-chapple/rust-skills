---
name: rust-design-patterns-and-ddd-architecture
description: >-
  Guides idiomatic Rust 2024 design patterns, anti-pattern elimination, and
  Hexagonal / Ports-and-Adapters / Domain-Driven Design (DDD) architecture:
  typestate and &mut builders, mem::take/replace enum transitions, on-stack
  &mut dyn dispatch, return-consumed-value-on-error, Strategy/Command/Visitor/Fold
  without OOP inheritance, banning Deref polymorphism and Rc<RefCell> soup,
  pure-domain crates free of sqlx/axum leakage, "parse don't validate" Value
  Objects, Aggregate Root invariants, and Edition 2024 GAT + RPITIT
  Repositories and UnitOfWork use cases. Use when structuring Rust backend or
  domain architectures, refactoring OOP patterns, or modeling pure DDD domains.
---

# Rust Design Patterns, Anti-Patterns & Hexagonal / DDD Architecture

Idiomatic Rust pattern adaptations and clean domain boundaries distilled from **Rust Design Patterns (`rust-unofficial/patterns`)**, **Williams's *Design Patterns and Best Practices in Rust***, and **`Rust-DDD-kickstart` (Edition 2024 Hexagonal Architecture)**.

> **Scope Distinction:** Use **`rust-hexagonal-feature-ddd`** when organizing an app by feature/bounded context (`src/<feature>/{domain.rs, ports.rs, service.rs, adapters/{http.rs, db.rs}}`) with inbound + outbound ports and lightweight tactical DDD. Use **`rust-design-patterns-and-ddd-architecture`** for idiomatic Rust anti-pattern refactoring, Typestate builders, `mem::take` enum transitions, AST `Fold`, and multi-repo GAT `UnitOfWork` transactions. Use **`rust-gof-creational-and-structural-patterns`** for full GoF creational/structural patterns (Abstract Factory, Director+Builder, `OnceLock` safe globals, Adapter, Bridge, Decorator, Proxy, Facade, Composite, Flyweight) and **`rust-gof-behavioral-and-ownership-patterns`** for Top-Down Ownership `Mediator`, undoable `Command`, `Memento`, `Observer`, dynamic `Box<dyn State>`, `Chain of Responsibility`, `Strategy`, `Template Method`, and `serde`-style `Visitor`. Use **`rust-cqrs-and-event-driven-systems`** for Event Sourcing (`cqrs-es`) and message brokers, **`rust-axum-http-services-and-sqlx`** for concrete HTTP/SQLx inbound/outbound adapters, and **`rust-formal-verification-with-lean4`** for proving pure domain invariants in Lean 4.

## Core Pattern & Domain-Architecture Rules

### 1. Creational & Ownership Patterns (Builders, On-Stack `dyn` & Consumed-Arg Recovery)
- **Builder flavor selection:** Use `&mut Self -> &mut Self` builders when callers conditionally mutate options or build multiple instances from one template; use consuming **Typestate Builders** (`Builder<NeedsEndpoint> -> Builder<Ready>`) when missing required fields must fail at compile time.
- **Return consumed values on error:** When a by-value transition or send (`deliver(payload)`, `activate(conn)`) fails transiently, return `Result<OkVal, TransitionError<T>>` carrying `T` back so callers never clone defensively.
- **On-stack dynamic dispatch:** Bind concrete alternatives in uninitialized outer stack slots (`let (mut a, mut b); let sink: &mut dyn Write = if cond { a = ...; &mut a } else { b = ...; &mut b };`) to get runtime polymorphism with **zero `Box` heap allocation**.

### 2. Behavioral Patterns Without OOP Traps (Ban `Deref` Polymorphism & `Rc<RefCell>` Soup)
- **Three classic anti-patterns to reject:** (1) **`Deref` polymorphism** (implementing `Deref` on a non-smart-pointer struct to fake OOP base-class inheritance—confuses method resolution and traits!), (2) **`Rc<RefCell<T>>` object graphs** ported blindly from Java/C++ (replace with arena indices or message-passing owners), and (3) **`.clone()` everywhere** instead of struct decomposition (`&self.config` + `&mut self.metrics`).
- **Choose dispatch intentionally:** Closed `enum` for fixed variant sets; generic `P: Policy` for monomorphized hot strategies; `Box<dyn Command>` for heterogeneous undo/job queues. Advance owned enum states behind `&mut self` via `core::mem::take` / `core::mem::replace`, and decouple tree/IR passes via `Visitor` / `Fold` traits.

### 3. Hexagonal / Ports-and-Adapters Dependency Inversion (`Domain` Owns Zero I/O)
- **Inward-only dependency arrow:** `presentation` (Axum/CLI) and `infrastructure` (SQLx/Redis/Reqwest) depend on `application` and `domain`; **`domain` depends on nothing outside `core`/`alloc`/`std` and pure math/time primitives**!
- **Never leak infrastructure types into `domain`:** `domain` repository and `UnitOfWork` traits must return pure `DomainError` / `RepositoryError`—never `sqlx::Error`, `http::StatusCode`, or ORM row structs! Keeping `domain` 100% I/O-free enables microsecond unit tests and direct formal verification.

### 4. "Parse, Don't Validate": Value Objects & Aggregate Roots
- **Private-field Value Objects:** Wrap domain primitives (`EmailAddress`, `CurrencyAmount`, `OrderId`) with private fields, validating invariants once inside `parse` / `TryFrom` so invalid values cannot exist inside `domain` or `application` signatures.
- **Aggregate Root encapsulation:** Never expose `pub status: OrderStatus` on an Entity; mutate state solely through domain methods (`order.mark_paid(receipt, now)?`) that enforce business preconditions atomically.

### 5. Edition 2024 RPITIT Ports & Associated-Type `UnitOfWork`
- Define async repository/unit-of-work ports using native Edition 2024 **`-> impl Future<Output = Result<T, RepoError>> + Send`** (avoiding `#[async_trait]` per-call `Box<dyn Future>` allocations unless `dyn` trait objects are required) and GAT associated repositories (`type Orders<'tx>: OrderRepository + 'tx;`) so multi-repository transactions test cleanly against pure in-memory stores.

## Architecture & Pattern Verification Commands

```sh
# Verify pure domain crate compiles with zero I/O deps and enforce strict Clippy pattern hygiene
cargo tree -p my-domain-crate # Must NOT contain sqlx, axum, reqwest, tokio-postgres, or redis!
cargo clippy --all-targets --all-features -- -D warnings -W clippy::struct_excessive_bools
```

## References
- [Idiomatic Rust Patterns: Builders, On-Stack `dyn`, `mem::replace`, Fold & Anti-Patterns](./references/idiomatic-rust-patterns-builders-visitors-and-antipatterns.md) — GoF-to-Rust mapping matrix, consuming Typestate builder + error recovery, on-stack `&mut dyn`, owned enum transitions, `Fold`, and anti-pattern fixes.
- [Edition 2024 Hexagonal / DDD: Value Objects, Aggregates & Transactional `UnitOfWork`](./references/hexagonal-ddd-value-objects-aggregates-and-unit-of-work.md) — Pure-domain crate layout, Value Object + Aggregate Root invariants, infra-free `RepositoryError`, and GAT + RPITIT `UnitOfWork` use case with in-memory transactional proof.
