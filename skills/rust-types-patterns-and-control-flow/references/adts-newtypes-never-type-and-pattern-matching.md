# Algebraic Data Types, Newtypes, Stabilized `!` (`1.100`) & Modern Pattern Matching

Distilled from **The Rust Reference (`types/enum`, `patterns`)**, **`core::convert`**, and **`RELEASES.md` (`1.88`, `1.95`, `1.100`)**.

## 1. Sum Types (`enum`) & `#[repr(transparent)]` Niche-Optimized Newtypes

Make illegal combinations of fields **uncompilable** and give distinct domain identifiers distinct types:

```rust
//! Type-driven state modeling, niche-optimized newtypes, and `!` never-type proofs.

use core::num::NonZeroU64;

/// Strongly typed, non-zero tenant identifier with `Option` niche optimization.
///
/// `size_of::<Option<TenantId>>()` equals `size_of::<u64>()` (`8` bytes) because `0`
/// encodes `None`.
#[repr(transparent)]
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash)]
pub struct TenantId(NonZeroU64);

const _: () = assert!(core::mem::size_of::<Option<TenantId>>() == core::mem::size_of::<u64>());

impl TenantId {
    /// Wraps a raw `u64`, rejecting `0` at the system boundary.
    ///
    /// # Errors
    ///
    /// Returns `Err("tenant id cannot be zero")` if `raw == 0`.
    pub fn try_new(raw: u64) -> Result<Self, &'static str> {
        NonZeroU64::new(raw)
            .map(Self)
            .ok_or("tenant id cannot be zero")
    }

    /// Returns the underlying primitive `u64`.
    #[must_use]
    pub const fn get(self) -> u64 {
        self.0.get()
    }
}

/// Lifecycle state of a replication lease—impossible to hold a `token` while `Expired`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum LeaseState {
    /// Waiting for quorum election after `backoff_ms`.
    Pending {
        /// Milliseconds before next election attempt.
        backoff_ms: u32,
    },
    /// Actively holding quorum lease for `tenant` with fencing `epoch`.
    Active {
        /// Owning tenant.
        tenant: TenantId,
        /// Monotonic fencing token.
        epoch: u64,
    },
    /// Lease revoked or timed out.
    Expired,
}
```

### When to Apply `#[non_exhaustive]` vs. Closed Exhaustiveness

| Boundary | Use `#[non_exhaustive]`? | Reviewer Rationale |
| :--- | :---: | :--- |
| **Public crate `Error` / event enums & `Config` structs** | **Yes** | Allows adding error variants or optional config fields in minor SemVer releases (`0.4.1` / `1.3.0`); external callers must include `_ =>` and construct via builders/`Default` |
| **Internal domain state machines (`LeaseState`)** | **No — and avoid `_ =>`!** | Omitting `#[non_exhaustive]` and wildcard arms ensures adding a 4th state forces a deliberate compile-checked decision at **every** internal `match` |

---

## 2. Stabilized Never Type `!` (`1.100`) & Zero-Overhead Infallible Paths

In Rust `1.100`, `!` is a first-class stable type (and `core::convert::Infallible` is `pub type Infallible = !`):

```rust
/// Generic decoder trait whose infallible implementations set `type Error = !`.
pub trait WireDecode: Sized {
    /// Failure type (`!` when decoding cannot fail).
    type Error;

    /// Decodes a value from `input`.
    ///
    /// # Errors
    ///
    /// Returns `Self::Error` if `input` does not form a valid `Self`.
    fn decode(input: &[u8]) -> Result<Self, Self::Error>;
}

/// Raw byte-length wrapper whose decoding never fails.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PayloadLen(pub usize);

impl WireDecode for PayloadLen {
    type Error = !;

    fn decode(input: &[u8]) -> Result<Self, !> {
        Ok(Self(input.len()))
    }
}

/// Unpacks any infallible [`WireDecode<Error = !>`] with **zero** panic branches.
///
/// # Examples
///
/// ```
/// # use tier1_types::{PayloadLen, decode_infallible};
/// assert_eq!(decode_infallible::<PayloadLen>(b"hello"), PayloadLen(5));
/// ```
#[must_use]
pub fn decode_infallible<T: WireDecode<Error = !>>(input: &[u8]) -> T {
    // WHY: Because `Err(!)` is uninhabited, `let Ok(val) = ...;` is irrefutable in Rust 1.100!
    let Ok(val) = T::decode(input);
    val
}
```

---

## 3. `let`-`else`, `let` Chains (`1.88`), `if let` Match Guards (`1.95`) & Slice Patterns

Combine modern pattern constructs to keep control flow linear, flat, and branch-complete:

```rust
/// Classified binary frame extracted from a raw packet buffer.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ClassifiedFrame<'a> {
    /// Control heartbeat carrying a validated non-zero [`TenantId`].
    Heartbeat(TenantId),
    /// Data payload carrying version `1..=3` and remaining slice bytes.
    Data {
        /// Wire protocol version (`1..=3`).
        version: u8,
        /// Uncopied payload slice.
        body: &'a [u8],
    },
    /// Rejected or unrecognized packet.
    Rejected(&'static str),
}

/// Classifies a packet using slice patterns, `let`-`else`, and Rust 1.95 `if let` match guards.
///
/// # Examples
///
/// ```
/// # use tier1_types::{ClassifiedFrame, TenantId, classify_packet};
/// let hb = [b'H', 0, 0, 0, 0, 0, 0, 0, 9];
/// assert_eq!(classify_packet(Some(&hb)), ClassifiedFrame::Heartbeat(TenantId::try_new(9).unwrap()));
///
/// let data = [b'D', 2, 0xAA, 0xBB];
/// assert_eq!(classify_packet(Some(&data)), ClassifiedFrame::Data { version: 2, body: &[0xAA, 0xBB] });
/// assert_eq!(classify_packet(Some(&[b'H', 0, 0, 0, 0, 0, 0, 0, 0])), ClassifiedFrame::Rejected("invalid header"));
/// ```
#[must_use]
pub fn classify_packet(packet: Option<&[u8]>) -> ClassifiedFrame<'_> {
    // 1. `let`-`else` flat guard for missing or empty buffers:
    let Some(bytes) = packet else {
        return ClassifiedFrame::Rejected("missing packet");
    };
    if bytes.is_empty() {
        return ClassifiedFrame::Rejected("empty packet");
    }

    // 2. Slice destructuring + `@` range binding + Rust 1.95 `if let` match guard:
    match bytes {
        [b'H', id_bytes @ ..]
            if let Ok(arr) = <[u8; 8]>::try_from(id_bytes)
                && let Ok(tenant) = TenantId::try_new(u64::from_be_bytes(arr)) =>
        {
            ClassifiedFrame::Heartbeat(tenant)
        }
        [b'D', version @ 1..=3, body @ ..] => ClassifiedFrame::Data {
            version: *version,
            body,
        },
        _ => ClassifiedFrame::Rejected("invalid header"),
    }
}
```
