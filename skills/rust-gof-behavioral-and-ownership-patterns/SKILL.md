---
name: rust-gof-behavioral-and-ownership-patterns
description: >-
  Guides idiomatic Rust Edition 2024 (rustc 1.100.1) Gang-of-Four behavioral
  design patterns engineered for the borrow checker and dynamic dispatch:
  Top-Down Ownership Mediator (component lease remove-act-reinsert and split
  external/callback traits eliminating Rc<RefCell> cycles), top-down context
  Command with Box<dyn Command> undo history, opaque and serde Memento
  snapshots, SubscriptionId-keyed FnMut Observer hubs, 3-way State machines
  (self: Box<Self> + impl dyn State vs. enum mem::take vs. Typestate),
  ControlFlow/Box<dyn> Chain of Responsibility, trait vs. closure Strategy,
  Template Method default hooks, and serde-style data-driver Visitor vs. AST
  Fold. Use when designing stateful Rust UI/TUI/game coordinators, undo stacks,
  in-process event hubs, dynamic state machines, or extensible pipelines.
---

# Rust GoF Behavioral & Ownership-Choreography Patterns (Edition 2024)

Borrow-checker-first Rust 2024 adaptations of the classic GoF **behavioral** patterns distilled from **Fadeev's *Design Patterns in Rust* (`refs/design-patterns-rust`)**, modernized to `rustc 1.100.1` (zero `Rc<RefCell>` panic soup, zero `.unwrap()`, safe `SubscriptionId` observers, and `ControlFlow` chains).

> **Scope Distinction:** Use **`rust-gof-behavioral-and-ownership-patterns`** for Top-Down Ownership `Mediator`, undoable `Command`, `Memento`, `Observer`, dynamic `State`, `Chain of Responsibility`, `Strategy`, `Template Method`, and data-driver `Visitor`. Use **`rust-gof-creational-and-structural-patterns`** for Factories, Director Builders, Prototypes, Safe Globals, and Structural wrappers/Flyweights. Use **`rust-collections-iterators-and-slices`** for custom `Iterator`/`FusedIterator` adapters, and **`rust-design-patterns-and-ddd-architecture`** for `mem::take` enum transitions, AST `Fold`, and Hexagonal/DDD architecture.

## Core Engineering Rules

1. **Solve `Mediator` with Top-Down Ownership, Never `Rc<RefCell>` Cross-References:**
   - Bidirectional OOP references (`Component -> Rc<RefCell<Mediator>> -> Rc<Component>`) turn compile-time borrow checks into runtime `BorrowMutError` panics and reference cycles. Instead, let the **Mediator own all components**, split its **external command API** (`accept`, `depart`) from its **internal callback trait** (`&mut dyn Mediator`), and temporarily **lease** (`remove` → `comp.act(self)` → re-`insert`) the active component during callbacks.
2. **Pass `&mut Context` Top-Down into `Command` and Keep Undo Snapshots Local:**
   - Never store a permanent `&mut AppState` inside a `Command` struct. Pass `ctx: &mut AppContext` into `execute(&mut self, ctx) -> bool` and `undo(&mut self, ctx)`, storing only the minimal undo backup on the command object inside `history: Vec<Box<dyn Command>>`. Pair with private-field **Opaque `Memento`** structs (or `serde` snapshots for disk/wire persistence).
3. **Key `Observer` Subscribers by `SubscriptionId` and Handle Missing Topics Panic-Free:**
   - Raw `fn(...)` pointers cannot capture state and break on stateful listeners. Store `Box<dyn FnMut(&E)>` callbacks keyed by an opaque `SubscriptionId` handle so capturing closures can subscribe and cleanly `unsubscribe`, and iterate via `.get(&topic).into_iter().flatten()` so notifying an empty topic never panics.
4. **Pick the Right `State` Representation Across Rust's 3-Way Spectrum:**
   - Use **Typestate** (`Conn<Disconnected> -> Conn<Connected>`) when transitions are known at compile time; **closed `enum` + `mem::take`** when state count is fixed and zero allocation matters; and **GoF `self: Box<Self> -> Box<dyn State>`** (with non-overridable shared transitions on `impl dyn State`) when states are open/extensible or carry heterogeneous payloads behind a single field.
5. **Use Dynamic `Box<dyn>` for Runtime Chains, Closures for Simple `Strategy`, and `Visitor::Value` for Data Drivers:**
   - Avoid nested generic chains (`StepA<StepB<StepC>>`) when **Chain of Responsibility** stages are wired dynamically—use `Option<Box<dyn Handler>>` or a `Vec<Box<dyn Handler>>` returning `core::ops::ControlFlow`. Prefer `Fn` closures or generic `S: Strategy` for single-method **Strategy**, trait default methods for **Template Method**, and `serde`-style `Deserializer` + associated-type `Visitor::Value` when decoupling input formats from output types.

## Verification Commands

```sh
CARGO_BUILD_WARNINGS=deny cargo clippy --all-targets --all-features -- \
  -D warnings -D clippy::unwrap_used -D clippy::indexing_slicing
RUSTDOCFLAGS="-D warnings" cargo test --doc
```

## Reference Guides

- **[Ownership Choreography: Top-Down `Mediator`, Undoable `Command`, `Memento` & `Observer`](./references/behavioral-top-down-mediator-command-memento-and-observer.md)** — Component-lease `TrainStation` Mediator (zero `RefCell`), top-down `&mut Document` Command + Undo stack, opaque `Memento`, and `SubscriptionId`-keyed `FnMut` Observer hub.
- **[Dynamic Dispatch & Control Flow: `State`, `Chain of Responsibility`, `Strategy`, `Template Method` & `Visitor`](./references/behavioral-state-chain-strategy-template-and-visitor.md)** — 3-way State comparison + `self: Box<Self>` + `impl dyn State` player, `ControlFlow` Chain of Responsibility, trait vs. `Fn` Strategy, Template Method hooks, and `serde`-style `Deserializer`/`Visitor`.
