# Edition 2024 Hexagonal / DDD: Value Objects, Aggregates & Transactional `UnitOfWork`

Distilled from **`Rust-DDD-kickstart` (Nic Dalmasso, Edition 2024)**, corrected to eliminate all `sqlx::Error` / `#[async_trait]` leakage from the pure `domain` boundary.

## 1. Multi-Crate / Module Hexagonal Dependency Law

```text
  [presentation] (axum / clap CLI: HTTP <-> DTOs)        [infrastructure] (sqlx Postgres, Redis, PASETO)
          │                                                       │
          ▼                                                       ▼
  [application]  (Use Cases, Transaction orchestration) ──► [  domain  ]  (Entities, Value Objects, Repo/UoW Traits)
                                                            (ZERO I/O crates! Pure Rust -> fast tests & Lean 4 ready)
```

- **Inbound Adapters (`presentation`):** Parse HTTP/CLI inputs into Value Objects or Application Commands and invoke an Application Use Case.
- **Application Layer (`application`):** Coordinates `UnitOfWork` transactions across repositories and emits events—never imports `sqlx` or `axum`!
- **Domain Layer (`domain`):** Owns Value Objects, Aggregate Roots, domain business rules, and **Repository / `UnitOfWork` port traits** returning pure `RepositoryError`!
- **Outbound Adapters (`infrastructure`):** Implement `domain` repository/`UnitOfWork` traits over `sqlx::Transaction<'_, Postgres>`, translating `sqlx::Error` → `RepositoryError`.

---

## 2. Complete Pure-Domain Slice: Value Objects, Aggregate Root, GAT `UnitOfWork` & Use Case

Notice how using **Edition 2024 GATs + RPITIT (`+ Send`)** on `UnitOfWork` eliminates `#[async_trait]` heap allocations *and* makes transactional use cases 100% testable in memory with zero mocks or Docker containers:

```rust
//! Pure Edition 2024 Hexagonal / DDD domain + application use case with zero infrastructure leakage.

use core::future::Future;

/// Validated, normalized customer email Value Object ("Parse, Don't Validate").
#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub struct UserEmail(String);

impl UserEmail {
    /// Validates basic `local@domain.tld` structure and normalizes domain casing once at construction.
    ///
    /// # Errors
    ///
    /// Returns [`DomainError::InvalidEmail`] if `raw` is empty, lacks `'@'`, or has an invalid domain.
    pub fn parse(raw: &str) -> Result<Self, DomainError> {
        let trimmed = raw.trim();
        let Some((local, domain)) = trimmed.rsplit_once('@') else {
            return Err(DomainError::InvalidEmail);
        };
        if local.is_empty() || domain.len() < 3 || !domain.contains('.') {
            return Err(DomainError::InvalidEmail);
        }
        Ok(Self(format!("{local}@{}", domain.to_ascii_lowercase())))
    }

    /// Returns the guaranteed-valid email slice (`C-CONV` `as_str`).
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

/// Pure domain & persistence port errors—ZERO `sqlx::Error` or `http::StatusCode` coupling!
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DomainError {
    /// Email failed value-object syntax validation.
    InvalidEmail,
    /// Account is suspended and cannot place orders.
    AccountSuspended,
    /// Email address is already registered to another account.
    DuplicateEmail,
    /// Underlying persistence adapter failed transiently.
    StorageUnavailable,
}

/// Aggregate Root encapsulating account lifecycle invariants (fields private—no direct status mutation!).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Account {
    id: u64,
    email: UserEmail,
    suspended: bool,
}

impl Account {
    /// Registers a new active [`Account`].
    #[must_use]
    pub const fn register(id: u64, email: UserEmail) -> Self {
        Self {
            id,
            email,
            suspended: false,
        }
    }

    /// Domain invariant check before permitting privileged actions.
    ///
    /// # Errors
    ///
    /// Returns [`DomainError::AccountSuspended`] if this account is suspended.
    pub const fn ensure_active(&self) -> Result<(), DomainError> {
        if self.suspended {
            return Err(DomainError::AccountSuspended);
        }
        Ok(())
    }

    /// Unique account identifier.
    #[must_use]
    pub const fn id(&self) -> u64 {
        self.id
    }

    /// Validated account email.
    #[must_use]
    pub const fn email(&self) -> &UserEmail {
        &self.email
    }
}

/// Outbound persistence port for [`Account`] aggregates (Edition 2024 RPITIT, no `#[async_trait]`).
pub trait AccountRepository: Send {
    /// Checks whether `email` is already persisted.
    fn exists_by_email(
        &mut self,
        email: &UserEmail,
    ) -> impl Future<Output = Result<bool, DomainError>> + Send;

    /// Persists a newly registered `account`.
    fn insert(
        &mut self,
        account: &Account,
    ) -> impl Future<Output = Result<(), DomainError>> + Send;
}

/// Outbound audit-trail port coordinated inside the same [`UnitOfWork`] transaction.
pub trait AuditRepository: Send {
    /// Appends an immutable audit entry inside the active transaction.
    fn record_event(
        &mut self,
        account_id: u64,
        action: &'static str,
    ) -> impl Future<Output = Result<(), DomainError>> + Send;
}

/// Transactional Unit of Work coordinating [`AccountRepository`] and [`AuditRepository`] atomically.
pub trait UnitOfWork: Send {
    /// Transaction-scoped account repository adapter.
    type Accounts<'tx>: AccountRepository + 'tx
    where
        Self: 'tx;
    /// Transaction-scoped audit repository adapter.
    type Audits<'tx>: AuditRepository + 'tx
    where
        Self: 'tx;

    /// Borrows both repositories simultaneously over the active transaction (disjoint borrow design!).
    fn repositories(&mut self) -> (Self::Accounts<'_>, Self::Audits<'_>);

    /// Commits all staged writes atomically.
    fn commit(self) -> impl Future<Output = Result<(), DomainError>> + Send;
}

/// Application Use Case: registers an [`Account`] and records `"account.registered"` atomically.
///
/// # Cancel Safety
///
/// If cancelled before `uow.commit().await` completes, `uow` drops uncommitted, rolling back the
/// underlying transaction (`sqlx::Transaction` rolls back automatically on `Drop`!).
///
/// # Errors
///
/// Returns [`DomainError::InvalidEmail`], [`DomainError::DuplicateEmail`], or [`DomainError::StorageUnavailable`].
///
/// # Examples
///
/// ```
/// # use core::future::Future;
/// # use core::pin::pin;
/// # use core::task::{Context, Poll, Waker};
/// # use tier4_ddd_patterns::{InMemoryUow, register_account_use_case};
/// let mut uow = InMemoryUow::default();
/// let account = {
///     let fut = register_account_use_case(&mut uow, 101, "Alice@Example.COM");
/// #   let mut pinned = pin!(fut);
/// #   let mut cx = Context::from_waker(Waker::noop());
/// #   let Poll::Ready(res) = pinned.as_mut().poll(&mut cx) else { panic!("expected ready") };
///     res?
/// };
/// assert_eq!(account.email().as_str(), "Alice@example.com");
/// assert!(uow.committed);
/// assert_eq!(uow.audit_log.len(), 1);
/// # Ok::<(), tier4_ddd_patterns::DomainError>(())
/// ```
pub async fn register_account_use_case<U: UnitOfWork>(
    uow: U,
    next_id: u64,
    raw_email: &str,
) -> Result<Account, DomainError> {
    let email = UserEmail::parse(raw_email)?;
    let mut uow = uow;
    {
        let (mut accounts, mut audits) = uow.repositories();
        if accounts.exists_by_email(&email).await? {
            return Err(DomainError::DuplicateEmail);
        }
        let account = Account::register(next_id, email.clone());
        accounts.insert(&account).await?;
        audits.record_event(account.id(), "account.registered").await?;
    }
    uow.commit().await?;
    Ok(Account::register(next_id, email))
}

/// Zero-dependency in-memory [`UnitOfWork`] adapter proving microsecond pure-domain use-case testing.
#[derive(Debug, Default)]
pub struct InMemoryUow {
    /// Persisted accounts.
    pub accounts: Vec<Account>,
    /// Persisted `(account_id, action)` audit records.
    pub audit_log: Vec<(u64, &'static str)>,
    /// Whether `commit()` succeeded.
    pub committed: bool,
}

/// Borrowed account repo view over [`InMemoryUow::accounts`].
pub struct MemAccountRepo<'a>(&'a mut Vec<Account>);
/// Borrowed audit repo view over [`InMemoryUow::audit_log`].
pub struct MemAuditRepo<'a>(&'a mut Vec<(u64, &'static str)>);

impl AccountRepository for MemAccountRepo<'_> {
    async fn exists_by_email(&mut self, email: &UserEmail) -> Result<bool, DomainError> {
        Ok(self.0.iter().any(|a| a.email() == email))
    }

    async fn insert(&mut self, account: &Account) -> Result<(), DomainError> {
        self.0.push(account.clone());
        Ok(())
    }
}

impl AuditRepository for MemAuditRepo<'_> {
    async fn record_event(&mut self, id: u64, action: &'static str) -> Result<(), DomainError> {
        self.0.push((id, action));
        Ok(())
    }
}

impl UnitOfWork for &mut InMemoryUow {
    type Accounts<'tx>
        = MemAccountRepo<'tx>
    where
        Self: 'tx;
    type Audits<'tx>
        = MemAuditRepo<'tx>
    where
        Self: 'tx;

    fn repositories(&mut self) -> (Self::Accounts<'_>, Self::Audits<'_>) {
        // Disjoint struct-field borrows let both repositories coexist inside one transaction!
        (MemAccountRepo(&mut self.accounts), MemAuditRepo(&mut self.audit_log))
    }

    async fn commit(self) -> Result<(), DomainError> {
        self.committed = true;
        Ok(())
    }
}
```
