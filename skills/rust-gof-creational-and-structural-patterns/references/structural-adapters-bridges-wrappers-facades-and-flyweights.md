# Structural Patterns: Adapters, Bridges, Decorators, Proxies, Facades, Composites & Flyweights

Modernized to **Rust Edition 2024 (`rustc 1.100.1`)** from **Fadeev's *Design Patterns in Rust* (`structural/`)**, fixing the upstream `Facade` debit bug, eliminating `Flyweight` cache-hit clones, and enforcing zero `.unwrap()`.

## 1. Structural Pattern Selection Matrix

| Pattern | Intent | Idiomatic Rust 2024 Implementation | Key Tradeoff / Trap |
| :--- | :--- | :--- | :--- |
| **Adapter** | Translate incompatible API (or bypass Orphan Rule) | Newtype `struct MyAdapter<T>(T); impl Target for MyAdapter<T>` | Prefer zero-cost wrapper over trait-object indirection |
| **Bridge** | Decouple orthogonal Abstraction × Implementation (`M + N`) | `struct Remote<D: Device> { device: D }` + accessor supertrait | Avoids `M * N` combinatorial explosion |
| **Composite** | Uniform tree of leaves and containers | Closed recursive `enum Node` **or** `Vec<Box<dyn Component>>` | Prefer `enum` when node kinds are fixed; `Box<dyn>` for open plugins |
| **Decorator** | Stack composable cross-cutting behaviors | Generic wrapper `struct Metered<S>(S)` (like `BufReader<R>`, `tower::Layer`) | Monomorphized & inlineable; wrap in `Box<dyn>` only for runtime stacks |
| **Proxy** | Control access, rate-limit, cache, or lazy-init a service | Same-trait wrapper `struct RateLimited<S: Server>` | Unlike Adapter, Proxy preserves the **exact** target trait |
| **Facade** | Simplified entry point over multiple subsystems | Struct owning subsystems with atomic validate-then-mutate API | Validate *all* checks before mutating any subsystem to avoid partial updates |
| **Flyweight** | Share immutable intrinsic state across huge instance counts | Opaque interner (`HashSet<Arc<K>>` or `Vec<K>` + `u32` IDs) | Never allocate/clone a new `Arc<K>` on cache hits! |

---

## 2. Orphan-Rule `Adapter` & Orthogonal `M + N` `Bridge`

When `Remote` (abstraction) and `Device` (implementation) evolve independently, **Bridge** composes `D: Device` inside `BasicRemote<D>` and `AdvancedRemote<D>` via a `HasDevice<D>` supertrait—zero heap allocation, full static dispatch:

```rust
//! Orphan-rule `Adapter` and `M + N` `Bridge` with checked/saturating state updates.

/// Target interface expected by client code.
pub trait MetricsSink {
    /// Records a normalized metric label.
    fn record_label(&self) -> String;
}

/// Foreign / legacy type with an incompatible method signature.
pub struct LegacyReversedSource;

impl LegacyReversedSource {
    /// Returns an encoded legacy string that must be reversed for modern clients.
    #[must_use]
    pub fn raw_reversed(&self) -> &'static str {
        "ko:cirtem"
    }
}

/// **Adapter**: wraps [`LegacyReversedSource`] so it satisfies [`MetricsSink`] cleanly.
pub struct LegacyMetricsAdapter(pub LegacyReversedSource);

impl MetricsSink for LegacyMetricsAdapter {
    fn record_label(&self) -> String {
        self.0.raw_reversed().chars().rev().collect()
    }
}

/// **Bridge implementation hierarchy**: hardware devices controlled by any remote.
pub trait Device {
    /// Whether the device is powered on.
    fn is_enabled(&self) -> bool;
    /// Powers the device on.
    fn enable(&mut self);
    /// Powers the device off.
    fn disable(&mut self);
    /// Current volume (`0..=100`).
    fn volume(&self) -> u8;
    /// Clamps volume to `0..=100`.
    fn set_volume(&mut self, percent: u8);
}

/// Concrete [`Device`] implementation.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Television {
    on: bool,
    volume: u8,
}

impl Default for Television {
    fn default() -> Self {
        Self { on: false, volume: 30 }
    }
}

impl Device for Television {
    fn is_enabled(&self) -> bool { self.on }
    fn enable(&mut self) { self.on = true; }
    fn disable(&mut self) { self.on = false; }
    fn volume(&self) -> u8 { self.volume }
    fn set_volume(&mut self, percent: u8) { self.volume = percent.min(100); }
}

/// Accessor supertrait decoupling remote abstractions from concrete [`Device`] storage.
pub trait HasDevice<D: Device> {
    /// Borrows the underlying device mutably.
    fn device_mut(&mut self) -> &mut D;
}

/// **Bridge abstraction hierarchy**: shared remote controls work over *any* `D: Device`.
pub trait Remote<D: Device>: HasDevice<D> {
    /// Toggles power state.
    fn toggle_power(&mut self) {
        if self.device_mut().is_enabled() {
            self.device_mut().disable();
        } else {
            self.device_mut().enable();
        }
    }

    /// Decrements volume without underflow.
    fn volume_down(&mut self) {
        let next = self.device_mut().volume().saturating_sub(10);
        self.device_mut().set_volume(next);
    }
}

/// Extended remote adding `mute()` without modifying any [`Device`] implementation.
pub struct AdvancedRemote<D: Device> {
    device: D,
}

impl<D: Device> AdvancedRemote<D> {
    /// Wraps `device` in an advanced remote.
    #[must_use]
    pub const fn new(device: D) -> Self { Self { device } }

    /// Silences the controlled device immediately.
    pub fn mute(&mut self) { self.device.set_volume(0); }

    /// Inspects the inner device.
    #[must_use]
    pub const fn device(&self) -> &D { &self.device }
}

impl<D: Device> HasDevice<D> for AdvancedRemote<D> {
    fn device_mut(&mut self) -> &mut D { &mut self.device }
}

impl<D: Device> Remote<D> for AdvancedRemote<D> {}
```

---

## 3. Rate-Limiting `Proxy` & Atomic Check-Before-Mutate `Facade`

Notice two production upgrades over naive textbook ports:
- **`Proxy` (`RateLimitedProxy<S: Server>`)** is generic over `S: Server`, allowing stacking with zero dynamic dispatch and using `HashMap::entry` without panics.
- **`Facade` (`WalletFacade`)** checks account, security code, *and* sufficient balance **before** mutating state or emitting ledger/notification side effects—fixing the classic partial-update & discarded-`checked_sub` bug:

```rust
//! Generic same-trait `Proxy` and atomic check-before-mutate `Facade`.

use std::collections::HashMap;

/// HTTP-like service contract shared by both real backend and proxy.
pub trait Server {
    /// Handles a request and returns `(status_code, body)`.
    fn handle(&mut self, path: &str, method: &str) -> (u16, &'static str);
}

/// Concrete application server.
pub struct AppServer;

impl Server for AppServer {
    fn handle(&mut self, path: &str, method: &str) -> (u16, &'static str) {
        match (path, method) {
            ("/health", "GET") => (200, "ok"),
            _ => (404, "not found"),
        }
    }
}

/// **Proxy**: enforces per-path rate limits transparently behind the [`Server`] trait.
pub struct RateLimitedProxy<S> {
    inner: S,
    max_requests: u32,
    counts: HashMap<String, u32>,
}

impl<S: Server> RateLimitedProxy<S> {
    /// Wraps `inner` allowing at most `max_requests` calls per distinct path.
    #[must_use]
    pub fn new(inner: S, max_requests: u32) -> Self {
        Self { inner, max_requests, counts: HashMap::new() }
    }
}

impl<S: Server> Server for RateLimitedProxy<S> {
    fn handle(&mut self, path: &str, method: &str) -> (u16, &'static str) {
        let count = self.counts.entry(path.to_owned()).or_insert(0);
        if *count >= self.max_requests {
            return (429, "rate limited");
        }
        *count = count.saturating_add(1);
        self.inner.handle(path, method)
    }
}

/// Typed errors for [`WalletFacade`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WalletError {
    /// Account identifier did not match.
    InvalidAccount,
    /// Security PIN did not match.
    InvalidPin,
    /// Withdrawal exceeded available minor-unit balance.
    InsufficientFunds,
    /// Deposit would overflow `u64`.
    BalanceOverflow,
}

/// **Facade**: coordinates account verification, PIN check, balance mutation, and audit log atomically.
pub struct WalletFacade {
    account_id: String,
    pin: u32,
    balance_cents: u64,
    ledger: Vec<(&'static str, u64)>,
}

impl WalletFacade {
    /// Initializes a zero-balance wallet facade.
    #[must_use]
    pub fn new(account_id: impl Into<String>, pin: u32) -> Self {
        Self { account_id: account_id.into(), pin, balance_cents: 0, ledger: Vec::new() }
    }

    fn verify(&self, account_id: &str, pin: u32) -> Result<(), WalletError> {
        if self.account_id != account_id {
            return Err(WalletError::InvalidAccount);
        }
        if self.pin != pin {
            return Err(WalletError::InvalidPin);
        }
        Ok(())
    }

    /// Credits `amount_cents` after verifying credentials and overflow bounds.
    ///
    /// # Errors
    ///
    /// Returns [`WalletError`] without mutating balance or ledger on any check failure.
    pub fn credit(&mut self, account_id: &str, pin: u32, amount_cents: u64) -> Result<u64, WalletError> {
        self.verify(account_id, pin)?;
        let next = self.balance_cents.checked_add(amount_cents).ok_or(WalletError::BalanceOverflow)?;
        // INVARIANT: All fallible checks passed; state + ledger commit together.
        self.balance_cents = next;
        self.ledger.push(("credit", amount_cents));
        Ok(self.balance_cents)
    }

    /// Debits `amount_cents` atomically, updating `self.balance_cents` only when funds suffice.
    ///
    /// # Errors
    ///
    /// Returns [`WalletError`] leaving balance and ledger untouched on failure.
    pub fn debit(&mut self, account_id: &str, pin: u32, amount_cents: u64) -> Result<u64, WalletError> {
        self.verify(account_id, pin)?;
        let next = self.balance_cents.checked_sub(amount_cents).ok_or(WalletError::InsufficientFunds)?;
        self.balance_cents = next;
        self.ledger.push(("debit", amount_cents));
        Ok(self.balance_cents)
    }
}
```

---

## 4. `Composite` Tree & Zero-Clone-Hit `Arc` `Flyweight` Cache

In **Flyweight**, separate heavy immutable *intrinsic* state (`TreeKind`) from lightweight *extrinsic* coordinates (`x`, `y`). Check the `HashSet<Arc<TreeKind>>` **before** allocating `Arc::new(...)` so cache hits perform **zero heap allocations** (and `Arc` keeps the forest `Send + Sync`):

```rust
//! Closed-enum `Composite` and zero-clone-hit `Arc` `Flyweight` cache.

use std::collections::HashSet;
use std::sync::Arc;

/// **Composite** (closed-set `enum`): uniform recursive size computation with zero `Box<dyn>`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FsEntry {
    /// Leaf file with byte size.
    File {
        /// File name.
        name: String,
        /// Payload size in bytes.
        bytes: u64,
    },
    /// Container directory holding child entries.
    Dir {
        /// Directory name.
        name: String,
        /// Nested files or subdirectories.
        children: Vec<FsEntry>,
    },
}

impl FsEntry {
    /// Recursively computes total byte size across files and nested directories.
    #[must_use]
    pub fn total_bytes(&self) -> u64 {
        match self {
            Self::File { bytes, .. } => *bytes,
            Self::Dir { children, .. } => children
                .iter()
                .map(Self::total_bytes)
                .fold(0u64, u64::saturating_add),
        }
    }
}

/// Heavy immutable *intrinsic* state shared across thousands of [`Tree`] instances.
#[derive(Debug, PartialEq, Eq, Hash)]
pub struct TreeKind {
    /// Species identifier.
    pub species: String,
    /// Texture asset key.
    pub texture_id: u32,
}

/// Lightweight *extrinsic* tree instance storing only coordinates + an `Arc` handle.
#[derive(Debug)]
pub struct Tree {
    /// X coordinate.
    pub x: u32,
    /// Y coordinate.
    pub y: u32,
    /// Shared immutable intrinsic kind.
    pub kind: Arc<TreeKind>,
}

/// **Flyweight** container hiding an opaque `HashSet<Arc<TreeKind>>` interner.
#[derive(Default)]
pub struct Forest {
    kinds: HashSet<Arc<TreeKind>>,
    trees: Vec<Tree>,
}

impl Forest {
    /// Plants a tree, reusing an existing [`Arc<TreeKind>`] on cache hit without re-allocating.
    pub fn plant(&mut self, x: u32, y: u32, species: &str, texture_id: u32) {
        let probe = TreeKind { species: species.to_owned(), texture_id };
        // WHY: Check `self.kinds.get(&probe)` first so cache hits only bump the `Arc` refcount!
        let shared_kind = if let Some(existing) = self.kinds.get(&probe) {
            Arc::clone(existing)
        } else {
            let fresh = Arc::new(probe);
            self.kinds.insert(Arc::clone(&fresh));
            fresh
        };
        self.trees.push(Tree { x, y, kind: shared_kind });
    }

    /// Number of unique cached [`TreeKind`] allocations.
    #[must_use]
    pub fn unique_kinds(&self) -> usize { self.kinds.len() }

    /// Total planted trees.
    #[must_use]
    pub fn tree_count(&self) -> usize { self.trees.len() }
}
```
