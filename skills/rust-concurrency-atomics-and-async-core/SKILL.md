---
name: rust-concurrency-atomics-and-async-core
description: >-
  Guides Rust 2024 multithreading, synchronization primitives, lock-free atomic
  memory ordering, cache-line isolation, and core Future/async soundness:
  Send/Sync invariants, zero-Arc std::thread::scope fork-join parallelism,
  Arc/Mutex/RwLock/Condvar::wait_while/OnceLock/LazyLock/sync_channel,
  Relaxed vs Acquire-Release vs SeqCst atomics, #[repr(align(64/128))] false
  sharing defense, Future::poll and Waker::clone_from contracts, 1.85 AsyncFn*,
  banning std::sync::MutexGuard across .await, and .await cancellation safety.
  Use when writing multithreaded Rust, lock-free atomics, custom Futures, or
  cancellation-safe async state machines.
---

# Rust Concurrency, Atomics, Cache Isolation & Async Core

Multithreading, lock discipline, C++20/LLVM atomic memory ordering, and runtime-agnostic `Future` contracts distilled from **`std::thread`**, **`std::sync`**, **`core::sync::atomic`**, **`core::future` / `core::task`**, **The Rustonomicon (`concurrency`, `send-and-sync`, `atomics`)**, and **`RELEASES.md` (`1.85`–`1.100.1`)**.

> **Scope Distinction:** Use **`rust-concurrency-atomics-and-async-core`** for OS threads, `Send`/`Sync`, `std::sync` locks/channels, atomics, false sharing, and language/stdlib `Future`/`Waker`/cancellation rules. Use **`rust-axum-http-services-and-sqlx`** and **`rust-cqrs-and-event-driven-systems`** for production Tokio/Axum/broker topologies, **`rust-numerical-and-scientific-computing`** for `rayon` data-parallel HPC tuning, and **`rust-no-std-and-embedded`** for bare-metal ISR concurrency.

## Core Concurrency, Atomic & Async Rules

### 1. `Send` / `Sync` Proofs & `std::thread::scope` Before `Arc<T>`
- **`Send` vs. `Sync`:** `T: Send` permits cross-thread ownership transfer; `T: Sync` ($\iff$ `&T: Send`) permits concurrent shared `&T` access. Never implement `unsafe impl Send` or `Sync` unless every contained raw pointer/handle upholds thread-safety (`clippy::non_send_fields_in_send_ty`).
- **Structured fork-join with `std::thread::scope`:** Borrow stack slices and disjoint `&mut [T]` chunks (`chunks_mut`) directly across worker threads without `'static` bounds or `Arc` heap allocations—`thread::scope` joins all spawned threads deterministically before returning (even on panic!).

### 2. Lock Discipline (`Mutex`, `RwLock`, `Condvar`, `LazyLock`, `sync_channel`)
- **Minimize critical sections & lock order:** Acquire locks in a single documented order across the codebase, mutate or clone small values inside `{ let mut g = lock.lock()...; ... }`, and **drop the guard before I/O, callbacks, or expensive work**.
- **Predicate-guarded `Condvar` & stdlib statics:** Always wait via **`cvar.wait_while(guard, |s| !ready(s))`** to survive spurious OS wakeups. Initialize global singletons with **`LazyLock<T>`** / **`OnceLock<T>`**, and enforce producer backpressure with bounded **`mpsc::sync_channel(capacity)`** rather than unbounded `mpsc::channel()`.

### 3. Atomic Memory Orderings & Cache-Line False-Sharing Isolation
- **Match `Ordering` to the happens-before edge:**
  - **`Relaxed`**: Standalone counters/stats that do *not* synchronize any other memory.
  - **`Release` (writer) + `Acquire` (reader) / `AcqRel` (RMW)**: Mandatory whenever an atomic flag, index, or pointer publishes/reads non-atomic payload data across threads.
  - **`SeqCst`**: Reserve strictly for multi-atomic protocols requiring a single global total order across all threads (e.g., Dekker/SeqLock variants)—never as a substitute for analyzing what data the atomic protects!
- **Isolate contended cache lines:** Place concurrently mutated hot atomics/counters inside `#[repr(align(64))]` wrappers (or `#[repr(align(128))]` on Apple Silicon / big.LITTLE ARM) so cores don't ping-pong one shared L1d cache line.

### 4. `Future::poll`, `Waker` Contract & Banning Sync Locks Across `.await`
- **`Poll::Pending` requires a registered `Waker`:** A custom `Future::poll` returning `Poll::Pending` **must** store/update `cx.waker()` (`slot.clone_from(cx.waker())` skips cloning when `will_wake` matches!) *and* re-check readiness so wakeups between check and registration cannot be lost.
- **Never hold `std::sync::MutexGuard` / `RwLock*Guard` across `.await` (`clippy::await_holding_lock`):** Blocking mutexes held across `.await` pin and stall executor threads and deadlock single-/same-worker tasks. Scope the sync lock inside `{ ... }`, extract owned/cloned values, drop the guard, and *then* `.await`!

### 5. `.await` Cancellation Safety & Blocking Isolation
- **Dropping a `Future` at `.await` is synchronous cancellation:** Any local stack buffer inside an `async fn` vanishes if `select!` or a timeout drops that future mid-`.await`. Store partially read frames or uncommitted progress in the caller-owned struct (*outside* the cancelled future), document `# Cancel Safety` on public `async fn`s, and offload blocking syscalls / >`50 µs` CPU loops off async poll threads.

## Concurrency & Async Verification Commands

```sh
# Deny sync locks/RefCells held across .await, unsound Send/Sync impls, and mutex anti-patterns
cargo clippy --all-targets --all-features -- \
  -D warnings -D clippy::await_holding_lock -D clippy::await_holding_refcell_ref \
  -D clippy::non_send_fields_in_send_ty -W clippy::mutex_atomic
```

## References
- [Scoped Threads, `Condvar` Bounded Queues, `Acquire`/`Release` Atomics & Cache Padding](./references/scoped-threads-sync-primitives-atomics-and-cache-lines.md) — `Send`/`Sync` matrix, zero-`Arc` `thread::scope` parallel chunk mutator, `Condvar::wait_while` backpressure queue, `Acquire`/`Release` mailbox, and `#[repr(align(128))]` padding.
- [`Future` & `Waker` Contracts, Sync-Lock-Before-`.await` Scoping & Cancel-Safe State](./references/async-futures-wakers-lock-across-await-and-cancel-safety.md) — Custom `Future::poll` with `Waker::clone_from`, `await_holding_lock`-clean state extraction, and cancel-safe vs. cancel-unsafe async stream framing.
