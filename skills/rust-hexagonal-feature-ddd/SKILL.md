---
name: rust-hexagonal-feature-ddd
description: >-
  Guides feature-first Hexagonal Architecture (Ports & Adapters) paired with
  lightweight, tactical Domain-Driven Design (DDD) in Rust Edition 2024
  (rustc 1.100.1): organizing apps by bounded context/feature instead of deep
  horizontal layer trees (src/<feature>/{domain.rs, ports.rs, service.rs,
  adapters/{http.rs, db.rs}}), zero-dependency domain.rs (Value Objects,
  minor-unit Money, Aggregate Root state invariants, DomainError), explicit
  inbound (OrderService) and outbound (OrderRepo, PaymentGateway) RPITIT ports
  with + Send, thin translating HTTP/DB adapters with rehydrate() and edge
  error mapping, single Composition Root wiring, cross-feature isolation, and
  microsecond in-memory vertical-slice testing. Use when building full Rust
  applications with clean feature-scoped hexagonal boundaries and tactical DDD.
---

# Rust Feature-First Hexagonal Architecture & Tactical DDD (Edition 2024)

Practical, low-ceremony Hexagonal Architecture (Ports & Adapters) organized **by feature / bounded context** rather than deep horizontal folder hierarchies, keeping every feature's domain 100% pure Rust (`rustc 1.100.1` verified).

> **Scope Distinction:** Use **`rust-hexagonal-feature-ddd`** as the primary blueprint for feature-scoped hexagonal modules (`src/<feature>/{domain.rs, ports.rs, service.rs, adapters/{http.rs, db.rs}}`), inbound + outbound ports, and lightweight tactical DDD. Use **`rust-axum-http-services-and-sqlx`** for concrete `axum 0.8` routing/extractors and `sqlx 0.8` Postgres pool/offline-CI details inside `adapters/{http.rs, db.rs}`, **`rust-design-patterns-and-ddd-architecture`** for multi-repo GAT `UnitOfWork` transactions and Rust anti-pattern elimination, and **`rust-cqrs-and-event-driven-systems`** when upgrading a feature to Event Sourcing or Transactional Outbox brokers.

## Core Engineering Rules

1. **Organize by Feature / Bounded Context, with Hexagonal Boundaries Inside Each:**
   - Avoid sprawling horizontal `src/controllers/`, `src/services/`, `src/repositories/` trees. Put each bounded context in one vertical slice:
     - `src/orders/domain.rs` — Pure Rust structs, enums, Value Objects, Aggregate Roots, and business rules (**zero** web, DB, or serialization-row dependencies).
     - `src/orders/ports.rs` — Outbound ("driven") traits (`OrderRepo`, `PaymentGateway`) and inbound ("driving") service traits (`OrderService`).
     - `src/orders/service.rs` — Application orchestration implementing `OrderService` over generic `R: OrderRepo, G: PaymentGateway` (zero I/O imports).
     - `src/orders/adapters/{http.rs, db.rs}` — Concrete HTTP handlers and DB/gateway implementations translating DTOs, rows, and errors at the edge.
   - Keep `domain`, `ports`, and `adapters` private inside `src/orders/mod.rs` (`mod domain; ...`), exposing only the public feature facade/router and Composition Root constructor. Promote `domain` to a separate workspace crate only when team size requires Cargo-enforced zero-I/O checks (`cargo tree -p orders-domain`).
2. **Keep `domain.rs` Pure with Lightweight Tactical DDD ("Parse, Don't Validate"):**
   - Wrap domain primitives in private-field **Value Objects** (`OrderId`, `Money` in integer minor units + `Currency`—never `f64`!) validated once in `new`/`parse`.
   - Protect **Aggregate Root** invariants behind private fields and intention-revealing methods (`Order::place`, `Order::mark_paid`, `Order::cancel`). Provide an explicit `Order::rehydrate(...)` constructor for DB adapters that still validates structural invariants.
3. **Define Both Outbound & Inbound Ports with Edition 2024 RPITIT (`+ Send`):**
   - Express async port traits in `ports.rs` with native `-> impl Future<Output = Result<T, E>> + Send` (no `#[async_trait]` per-call boxing). Return pure port/domain errors (`RepoError`, `PaymentError`, `OrderError`)—never `sqlx::Error`, `reqwest::Error`, or `http::StatusCode`.
4. **Translate Everything at the `adapters/` Edge:**
   - **`adapters/http.rs`** parses untrusted request DTOs into Value Objects, invokes `OrderService`, and maps `OrderError` → RFC 9110 HTTP status codes (`400`/`422`/`404`/`409`/`502`/`500` redacted).
   - **`adapters/db.rs`** maps DB rows ↔ `Order::rehydrate(...)` and translates unique-constraint/connection errors into `RepoError::{Conflict, NotFound, Unavailable}`.
5. **Wire Concrete Adapters Once in the Composition Root & Isolate Cross-Feature Calls:**
   - Instantiate concrete DB/HTTP/gateway adapters solely in `src/main.rs` (or `src/app.rs`) and inject them into each feature's `Service`. Never let `src/billing/` import `src/orders/adapters/db.rs` or query `orders` tables directly—cross-feature collaboration goes through public feature ports or domain events.

## Verification Commands

```sh
# Enforce zero unwrap/indexing panics and strict warnings across feature slices
CARGO_BUILD_WARNINGS=deny cargo clippy --all-targets --all-features -- \
  -D warnings -D clippy::unwrap_used -D clippy::indexing_slicing
# Verify pure domain tests run in milliseconds with zero database/network containers
CARGO_BUILD_WARNINGS=deny cargo test --all-targets
```

## Reference Guides

- **[Feature-First Bounded Contexts: `domain.rs`, `ports.rs` & `service.rs`](./references/feature-context-domain-and-ports.md)** — Canonical `src/<feature>/` layout, module privacy & cross-context rules, pure `Order` Aggregate Root + `Money` Value Object, inbound `OrderService` + outbound `OrderRepo`/`PaymentGateway` RPITIT ports, and `OrderServiceImpl<R, G>`.
- **[Edge Adapters, Composition Root & Vertical-Slice Testing (`adapters/http.rs` & `adapters/db.rs`)](./references/adapters-composition-root-and-slice-testing.md)** — Translating HTTP request/error adapter, row-hydrating DB adapter with optimistic versioning, `main.rs` Composition Root wiring, and fast in-memory vertical-slice tests.
