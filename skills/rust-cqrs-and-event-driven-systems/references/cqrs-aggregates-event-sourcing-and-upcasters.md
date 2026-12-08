# CQRS Aggregates, Event Sourcing, Given-When-Then Tests, Views & Upcasters

Distilled from **`cqrs-es` (`doc.rust-cqrs.org`)** and **OneUptime Event-Driven Rust (2026)**, upgraded to Edition 2024 with integer minor-unit safety.

## 1. Event-Store Schema & Optimistic Concurrency Law (`postgres-es` Pattern)

An event-sourced store is an **append-only ledger** whose composite primary key enforces per-aggregate optimistic concurrency directly in PostgreSQL without distributed locks:

```sql
CREATE TABLE events (
    aggregate_type TEXT                         NOT NULL,
    aggregate_id   TEXT                         NOT NULL,
    sequence       BIGINT CHECK (sequence >= 1) NOT NULL,
    event_type     TEXT                         NOT NULL,
    event_version  TEXT                         NOT NULL,
    payload        JSONB                        NOT NULL,
    metadata       JSONB                        NOT NULL,
    recorded_at    TIMESTAMPTZ                  NOT NULL DEFAULT CURRENT_TIMESTAMP,
    PRIMARY KEY (aggregate_type, aggregate_id, sequence)
);
```

- **Optimistic Lock:** If Worker A and Worker B both hydrate `account-42` at `sequence = 7`, both attempt `INSERT ... sequence = 8`. One commits; the loser receives unique-constraint violation `23505`, reloads `sequence = 8`, and re-evaluates `handle(&self, command)` cleanly!
- **Read-Model Views (`CQRS` Query Side):** Synchronous `GenericQuery` / async projections subscribe to committed `EventEnvelope`s and materialize denormalized read tables (`account_summary_view`, `monthly_outflow_view`) tailored to each UI/API query—zero multi-table `JOIN` compromises on the write path!

---

## 2. Complete Pure-Rust CQRS Aggregate, `EventEnvelope`, View & Given-When-Then Test Harness

Notice the three structural invariants modeled directly from `cqrs-es` (with integer cents instead of `f64`!):
1. `Aggregate::handle(&self, cmd)` takes **`&self` (shared borrow)**—impossible to mutate aggregate fields except by returning `Vec<Self::Event>`!
2. `Aggregate::apply(&mut self, event)` returns **`()`**—historical facts cannot fail!
3. `AggregateTestHarness` executes **Given (past events) → When (command) → Then (expected events or error)** in sub-microsecond pure memory with zero I/O:

```rust
//! Pure Edition 2024 CQRS / Event Sourcing kernel: `Aggregate`, `EventEnvelope`, `View`,
//! `Given-When-Then` test harness, and versioned event upcasting.

use std::collections::BTreeMap;

/// Domain event metadata contract (`cqrs_es::DomainEvent` equivalent).
pub trait DomainEvent: Clone + PartialEq + Eq {
    /// Stable wire name used by persistence and upcasters (e.g., `"FundsDeposited"`).
    fn event_type(&self) -> &'static str;
    /// Schema version tag (e.g., `"1.0"`).
    fn event_version(&self) -> &'static str;
}

/// Pure event-sourced Aggregate contract (`cqrs_es::Aggregate` synchronous core).
pub trait CqrsAggregate: Default {
    /// Imperative command sum type (`OpenAccount`, `WithdrawFunds`).
    type Command;
    /// Past-tense domain event sum type (`AccountOpened`, `FundsWithdrawn`).
    type Event: DomainEvent;
    /// Business-rule rejection error.
    type Error: PartialEq + Eq;

    /// Stable aggregate type namespace in the event store.
    fn aggregate_type() -> &'static str;

    /// Validates `command` against current `&self` state WITHOUT mutating `self`,
    /// emitting zero or more past-tense [`Self::Event`]s atomically.
    ///
    /// # Errors
    ///
    /// Returns [`Self::Error`] when `command` violates an aggregate business invariant.
    fn handle(&self, command: Self::Command) -> Result<Vec<Self::Event>, Self::Error>;

    /// Applies an already-committed historical `event` to advance `self` (infallible!).
    fn apply(&mut self, event: &Self::Event);
}

/// Persisted event wrapper pairing domain `payload` with operational `metadata` and `sequence`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EventEnvelope<E> {
    /// Aggregate instance identifier.
    pub aggregate_id: String,
    /// Monotonic 1-based sequence number enforcing optimistic concurrency per aggregate.
    pub sequence: u64,
    /// Pure domain event fact.
    pub payload: E,
    /// Operational audit context (`request_id`, `actor_id`) kept out of domain payloads!
    pub metadata: BTreeMap<String, String>,
}

/// Read-model projection updated from committed [`EventEnvelope`] streams (`cqrs_es::View`).
pub trait ReadView<A: CqrsAggregate>: Default {
    /// Folds one committed envelope into the denormalized query model.
    fn update(&mut self, envelope: &EventEnvelope<A::Event>);
}

/// Zero-I/O `Given-When-Then` specification harness (`cqrs_es::test::TestFramework` pattern).
pub struct AggregateTestHarness<A: CqrsAggregate> {
    past_events: Vec<A::Event>,
}

impl<A: CqrsAggregate> AggregateTestHarness<A> {
    /// Starts a specification with no prior history.
    #[must_use]
    pub const fn given_no_previous_events() -> Self {
        Self {
            past_events: Vec::new(),
        }
    }

    /// Starts a specification hydrated from `past_events`.
    #[must_use]
    pub fn given(past_events: Vec<A::Event>) -> Self {
        Self { past_events }
    }

    /// Replays `past_events` via `apply` and executes `command` via `handle`.
    ///
    /// # Errors
    ///
    /// Propagates the domain [`CqrsAggregate::Error`] when `command` is rejected.
    pub fn when(self, command: A::Command) -> Result<Vec<A::Event>, A::Error> {
        let mut state = A::default();
        for ev in &self.past_events {
            state.apply(ev);
        }
        state.handle(command)
    }
}

// --- Worked Ledger Domain Example (Integer Minor Units, Zero `f64`!) ---

/// Imperative commands targeting a [`LedgerAccount`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LedgerCommand {
    /// Opens a fresh account.
    OpenAccount,
    /// Deposits positive `amount_cents` (`> 0`).
    DepositFunds {
        /// Minor-unit deposit amount in cents.
        amount_cents: i64,
    },
    /// Withdraws positive `amount_cents` without overdrawing below zero.
    WithdrawFunds {
        /// Minor-unit withdrawal amount in cents.
        amount_cents: i64,
    },
}

/// Past-tense historical facts persisted for a [`LedgerAccount`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LedgerEvent {
    /// Account was opened.
    AccountOpened,
    /// Funds were credited.
    FundsDeposited {
        /// Credited cents.
        amount_cents: i64,
        /// Resulting balance in cents.
        new_balance_cents: i64,
    },
    /// Funds were debited.
    FundsWithdrawn {
        /// Debited cents.
        amount_cents: i64,
        /// Resulting balance in cents.
        new_balance_cents: i64,
    },
}

impl DomainEvent for LedgerEvent {
    fn event_type(&self) -> &'static str {
        match self {
            Self::AccountOpened => "AccountOpened",
            Self::FundsDeposited { .. } => "FundsDeposited",
            Self::FundsWithdrawn { .. } => "FundsWithdrawn",
        }
    }

    fn event_version(&self) -> &'static str {
        "1.0"
    }
}

/// Business-rule rejections emitted by [`LedgerAccount::handle`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LedgerError {
    /// Account has not been opened yet or is already open.
    InvalidAccountLifecycle,
    /// Amount was zero or negative, or overflowed `i64`.
    InvalidAmount,
    /// Withdrawal exceeded available balance.
    InsufficientFunds,
}

/// Event-sourced ledger aggregate using exact `i64` minor units (never `f64`!).
#[derive(Debug, Default, Clone, PartialEq, Eq)]
pub struct LedgerAccount {
    opened: bool,
    balance_cents: i64,
}

impl CqrsAggregate for LedgerAccount {
    type Command = LedgerCommand;
    type Event = LedgerEvent;
    type Error = LedgerError;

    fn aggregate_type() -> &'static str {
        "LedgerAccount"
    }

    /// Evaluates ledger business rules without mutating `self`.
    ///
    /// # Examples
    ///
    /// ```
    /// # use tier5_cqrs_demo::{AggregateTestHarness, LedgerAccount, LedgerCommand, LedgerError, LedgerEvent};
    /// // Given: opened account with $200.00 (20_000 cents)
    /// let history = vec![
    ///     LedgerEvent::AccountOpened,
    ///     LedgerEvent::FundsDeposited { amount_cents: 20_000, new_balance_cents: 20_000 },
    /// ];
    /// // When: withdrawing $75.00 (7_500 cents) -> Then: emits `FundsWithdrawn`
    /// let emitted = AggregateTestHarness::<LedgerAccount>::given(history.clone())
    ///     .when(LedgerCommand::WithdrawFunds { amount_cents: 7_500 });
    /// assert_eq!(
    ///     emitted,
    ///     Ok(vec![LedgerEvent::FundsWithdrawn { amount_cents: 7_500, new_balance_cents: 12_500 }])
    /// );
    ///
    /// // When: attempting overdraft of $250.00 -> Then: rejected with `InsufficientFunds`
    /// let rejected = AggregateTestHarness::<LedgerAccount>::given(history)
    ///     .when(LedgerCommand::WithdrawFunds { amount_cents: 25_000 });
    /// assert_eq!(rejected, Err(LedgerError::InsufficientFunds));
    /// ```
    fn handle(&self, command: Self::Command) -> Result<Vec<Self::Event>, Self::Error> {
        match command {
            LedgerCommand::OpenAccount => {
                if self.opened {
                    return Err(LedgerError::InvalidAccountLifecycle);
                }
                Ok(vec![LedgerEvent::AccountOpened])
            }
            LedgerCommand::DepositFunds { amount_cents } => {
                if !self.opened {
                    return Err(LedgerError::InvalidAccountLifecycle);
                }
                if amount_cents <= 0 {
                    return Err(LedgerError::InvalidAmount);
                }
                let new_balance_cents = self
                    .balance_cents
                    .checked_add(amount_cents)
                    .ok_or(LedgerError::InvalidAmount)?;
                Ok(vec![LedgerEvent::FundsDeposited {
                    amount_cents,
                    new_balance_cents,
                }])
            }
            LedgerCommand::WithdrawFunds { amount_cents } => {
                if !self.opened {
                    return Err(LedgerError::InvalidAccountLifecycle);
                }
                if amount_cents <= 0 {
                    return Err(LedgerError::InvalidAmount);
                }
                if amount_cents > self.balance_cents {
                    return Err(LedgerError::InsufficientFunds);
                }
                let new_balance_cents = self
                    .balance_cents
                    .checked_sub(amount_cents)
                    .ok_or(LedgerError::InvalidAmount)?;
                Ok(vec![LedgerEvent::FundsWithdrawn {
                    amount_cents,
                    new_balance_cents,
                }])
            }
        }
    }

    fn apply(&mut self, event: &Self::Event) {
        match *event {
            LedgerEvent::AccountOpened => self.opened = true,
            LedgerEvent::FundsDeposited {
                new_balance_cents, ..
            }
            | LedgerEvent::FundsWithdrawn {
                new_balance_cents, ..
            } => {
                self.balance_cents = new_balance_cents;
            }
        }
    }
}

/// Denormalized CQRS Read-Model View tracking retroactive total outflow (`doc.rust-cqrs.org` Ch. 1).
#[derive(Debug, Default, PartialEq, Eq)]
pub struct CashflowSummaryView {
    /// Latest balance in cents.
    pub balance_cents: i64,
    /// Cumulative cash outflow in cents computed by replaying `FundsWithdrawn` events!
    pub cumulative_outflow_cents: i64,
    /// Last applied sequence for idempotent projection checkpointing.
    pub last_sequence: u64,
}

impl ReadView<LedgerAccount> for CashflowSummaryView {
    fn update(&mut self, envelope: &EventEnvelope<LedgerEvent>) {
        // Idempotency guard: ignore redelivered events at or below `last_sequence`!
        if envelope.sequence <= self.last_sequence {
            return;
        }
        match envelope.payload {
            LedgerEvent::AccountOpened => {}
            LedgerEvent::FundsDeposited {
                new_balance_cents, ..
            } => {
                self.balance_cents = new_balance_cents;
            }
            LedgerEvent::FundsWithdrawn {
                amount_cents,
                new_balance_cents,
            } => {
                self.balance_cents = new_balance_cents;
                self.cumulative_outflow_cents =
                    self.cumulative_outflow_cents.saturating_add(amount_cents);
            }
        }
        self.last_sequence = envelope.sequence;
    }
}
```

---

## 3. Event Upcasting Contract (`EventUpcaster`)

When schema `1.0` lacked a required field (e.g., `currency` added in `2.0`), transform the serialized representation **during event-store load** before deserializing into the single canonical `enum`:

```rust
/// Serialized event record loaded from storage prior to typed deserialization.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawStoredEvent {
    /// Stored `event_type` column.
    pub event_type: String,
    /// Stored `event_version` column.
    pub event_version: String,
    /// Stored key-value fields (models JSON object transformation cleanly).
    pub fields: BTreeMap<String, String>,
}

/// Persistence-boundary upcaster migrating legacy event versions on load (`cqrs_es::EventUpcaster`).
pub trait EventUpcaster: Send + Sync {
    /// Returns `true` when this upcaster applies to `(event_type, event_version)`.
    fn can_upcast(&self, event_type: &str, event_version: &str) -> bool;
    /// Upgrades `raw` to the newer schema version.
    fn upcast(&self, raw: RawStoredEvent) -> RawStoredEvent;
}
```
