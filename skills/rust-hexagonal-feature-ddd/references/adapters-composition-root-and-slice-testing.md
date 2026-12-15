# Edge Adapters, Composition Root & Vertical-Slice Testing (`adapters/http.rs` & `adapters/db.rs`)

## 1. Adapter Translation Responsibilities

| Adapter File | Direction | Responsibilities | Strictly Forbidden |
| :--- | :--- | :--- | :--- |
| **`adapters/http.rs`** | Inbound (Driving) | Deserialize wire DTOs → parse Value Objects → call `OrderService` → map `OrderError` to RFC 9110 status codes (`400`/`422`/`404`/`409`/`402`/`503`) | Business rules, direct SQL queries, leaking `OrderError` internals into `500` bodies |
| **`adapters/db.rs`** | Outbound (Driven) | Serialize `Order` → DB row structs; hydrate `OrderRow` via `Order::rehydrate(...)`; map DB constraint/timeout errors → `RepoError` | Returning `sqlx::Error` from `ports.rs`, bypassing `Order::rehydrate` invariants |
| **`src/main.rs`** | Composition Root | Construct concrete pools/clients, instantiate `OrderServiceImpl::new(repo, gateway)`, mount feature routers | Business logic or scattered global singletons |

> **Framework Integration Note:** In production Axum + SQLx apps, pair these exact boundary types with **`rust-axum-http-services-and-sqlx`** (`Json<PlaceOrderDto>`, `State<Arc<S>>`, `IntoResponse` on `HttpResponse`, and `sqlx::query_as!` + `on_constraint` inside `adapters/db.rs`).

---

## 2. Inbound `adapters/http.rs`: DTO Parsing, Service Invocation & Error Mapping

`adapters/http.rs` depends **only** on `ports::OrderService` and `domain` Value Objects—never on `adapters/db.rs`:

```rust
//! `src/orders/adapters/http.rs` — Inbound HTTP adapter parsing DTOs and mapping `OrderError` to status codes.

use crate::domain::{Currency, Money, Order, OrderError, OrderId, OrderLine, OrderStatus};
use crate::ports::OrderService;

/// Wire DTO parsed from an inbound HTTP request body (e.g., via `axum::Json`).
#[derive(Debug, Clone)]
pub struct PlaceOrderRequest {
    /// Raw client-supplied order ID.
    pub order_id: u64,
    /// Raw `(sku, qty, unit_price_minor, currency_code)` line tuples.
    pub items: Vec<(String, u32, u64, String)>,
}

/// Transport-neutral HTTP response envelope (convert to `axum::response::Response` via `IntoResponse`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HttpResponse {
    /// RFC 9110 HTTP status code.
    pub status: u16,
    /// Redacted or structured response body.
    pub body: String,
}

/// Inbound handler for `POST /orders`: parses wire DTOs into Value Objects, invokes [`OrderService`].
pub async fn handle_place_order<S: OrderService>(
    service: &S,
    req: PlaceOrderRequest,
) -> HttpResponse {
    let parsed = parse_place_order(&req);
    let (id, lines) = match parsed {
        Ok(valid) => valid,
        Err(err) => return map_error_to_http(&err),
    };

    match service.place_order(id, lines).await {
        Ok(order) => HttpResponse { status: 201, body: format_order_summary(&order) },
        Err(err) => map_error_to_http(&err),
    }
}

/// Inbound handler for `POST /orders/{id}/pay`.
pub async fn handle_pay_order<S: OrderService>(service: &S, raw_id: u64) -> HttpResponse {
    let id = match OrderId::new(raw_id) {
        Ok(id) => id,
        Err(err) => return map_error_to_http(&err),
    };
    match service.pay_order(id).await {
        Ok(order) => HttpResponse { status: 200, body: format_order_summary(&order) },
        Err(err) => map_error_to_http(&err),
    }
}

fn parse_place_order(req: &PlaceOrderRequest) -> Result<(OrderId, Vec<OrderLine>), OrderError> {
    let id = OrderId::new(req.order_id)?;
    let mut lines = Vec::with_capacity(req.items.len());
    for (sku, qty, amount_minor, code) in &req.items {
        let currency = match code.as_str() {
            "USD" => Currency::Usd,
            "EUR" => Currency::Eur,
            _ => return Err(OrderError::CurrencyMismatch),
        };
        lines.push(OrderLine::new(sku, *qty, Money::from_minor(*amount_minor, currency))?);
    }
    Ok((id, lines))
}

fn format_order_summary(order: &Order) -> String {
    let state = match order.status() {
        OrderStatus::PendingPayment => "pending",
        OrderStatus::Paid { .. } => "paid",
        OrderStatus::Cancelled => "cancelled",
    };
    format!("order={} status={state} total_minor={}", order.id().get(), order.total().amount_minor())
}

/// Maps pure [`OrderError`] variants to RFC 9110 HTTP status codes at the adapter edge.
#[must_use]
pub fn map_error_to_http(err: &OrderError) -> HttpResponse {
    match err {
        OrderError::InvalidOrderId
        | OrderError::InvalidLineItem
        | OrderError::EmptyOrder
        | OrderError::CurrencyMismatch
        | OrderError::AmountOverflow => HttpResponse { status: 422, body: String::from("invalid order payload") },
        OrderError::NotFound(_) => HttpResponse { status: 404, body: String::from("order not found") },
        OrderError::InvalidStateTransition | OrderError::Conflict => {
            HttpResponse { status: 409, body: String::from("order state conflict") }
        }
        OrderError::PaymentDeclined(_) => HttpResponse { status: 402, body: String::from("payment declined") },
        OrderError::DependencyUnavailable => {
            HttpResponse { status: 503, body: String::from("service temporarily unavailable") }
        }
    }
}
```

---

## 3. Outbound `adapters/db.rs`: Row Hydration, Optimistic Locking & Composition Root

Persistence adapters own flat DB row structs (`OrderRow`), translate rows through `Order::rehydrate(...)`, and enforce optimistic concurrency (`version == stored.version + 1` on updates). Because the same `OrderRepo` trait works for both Postgres (`sqlx`) and in-memory stores, the entire HTTP → Service → Domain → Repo slice tests in microseconds:

```rust
//! `src/orders/adapters/db.rs` — Outbound persistence adapter with flat row hydration & optimistic version check.

use core::future::{Future, ready};
use std::collections::HashMap;
use std::sync::Mutex;

use crate::domain::{Currency, Money, Order, OrderId, OrderLine, OrderStatus};
use crate::ports::{OrderRepo, PaymentError, PaymentGateway, RepoError};

/// Flat persistence record mirroring a SQL table row (never leaked into `domain.rs`!).
#[derive(Debug, Clone)]
pub struct OrderRow {
    /// Primary key.
    pub id: u64,
    /// Serialized `(sku, qty, unit_price_minor, currency_code)` rows.
    pub lines: Vec<(String, u32, u64, &'static str)>,
    /// Status tag (`"pending"`, `"paid"`, `"cancelled"`).
    pub status: &'static str,
    /// Optional payment receipt when `status == "paid"`.
    pub receipt_id: Option<String>,
    /// Optimistic-concurrency version column.
    pub version: u64,
}

impl OrderRow {
    fn from_aggregate(order: &Order) -> Self {
        let lines = order
            .lines()
            .iter()
            .map(|l| {
                let code = match l.unit_price().currency() {
                    Currency::Usd => "USD",
                    Currency::Eur => "EUR",
                };
                (l.sku().to_owned(), l.qty(), l.unit_price().amount_minor(), code)
            })
            .collect();
        let (status, receipt_id) = match order.status() {
            OrderStatus::PendingPayment => ("pending", None),
            OrderStatus::Paid { receipt_id } => ("paid", Some(receipt_id.clone())),
            OrderStatus::Cancelled => ("cancelled", None),
        };
        Self { id: order.id().get(), lines, status, receipt_id, version: order.version() }
    }

    fn into_aggregate(self) -> Result<Order, RepoError> {
        let id = OrderId::new(self.id).map_err(|_| RepoError::Unavailable)?;
        let mut lines = Vec::with_capacity(self.lines.len());
        for (sku, qty, amount, code) in &self.lines {
            let currency = match *code {
                "USD" => Currency::Usd,
                "EUR" => Currency::Eur,
                _ => return Err(RepoError::Unavailable),
            };
            let line = OrderLine::new(sku, *qty, Money::from_minor(*amount, currency))
                .map_err(|_| RepoError::Unavailable)?;
            lines.push(line);
        }
        let status = match self.status {
            "pending" => OrderStatus::PendingPayment,
            "paid" => OrderStatus::Paid { receipt_id: self.receipt_id.ok_or(RepoError::Unavailable)? },
            "cancelled" => OrderStatus::Cancelled,
            _ => return Err(RepoError::Unavailable),
        };
        Order::rehydrate(id, lines, status, self.version).map_err(|_| RepoError::Unavailable)
    }
}

/// In-memory [`OrderRepo`] adapter modeling Postgres row storage + optimistic version locking.
#[derive(Default)]
pub struct InMemoryOrderRepo {
    rows: Mutex<HashMap<u64, OrderRow>>,
}

impl OrderRepo for InMemoryOrderRepo {
    fn find_by_id(&self, id: OrderId) -> impl Future<Output = Result<Option<Order>, RepoError>> + Send {
        let result = (|| {
            let row = {
                let guard = self.rows.lock().map_err(|_| RepoError::Unavailable)?;
                guard.get(&id.get()).cloned()
            };
            row.map(OrderRow::into_aggregate).transpose()
        })();
        ready(result)
    }

    fn save(&self, order: &Order) -> impl Future<Output = Result<(), RepoError>> + Send {
        let result = (|| {
            let row = OrderRow::from_aggregate(order);
            let mut guard = self.rows.lock().map_err(|_| RepoError::Unavailable)?;
            if let Some(existing) = guard.get(&row.id) {
                // INVARIANT: Mirror `UPDATE orders SET ... WHERE id = $1 AND version = $2 - 1`.
                if row.version != existing.version.saturating_add(1) {
                    return Err(RepoError::Conflict);
                }
            }
            guard.insert(row.id, row);
            Ok(())
        })();
        ready(result)
    }
}

/// Deterministic [`PaymentGateway`] fake for microsecond vertical-slice tests.
pub struct FakePaymentGateway {
    /// When `Some(reason)`, simulates a processor decline.
    pub decline_reason: Option<String>,
}

impl PaymentGateway for FakePaymentGateway {
    fn charge(
        &self,
        order_id: OrderId,
        _amount: Money,
    ) -> impl Future<Output = Result<String, PaymentError>> + Send {
        let result = self.decline_reason.as_ref().map_or_else(
            || Ok(format!("rcpt-{}", order_id.get())),
            |reason| Err(PaymentError::Declined(reason.clone())),
        );
        ready(result)
    }
}
```

---

## 4. Composition Root (`src/main.rs`) & Vertical-Slice Wiring

Wire concrete adapters once in `main.rs` (or `orders::wire_service(...)`) so every other layer remains decoupled:

```rust
//! Composition Root wiring `InMemoryOrderRepo` + `FakePaymentGateway` -> `OrderServiceImpl` -> HTTP handlers.

use crate::adapters_db::{FakePaymentGateway, InMemoryOrderRepo};
use crate::ports::OrderServiceImpl;

/// Builds a fully wired Orders application service for tests or local execution.
#[must_use]
pub fn wire_in_memory_orders_service(
    decline_reason: Option<String>,
) -> OrderServiceImpl<InMemoryOrderRepo, FakePaymentGateway> {
    let repo = InMemoryOrderRepo::default();
    let gateway = FakePaymentGateway { decline_reason };
    OrderServiceImpl::new(repo, gateway)
}
```
