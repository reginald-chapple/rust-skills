---
name: rust-cqrs-and-event-driven-systems
description: Guides Command-Query Responsibility Segregation (CQRS), Event Sourcing, and distributed event-driven systems in Rust 2024: pure Aggregate command validation (`handle(&self) -> Result<Vec<Event>, Error>`) separated from infallible event replay (`apply(&mut self, event)`), Given-When-Then aggregate test harnesses, optimistic-concurrency `EventEnvelope` stores and `View` read-model projections, schema evolution via `EventUpcaster`, Transactional Outbox (`FOR UPDATE SKIP LOCKED`), Kafka (`rdkafka`) vs. RabbitMQ (`lapin`) vs. Redis Streams broker integration, poison-message Dead-Letter Queues (DLQs), circuit breakers, and jittered exponential backoff. Use when building event-sourced domains, CQRS read/write splits, message-broker consumers, or resilient async pipelines in Rust.
---

# Rust CQRS, Event Sourcing & Event-Driven Systems

Distilled from **`cqrs-es` Official Guide (`doc.rust-cqrs.org`)**, **Multi-Model Databases with Rust Ch. 26 (Event-Driven Systems)**, **OneUptime Event-Driven Rust (2026)**, and **Palmieri's *Zero To Production In Rust* (Transactional Outbox Worker)**.

> **Scope Distinction:** For synchronous Hexagonal/DDD aggregates and `UnitOfWork` CRUD ports, use `rust-design-patterns-and-ddd-architecture`. For HTTP/REST transport and `sqlx` request handlers, use `rust-axum-http-services-and-sqlx`.

## Core Engineering Rules

1. **Separate Fallible Command Validation from Infallible Event Replay:**
   - **Commands** are imperative requests (`WithdrawFunds`) validated by `handle(&self, cmd) -> Result<Vec<Event>, DomainError>` against `&self` **without mutating state**.
   - **Domain Events** are past-tense historical facts (`FundsWithdrawn`) applied by `apply(&mut self, event)` **with no `Result` return type**—replaying committed history must never fail! And never represent money with `f64`; use integer minor units (`i64`/`u64` cents) or `rust_decimal`.
2. **Enforce Optimistic Concurrency & Metadata Envelopes in Event Stores:**
   - Persist events append-only keyed by **`PRIMARY KEY (aggregate_type, aggregate_id, sequence)`** so concurrent writers racing on the same `sequence` fail deterministically with a conflict instead of silently interleaving state. Keep operational telemetry (`request_id`, `actor_id`, `ip`) in `EventEnvelope::metadata`, never polluting pure domain event payloads.
3. **Evolve Immutable Events via Upcasters, Never Duplicate Legacy Aggregate Logic:**
   - Never fork business rules across `AddressUpdatedV1`, `V2`, `V3`. Register an **`EventUpcaster`** (`SemanticVersionEventUpcaster` in `cqrs-es`) at the persistence boundary that transforms older serialized JSON event versions into the single current schema on load.
4. **Eliminate Dual-Write Data Loss with the Transactional Outbox:**
   - Publishing to Kafka/RabbitMQ directly inside an HTTP handler after `tx.commit()` loses events if the process crashes or broker times out between commit and publish. Insert outbound events into an `outbox_queue` table **inside the same Postgres transaction**, and drain them asynchronously via **`SELECT ... FOR UPDATE SKIP LOCKED LIMIT N`**.
5. **Bound Every Channel, Isolate Poison Messages to DLQs & Trip Circuit Breakers:**
   - Use bounded `tokio::sync::mpsc::channel(cap)` / `broadcast::channel(cap)` (never unbounded queues). In broker consumers (`lapin`, `rdkafka`), deserialize untrusted payloads with `Result` (never `.expect()`!), route permanent schema/validation failures straight to a **Dead-Letter Queue (`nack(requeue: false)`)**, and guard flaky downstream dependencies with a **Circuit Breaker** + full-jitter exponential backoff.

## Verification Commands

```sh
CARGO_BUILD_WARNINGS=deny cargo test --workspace --all-targets --all-features
CARGO_BUILD_WARNINGS=deny cargo clippy --workspace --all-targets -- -D warnings -D clippy::unwrap_used
```

## Reference Guides

- **[CQRS Aggregates, Event Sourcing, Given-When-Then Tests, Views & Upcasters](./references/cqrs-aggregates-event-sourcing-and-upcasters.md)** — Complete Edition 2024 `Aggregate` trait (`cqrs-es` model), minor-unit ledger example, `Given-When-Then` pure test harness, optimistic-locking `EventEnvelope` store, `View` projections, and `EventUpcaster`.
- **[Transactional Outbox, Kafka/RabbitMQ/Redis Brokers, DLQs & Circuit Breakers](./references/transactional-outbox-brokers-dlq-and-resilience.md)** — Dual-write outbox SQL (`FOR UPDATE SKIP LOCKED`), Kafka (`rdkafka`) vs. RabbitMQ (`lapin`) publisher-confirms/DLQ matrix, deterministic `CircuitBreaker` state machine, and jittered backoff.
