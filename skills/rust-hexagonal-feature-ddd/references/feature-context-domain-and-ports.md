# Feature-First Bounded Contexts: `domain.rs`, `ports.rs` & `service.rs`

## 1. Canonical Feature-Sliced Hexagonal Layout

Organize the application by **feature / bounded context** so all code for one business capability lives together, while enforcing hexagonal boundaries *inside* each feature via Rust module privacy:

```text
src/
├── main.rs                    # Composition Root: constructs pools/clients, wires services & routers
├── orders/                    # Bounded Context: Orders
│   ├── mod.rs                 # Public feature boundary (exposes router/facade & wiring fn ONLY)
│   ├── domain.rs              # Pure Rust: Value Objects, Order Aggregate Root, DomainError (0 I/O deps)
│   ├── ports.rs               # Traits: outbound (OrderRepo, PaymentGateway) + inbound (OrderService)
│   ├── service.rs             # Use-case orchestration: OrderServiceImpl<R, G> (0 I/O deps)
│   └── adapters/
│       ├── mod.rs
│       ├── http.rs            # Inbound adapter: HTTP DTO <-> Value Objects, OrderError -> HTTP status
│       ├── db.rs              # Outbound adapter: SQLx/DB rows <-> Order::rehydrate, RepoError mapping
│       └── payment.rs         # Outbound adapter: Stripe/HTTP client -> PaymentGateway
└── billing/                   # Sibling Bounded Context (cannot touch orders/adapters/db.rs!)
    ├── mod.rs
    ├── domain.rs
    ├── ports.rs
    └── adapters/
```

### Boundary & Cross-Context Laws
- **Dependency arrow inside a feature:** `adapters/{http,db,payment}` → `service` / `ports` → `domain`. **`domain.rs` imports nothing from `ports.rs`, `service.rs`, `adapters/`, `axum`, or `sqlx`!**
- **Cross-feature isolation:** `billing` must never import `orders::adapters::db` or `orders::domain` internals. Either pass a narrow trait defined in `billing/ports.rs` (implemented by an adapter calling `orders`'s public service port) or publish an integration event.
- **When to split into workspace crates:** Start as modules in one crate (`src/orders/...`) for speed. Extract `crates/orders-domain` only when multiple binaries share it or you want `cargo tree -p orders-domain` to reject accidental I/O dependencies in CI.

---

## 2. Pure `domain.rs`: Value Objects, `Order` Aggregate Root & Invariants

Every invariant lives in `domain.rs`. Money uses integer minor units (`i64`/`u64` cents) paired with `Currency`, and illegal state transitions (e.g., paying a cancelled order) fail deterministically:

```rust
//! `src/orders/domain.rs` — Pure Rust tactical DDD: Value Objects, Aggregate Root, and Domain Errors.

/// Strongly typed order identifier (prevents mixing `OrderId` with `CustomerId`).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub struct OrderId(u64);

impl OrderId {
    /// Constructs a validated non-zero [`OrderId`].
    ///
    /// # Errors
    ///
    /// Returns [`OrderError::InvalidOrderId`] when `raw == 0`.
    pub const fn new(raw: u64) -> Result<Self, OrderError> {
        if raw == 0 {
            return Err(OrderError::InvalidOrderId);
        }
        Ok(Self(raw))
    }

    /// Underlying numeric identifier for persistence/DTO serialization.
    #[must_use]
    pub const fn get(self) -> u64 { self.0 }
}

/// Supported ISO-4217 currencies.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Currency {
    /// US Dollar.
    Usd,
    /// Euro.
    Eur,
}

/// Minor-unit monetary Value Object (zero `f64` rounding drift!).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Money {
    amount_minor: u64,
    currency: Currency,
}

impl Money {
    /// Constructs a monetary amount in minor units (e.g. cents).
    #[must_use]
    pub const fn from_minor(amount_minor: u64, currency: Currency) -> Self {
        Self { amount_minor, currency }
    }

    /// Minor-unit amount.
    #[must_use]
    pub const fn amount_minor(self) -> u64 { self.amount_minor }

    /// Currency code.
    #[must_use]
    pub const fn currency(self) -> Currency { self.currency }

    /// Adds two amounts after verifying matching currencies and overflow bounds.
    ///
    /// # Errors
    ///
    /// Returns [`OrderError::CurrencyMismatch`] or [`OrderError::AmountOverflow`].
    pub const fn checked_add(self, rhs: Self) -> Result<Self, OrderError> {
        if self.currency as u8 != rhs.currency as u8 {
            return Err(OrderError::CurrencyMismatch);
        }
        match self.amount_minor.checked_add(rhs.amount_minor) {
            Some(total) => Ok(Self { amount_minor: total, currency: self.currency }),
            None => Err(OrderError::AmountOverflow),
        }
    }
}

/// Validated order line item (private fields guarantee `qty >= 1` and non-empty SKU).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OrderLine {
    sku: String,
    qty: u32,
    unit_price: Money,
}

impl OrderLine {
    /// Parses and validates a single line item.
    ///
    /// # Errors
    ///
    /// Returns [`OrderError::InvalidLineItem`] if `sku` is blank or `qty == 0`.
    pub fn new(sku: &str, qty: u32, unit_price: Money) -> Result<Self, OrderError> {
        let trimmed = sku.trim();
        if trimmed.is_empty() || qty == 0 {
            return Err(OrderError::InvalidLineItem);
        }
        Ok(Self { sku: trimmed.to_owned(), qty, unit_price })
    }

    /// Computes `qty * unit_price` with overflow checking.
    ///
    /// # Errors
    ///
    /// Returns [`OrderError::AmountOverflow`] on `u64` multiplication overflow.
    pub const fn line_total(&self) -> Result<Money, OrderError> {
        match self.unit_price.amount_minor.checked_mul(self.qty as u64) {
            Some(total) => Ok(Money::from_minor(total, self.unit_price.currency)),
            None => Err(OrderError::AmountOverflow),
        }
    }

    /// Product SKU.
    #[must_use]
    pub fn sku(&self) -> &str { &self.sku }
    /// Quantity ordered (`>= 1`).
    #[must_use]
    pub const fn qty(&self) -> u32 { self.qty }
    /// Unit price.
    #[must_use]
    pub const fn unit_price(&self) -> Money { self.unit_price }
}

/// Explicit lifecycle states of an [`Order`] Aggregate Root.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum OrderStatus {
    /// Created and awaiting payment capture.
    PendingPayment,
    /// Payment captured with gateway receipt reference.
    Paid {
        /// External payment receipt identifier.
        receipt_id: String,
    },
    /// Cancelled prior to fulfillment.
    Cancelled,
}

/// Pure domain & application errors—zero HTTP status codes or `sqlx` types!
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum OrderError {
    /// Order ID was zero.
    InvalidOrderId,
    /// Line item had blank SKU or zero quantity.
    InvalidLineItem,
    /// Attempted to place an order with zero lines.
    EmptyOrder,
    /// Mixed currencies inside a single order.
    CurrencyMismatch,
    /// Monetary calculation overflowed `u64`.
    AmountOverflow,
    /// State transition is illegal in the current [`OrderStatus`].
    InvalidStateTransition,
    /// Order was not found in persistence.
    NotFound(OrderId),
    /// Optimistic-concurrency or duplicate-key conflict.
    Conflict,
    /// Payment gateway declined the charge.
    PaymentDeclined(String),
    /// Downstream storage or payment dependency is transiently unavailable.
    DependencyUnavailable,
}

/// Aggregate Root protecting order lifecycle, currency consistency, and optimistic version.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Order {
    id: OrderId,
    lines: Vec<OrderLine>,
    total: Money,
    status: OrderStatus,
    version: u64,
}

impl Order {
    /// Places a new [`Order`] in [`OrderStatus::PendingPayment`], verifying non-empty lines and total.
    ///
    /// # Errors
    ///
    /// Returns [`OrderError::EmptyOrder`], [`OrderError::CurrencyMismatch`], or [`OrderError::AmountOverflow`].
    pub fn place(id: OrderId, lines: Vec<OrderLine>) -> Result<Self, OrderError> {
        let first = lines.first().ok_or(OrderError::EmptyOrder)?;
        let mut total = Money::from_minor(0, first.unit_price().currency());
        for line in &lines {
            total = total.checked_add(line.line_total()?)?;
        }
        Ok(Self { id, lines, total, status: OrderStatus::PendingPayment, version: 1 })
    }

    /// Rehydrates an [`Order`] from persistence while still validating structural invariants.
    ///
    /// # Errors
    ///
    /// Returns [`OrderError`] if stored lines are empty or currency/total invariants fail.
    pub fn rehydrate(
        id: OrderId,
        lines: Vec<OrderLine>,
        status: OrderStatus,
        version: u64,
    ) -> Result<Self, OrderError> {
        let mut order = Self::place(id, lines)?;
        order.status = status;
        order.version = version;
        Ok(order)
    }

    /// Transitions `PendingPayment -> Paid`, advancing the optimistic version.
    ///
    /// # Errors
    ///
    /// Returns [`OrderError::InvalidStateTransition`] if the order is already paid or cancelled.
    pub fn mark_paid(&mut self, receipt_id: String) -> Result<(), OrderError> {
        if !matches!(self.status, OrderStatus::PendingPayment) {
            return Err(OrderError::InvalidStateTransition);
        }
        self.status = OrderStatus::Paid { receipt_id };
        self.version = self.version.saturating_add(1);
        Ok(())
    }

    /// Cancels an unpaid order.
    ///
    /// # Errors
    ///
    /// Returns [`OrderError::InvalidStateTransition`] if already paid or cancelled.
    pub fn cancel(&mut self) -> Result<(), OrderError> {
        if !matches!(self.status, OrderStatus::PendingPayment) {
            return Err(OrderError::InvalidStateTransition);
        }
        self.status = OrderStatus::Cancelled;
        self.version = self.version.saturating_add(1);
        Ok(())
    }

    /// Order identifier.
    #[must_use]
    pub const fn id(&self) -> OrderId { self.id }
    /// Validated order lines.
    #[must_use]
    pub fn lines(&self) -> &[OrderLine] { &self.lines }
    /// Pre-validated total amount.
    #[must_use]
    pub const fn total(&self) -> Money { self.total }
    /// Current lifecycle status.
    #[must_use]
    pub const fn status(&self) -> &OrderStatus { &self.status }
    /// Monotonic optimistic-locking version.
    #[must_use]
    pub const fn version(&self) -> u64 { self.version }
}
```

---

## 3. `ports.rs` & `service.rs`: Inbound + Outbound Edition 2024 RPITIT Ports

`ports.rs` defines both **outbound ports** (`OrderRepo`, `PaymentGateway`) and the **inbound port** (`OrderService`) using native Edition 2024 `-> impl Future<...> + Send`. `service.rs` wires the workflow generically with zero concrete I/O dependencies:

```rust
//! `src/orders/ports.rs` + `service.rs` — Outbound/inbound RPITIT ports and pure application service.

use core::future::Future;

use crate::domain::{Money, Order, OrderError, OrderId, OrderLine};

/// Outbound persistence error mapped by `adapters/db.rs` (zero `sqlx` leakage).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RepoError {
    /// Optimistic-concurrency version mismatch or duplicate key.
    Conflict,
    /// Storage backend transiently unreachable.
    Unavailable,
}

/// Outbound payment gateway error mapped by `adapters/payment.rs`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum PaymentError {
    /// Card/account declined by processor.
    Declined(String),
    /// Payment provider timed out or returned 5xx.
    Unavailable,
}

/// **Outbound Port**: persistence contract required by the Orders context.
pub trait OrderRepo: Send + Sync {
    /// Fetches an order by [`OrderId`], returning `Ok(None)` if absent.
    fn find_by_id(&self, id: OrderId) -> impl Future<Output = Result<Option<Order>, RepoError>> + Send;
    /// Inserts or updates `order` enforcing optimistic concurrency on `order.version()`.
    fn save(&self, order: &Order) -> impl Future<Output = Result<(), RepoError>> + Send;
}

/// **Outbound Port**: external payment capture contract required by the Orders context.
pub trait PaymentGateway: Send + Sync {
    /// Charges `amount` for `order_id` and returns the processor receipt identifier.
    fn charge(
        &self,
        order_id: OrderId,
        amount: Money,
    ) -> impl Future<Output = Result<String, PaymentError>> + Send;
}

/// **Inbound Port**: use-case surface exposed to HTTP, CLI, or gRPC driving adapters.
pub trait OrderService: Send + Sync {
    /// Places a new pending order and persists it.
    fn place_order(
        &self,
        id: OrderId,
        lines: Vec<OrderLine>,
    ) -> impl Future<Output = Result<Order, OrderError>> + Send;

    /// Charges the payment gateway and transitions an existing order to `Paid`.
    fn pay_order(&self, id: OrderId) -> impl Future<Output = Result<Order, OrderError>> + Send;
}

/// Concrete application service composing [`OrderRepo`] and [`PaymentGateway`] statically.
pub struct OrderServiceImpl<R, G> {
    repo: R,
    payments: G,
}

impl<R: OrderRepo, G: PaymentGateway> OrderServiceImpl<R, G> {
    /// Constructs the service with injected outbound adapters.
    #[must_use]
    pub const fn new(repo: R, payments: G) -> Self {
        Self { repo, payments }
    }
}

impl<R: OrderRepo, G: PaymentGateway> OrderService for OrderServiceImpl<R, G> {
    async fn place_order(&self, id: OrderId, lines: Vec<OrderLine>) -> Result<Order, OrderError> {
        let order = Order::place(id, lines)?;
        self.repo.save(&order).await.map_err(map_repo_err)?;
        Ok(order)
    }

    async fn pay_order(&self, id: OrderId) -> Result<Order, OrderError> {
        let mut order = self
            .repo
            .find_by_id(id)
            .await
            .map_err(map_repo_err)?
            .ok_or(OrderError::NotFound(id))?;
        let receipt = self
            .payments
            .charge(order.id(), order.total())
            .await
            .map_err(map_payment_err)?;
        order.mark_paid(receipt)?;
        self.repo.save(&order).await.map_err(map_repo_err)?;
        Ok(order)
    }
}

const fn map_repo_err(err: RepoError) -> OrderError {
    match err {
        RepoError::Conflict => OrderError::Conflict,
        RepoError::Unavailable => OrderError::DependencyUnavailable,
    }
}

fn map_payment_err(err: PaymentError) -> OrderError {
    match err {
        PaymentError::Declined(reason) => OrderError::PaymentDeclined(reason),
        PaymentError::Unavailable => OrderError::DependencyUnavailable,
    }
}
```
