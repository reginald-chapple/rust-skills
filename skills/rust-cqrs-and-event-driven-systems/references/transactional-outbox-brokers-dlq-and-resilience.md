# Transactional Outbox, Message Brokers, DLQs & Circuit Breakers

Distilled from **Palmieri's *Zero To Production In Rust* (`issue_delivery_worker.rs`)**, **Multi-Model Databases with Rust Ch. 26**, and **OneUptime Event-Driven Rust (2026)**.

## 1. Broker & In-Process Transport Selection Matrix

| Transport / Crate | Delivery & Ordering Semantics | Best Fit | Critical Rust Production Setting |
| :--- | :--- | :--- | :--- |
| **`tokio::sync::mpsc::channel(cap)`** | Single-process work queue; bounded backpressure | Worker pools inside one binary | Reserve permit (`tx.reserve().await`) before `select!` so cancelled sends never drop events |
| **`tokio::sync::broadcast::channel(cap)`** | Single-process fan-out to $N$ local subscribers | In-memory caches, live SSE/WS fan-out | Handle `RecvError::Lagged(skipped)` explicitly when a slow subscriber falls behind `cap` |
| **PostgreSQL Outbox (`sqlx`)** | **Exactly-once DB commit**, at-least-once worker drain | Bridging ACID domain writes to brokers/APIs | `SELECT ... FOR UPDATE SKIP LOCKED LIMIT 1` inside a worker transaction (`zero2prod` pattern) |
| **Apache Kafka (`rdkafka`)** | Durable partitioned log, consumer-group replay, millions/s | High-throughput streams, event replay, analytics | `enable.auto.commit = false`; commit offsets **only after** handler + sink succeed; partition by `aggregate_id` |
| **RabbitMQ (`lapin`)** | Low-latency AMQP topic/direct/fanout routing, per-msg ACK | Task routing, RPC workflows, delayed retries | Enable `confirm_select()` publisher confirms + `delivery_mode(2)`; `nack(requeue: false)` poison msgs to DLX |
| **Redis Streams (`redis`)** | Consumer groups (`XREADGROUP` + `XACK`), fast RAM/AOF log | Medium-volume operational streams | Claim stalled PEL messages periodically via `XAUTOCLAIM` |

---

## 2. The Transactional Outbox Pattern (`FOR UPDATE SKIP LOCKED`)

**Why direct broker publishing inside a command handler is broken:**
- If you publish to Kafka/RabbitMQ *before* `tx.commit().await` and commit fails, downstream services act on a phantom event!
- If you publish *after* `tx.commit().await` and the pod OOMs or the broker disconnects, the DB state changed forever **with zero event emitted**!

**The `zero2prod` Atomic Outbox Solution:**
1. **Command Transaction:** `INSERT` domain changes (or `events` row) **AND** `INSERT INTO outbox_events (event_id, topic, payload) VALUES (...)` inside **one** `sqlx::Transaction`, then `tx.commit().await`.
2. **Concurrent Outbox Relay Workers:** Multiple stateless Rust workers poll concurrently without double-claiming rows via PostgreSQL's `FOR UPDATE SKIP LOCKED`:

```sql
-- Dequeue batch lock-free across N concurrent Rust relay pods:
SELECT outbox_id, aggregate_id, topic, payload, attempts
FROM outbox_events
WHERE next_attempt_at <= NOW()
ORDER BY outbox_id ASC
FOR UPDATE SKIP LOCKED
LIMIT 32;
```

- On broker publisher-confirm `Ack`: `DELETE FROM outbox_events WHERE outbox_id = $1` (or set `published_at = NOW()`) and `tx.commit().await`.
- On transient broker failure (`attempts < MAX_ATTEMPTS`): increment `attempts`, compute jittered `next_attempt_at`, `UPDATE`, and `tx.commit().await`.
- On permanent failure (`attempts >= MAX_ATTEMPTS` or schema poison): move row atomically into `outbox_dead_letters` so one bad payload never blocks the queue!

---

## 3. Poison-Safe Consumer Classification, Circuit Breaker & Full-Jitter Backoff

Never call `.unwrap()` / `.expect()` on `serde_json::from_slice(&delivery.data)` inside a broker loop—a single malformed message crashes every consumer pod in a crash-loop! Classify outcomes explicitly into **`Ack`**, **`RetryTransient`**, or **`DeadLetterPermanent`**, and protect downstream services with a deterministic **Circuit Breaker**:

```rust
//! Consumer delivery classification, three-state `CircuitBreaker`, and full-jitter exponential backoff.

use core::time::Duration;

/// Explicit broker consumer outcome governing `ack` vs. `nack(requeue)` vs. Dead-Letter routing.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DeliveryDecision {
    /// Processed (or deduplicated as already-seen `event_id`); commit offset / `basic_ack`.
    Ack,
    /// Transient downstream outage (DB timeout, HTTP 503); schedule bounded retry.
    RetryTransient {
        /// Jittered delay before next attempt.
        backoff: Duration,
    },
    /// Malformed wire JSON, invalid domain invariant, or exhausted retries; route straight to DLQ!
    DeadLetterPermanent {
        /// Diagnostic reason attached to DLQ header.
        reason: &'static str,
    },
}

/// Computes AWS-style **Full-Jitter Exponential Backoff** capped at `max_delay`.
///
/// `jitter_basis_bps` (`0..=10_000` basis points from a CSPRNG/PRNG) scales the exponential ceiling
/// so 50 recovering workers never stampede a healing database on synchronized retry ticks!
///
/// # Examples
///
/// ```
/// use core::time::Duration;
/// # use tier5_cqrs_demo::exponential_backoff_jittered;
/// let base = Duration::from_millis(100);
/// let cap = Duration::from_secs(10);
/// // Attempt 3 ceiling = min(10s, 100ms * 2^3) = 800ms; 50% jitter (5_000 bps) -> 400ms:
/// assert_eq!(exponential_backoff_jittered(3, base, cap, 5_000), Duration::from_millis(400));
/// ```
#[must_use]
pub fn exponential_backoff_jittered(
    attempt: u32,
    base_delay: Duration,
    max_delay: Duration,
    jitter_basis_bps: u32,
) -> Duration {
    let shift = attempt.min(16);
    let exp_ceiling = base_delay.saturating_mul(1_u32 << shift).min(max_delay);
    let clamped_bps = u128::from(jitter_basis_bps.min(10_000));
    let jittered_nanos = exp_ceiling.as_nanos().saturating_mul(clamped_bps) / 10_000;
    let secs = u64::try_from(jittered_nanos / 1_000_000_000).unwrap_or(u64::MAX);
    let subsec_nanos = u32::try_from(jittered_nanos % 1_000_000_000).unwrap_or(0);
    Duration::new(secs, subsec_nanos)
}

/// Three-state Circuit Breaker (`Closed` -> `Open` -> `HalfOpen`) preventing cascading broker retries.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BreakerState {
    /// Normal traffic allowed; tracks consecutive failures.
    Closed {
        /// Consecutive downstream failures observed.
        consecutive_failures: u32,
    },
    /// Fast-failing calls until `opened_at_ms + cooldown_ms` elapses.
    Open {
        /// Monotonic millisecond timestamp when the breaker tripped.
        opened_at_ms: u64,
    },
    /// Single probe call permitted to verify downstream recovery.
    HalfOpen,
}

/// Deterministic clock-injected Circuit Breaker for event consumers and outbound RPC adapters.
#[derive(Debug, Clone)]
pub struct CircuitBreaker {
    state: BreakerState,
    failure_threshold: u32,
    cooldown_ms: u64,
}

impl CircuitBreaker {
    /// Creates a closed breaker tripping after `failure_threshold` consecutive errors (`>= 1`).
    ///
    /// # Examples
    ///
    /// ```
    /// # use tier5_cqrs_demo::CircuitBreaker;
    /// let mut cb = CircuitBreaker::new(2, 5_000);
    /// assert!(cb.allow_request(1_000));
    /// cb.record_failure(1_000);
    /// cb.record_failure(1_100);          // Trips to `Open` at t=1_100ms!
    /// assert!(!cb.allow_request(3_000)); // Fast-fails during 5_000ms cooldown
    /// assert!(cb.allow_request(6_200));  // Advances to `HalfOpen` probe at t=6_200ms
    /// cb.record_success();               // Probe succeeded -> resets to `Closed`!
    /// assert!(cb.allow_request(6_201));
    /// ```
    #[must_use]
    pub fn new(failure_threshold: u32, cooldown_ms: u64) -> Self {
        Self {
            state: BreakerState::Closed {
                consecutive_failures: 0,
            },
            failure_threshold: failure_threshold.max(1),
            cooldown_ms,
        }
    }

    /// Checks whether a downstream call may proceed at monotonic `now_ms`.
    pub fn allow_request(&mut self, now_ms: u64) -> bool {
        match self.state {
            BreakerState::Closed { .. } => true,
            BreakerState::Open { opened_at_ms } => {
                if now_ms.saturating_sub(opened_at_ms) >= self.cooldown_ms {
                    self.state = BreakerState::HalfOpen;
                    true
                } else {
                    false
                }
            }
            // Only one probe should fly while `HalfOpen`; callers serialize or gate probes:
            BreakerState::HalfOpen => false,
        }
    }

    /// Resets the breaker to `Closed` after a successful call or `HalfOpen` probe.
    pub fn record_success(&mut self) {
        self.state = BreakerState::Closed {
            consecutive_failures: 0,
        };
    }

    /// Increments failure count and trips `Closed`/`HalfOpen` -> `Open` once threshold is reached.
    pub fn record_failure(&mut self, now_ms: u64) {
        match self.state {
            BreakerState::Closed {
                consecutive_failures,
            } => {
                let next = consecutive_failures.saturating_add(1);
                if next >= self.failure_threshold {
                    self.state = BreakerState::Open {
                        opened_at_ms: now_ms,
                    };
                } else {
                    self.state = BreakerState::Closed {
                        consecutive_failures: next,
                    };
                }
            }
            BreakerState::HalfOpen | BreakerState::Open { .. } => {
                self.state = BreakerState::Open {
                    opened_at_ms: now_ms,
                };
            }
        }
    }
}
```
