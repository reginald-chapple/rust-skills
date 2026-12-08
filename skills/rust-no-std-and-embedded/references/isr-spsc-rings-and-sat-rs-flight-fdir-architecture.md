# Wait-Free ISR SPSC Rings & `sat-rs` Zero-Alloc Flight Pools, Mode Trees & FDIR

Distilled from **The Embedded Rust Book (`concurrency`)** and **Univ. Stuttgart `sat-rs` Flight-Software Architecture (Robin Müller / ESA OPS-SAT)**.

## 1. Wait-Free ISR-to-Main-Task Static SPSC Ring (`Acquire` / `Release`)

An Interrupt Service Routine (ISR) must **never block**. A power-of-two Single-Producer (ISR) / Single-Consumer (main loop) static ring transfers bytes in bounded $O(1)$ cycles without disabling interrupts!

```rust
//! Wait-free ISR SPSC ring and `sat-rs` zero-allocation static packet pool + FDIR escalation.

use core::cell::UnsafeCell;
use core::sync::atomic::{AtomicUsize, Ordering};

/// Wait-free `no_std` SPSC byte ring safe between one ISR producer and one main-loop consumer.
pub struct IsrByteRing<const CAP: usize> {
    // INVARIANT: `CAP` is a power of two; producer owns writes to `buf[head & mask]`, consumer owns reads at `tail & mask`.
    buf: [UnsafeCell<u8>; CAP],
    head: AtomicUsize,
    tail: AtomicUsize,
}

// SAFETY: Single-producer / single-consumer protocol coordinates disjoint slot access via `Acquire`/`Release`.
unsafe impl<const CAP: usize> Sync for IsrByteRing<CAP> {}

impl<const CAP: usize> IsrByteRing<CAP> {
    /// Creates an empty static ring, rejecting non-power-of-two `CAP` at compile time.
    #[must_use]
    pub const fn new() -> Self {
        const {
            assert!(CAP >= 2 && CAP.is_power_of_two(), "CAP must be a power of two >= 2");
        }
        Self {
            buf: [const { UnsafeCell::new(0) }; CAP],
            head: AtomicUsize::new(0),
            tail: AtomicUsize::new(0),
        }
    }

    /// Enqueues `byte` from the ISR without blocking (`Err(byte)` on overflow).
    ///
    /// # Errors
    ///
    /// Returns `Err(byte)` immediately if all `CAP` slots are unread.
    pub fn push_from_isr(&self, byte: u8) -> Result<(), u8> {
        let head = self.head.load(Ordering::Relaxed);
        let tail = self.tail.load(Ordering::Acquire);
        if head.wrapping_sub(tail) == CAP {
            return Err(byte);
        }
        // SAFETY: `head - tail < CAP` guarantees slot `head & (CAP - 1)` is unowned by the consumer.
        unsafe {
            self.buf[head & (CAP - 1)].get().write(byte);
        }
        self.head.store(head.wrapping_add(1), Ordering::Release);
        Ok(())
    }

    /// Pops the oldest byte in the main task (`None` if empty).
    ///
    /// # Examples
    ///
    /// ```
    /// # use tier3_no_std_fdir::IsrByteRing;
    /// static UART_RX: IsrByteRing<4> = IsrByteRing::new();
    /// assert!(UART_RX.push_from_isr(0x7E).is_ok());
    /// assert_eq!(UART_RX.pop_in_task(), Some(0x7E));
    /// assert_eq!(UART_RX.pop_in_task(), None);
    /// ```
    pub fn pop_in_task(&self) -> Option<u8> {
        let tail = self.tail.load(Ordering::Relaxed);
        let head = self.head.load(Ordering::Acquire);
        if tail == head {
            return None;
        }
        // SAFETY: `Acquire` observed `head != tail`, proving the ISR finished writing `tail & (CAP - 1)`.
        let byte = unsafe { self.buf[tail & (CAP - 1)].get().read() };
        self.tail.store(tail.wrapping_add(1), Ordering::Release);
        Some(byte)
    }
}

impl<const CAP: usize> Default for IsrByteRing<CAP> {
    fn default() -> Self {
        Self::new()
    }
}
```

---

## 2. `sat-rs` Flight-Software Architecture: Generational Static Pools, Mode Trees & FDIR

Remote spacecraft and safety-critical controllers prohibit runtime heap allocation (`malloc` fragmentation over multi-year missions is unacceptable) while still needing dynamic routing of **CCSDS / ECSS** packets, hierarchical **Mode Trees**, and autonomous **Fault Detection, Isolation, and Recovery (FDIR)**:

1. **Generational Static Packet Pool:** Fixed array of packet slots where each allocation returns a lightweight `PoolAddr { slot: u16, generation: u16 }`—preventing ABA / use-after-free reads if a stale telemetry handle is queried after its slot was recycled!
2. **Table-Driven Mode & FDIR Escalation:** Subsystems report typed `FaultEvent`s; the FDIR isolator escalates deterministically from local retry → redundant unit switchover → spacecraft `SafeMode` downward propagation:

```rust
/// Generation-checked handle into a zero-heap [`StaticPacketPool`] (ABA-safe!).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PoolAddr {
    slot: u16,
    generation: u16,
}

struct PoolSlot<const MAX_PKT: usize> {
    buf: [u8; MAX_PKT],
    len: usize,
    generation: u16,
    in_use: bool,
}

/// Zero-runtime-allocation packet store modeled on `sat-rs` static CCSDS/ECSS pools.
pub struct StaticPacketPool<const SLOTS: usize, const MAX_PKT: usize> {
    slots: [PoolSlot<MAX_PKT>; SLOTS],
}

impl<const SLOTS: usize, const MAX_PKT: usize> StaticPacketPool<SLOTS, MAX_PKT> {
    /// Initializes all static packet slots at compile/boot time.
    #[must_use]
    pub const fn new() -> Self {
        const {
            assert!(SLOTS > 0 && SLOTS <= u16::MAX as usize);
        }
        Self {
            slots: [const {
                PoolSlot {
                    buf: [0; MAX_PKT],
                    len: 0,
                    generation: 1,
                    in_use: false,
                }
            }; SLOTS],
        }
    }

    /// Stages `packet` into a free static slot, returning an ABA-checked [`PoolAddr`].
    ///
    /// # Errors
    ///
    /// Returns `Err("packet too large")` or `Err("pool exhausted")` without panicking or heap-allocating.
    pub fn add(&mut self, packet: &[u8]) -> Result<PoolAddr, &'static str> {
        if packet.len() > MAX_PKT {
            return Err("packet too large");
        }
        for (idx, slot) in self.slots.iter_mut().enumerate() {
            if !slot.in_use {
                slot.buf[..packet.len()].copy_from_slice(packet);
                slot.len = packet.len();
                slot.in_use = true;
                let Ok(slot_u16) = u16::try_from(idx) else {
                    return Err("pool index overflow");
                };
                return Ok(PoolAddr {
                    slot: slot_u16,
                    generation: slot.generation,
                });
            }
        }
        Err("pool exhausted")
    }

    /// Borrows a staged packet iff `addr.generation` still matches the live slot.
    #[must_use]
    pub fn read(&self, addr: PoolAddr) -> Option<&[u8]> {
        let slot = self.slots.get(usize::from(addr.slot))?;
        if !slot.in_use || slot.generation != addr.generation {
            return None;
        }
        Some(&slot.buf[..slot.len])
    }

    /// Releases `addr`, incrementing the slot generation so stale copies of `addr` fail [`Self::read()`]!
    pub fn free(&mut self, addr: PoolAddr) -> bool {
        let Some(slot) = self.slots.get_mut(usize::from(addr.slot)) else {
            return false;
        };
        if !slot.in_use || slot.generation != addr.generation {
            return false;
        }
        slot.in_use = false;
        slot.len = 0;
        slot.generation = slot.generation.wrapping_add(1).max(1);
        true
    }
}

impl<const SLOTS: usize, const MAX_PKT: usize> Default for StaticPacketPool<SLOTS, MAX_PKT> {
    fn default() -> Self {
        Self::new()
    }
}

/// Hierarchical spacecraft/controller mode (`sat-rs` Mode Tree).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SubsystemMode {
    /// Minimal power/actuation fault-containment mode.
    Safe,
    /// Powered standby awaiting nominal command.
    Idle,
    /// Full mission/closed-loop operation on primary or redundant channel.
    Nominal {
        /// `false` = primary string A, `true` = redundant string B.
        redundant_bus: bool,
    },
}

/// Deterministic FDIR recovery directive computed from consecutive fault counts.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FdirDirective {
    /// Transient fault—retry current bus without mode demotion.
    RetryCurrent,
    /// Persistent primary fault—fail over to redundant hardware string B.
    FailoverRedundant,
    /// Redundant string also faulted—propagate `Safe` mode down the Mode Tree!
    EnterSafeMode,
}

/// Evaluates deterministic FDIR escalation without dynamic allocation.
///
/// # Examples
///
/// ```
/// # use tier3_no_std_fdir::{
/// #     FdirDirective, StaticPacketPool, SubsystemMode, evaluate_fdir_escalation,
/// # };
/// let mut pool: StaticPacketPool<4, 32> = StaticPacketPool::new();
/// let addr = pool.add(b"\x08\x01CCSDS")?;
/// assert_eq!(pool.read(addr), Some(&b"\x08\x01CCSDS"[..]));
/// assert!(pool.free(addr));
/// assert_eq!(pool.read(addr), None); // Stale generation rejected!
///
/// assert_eq!(
///     evaluate_fdir_escalation(SubsystemMode::Nominal { redundant_bus: false }, 3),
///     FdirDirective::FailoverRedundant
/// );
/// assert_eq!(
///     evaluate_fdir_escalation(SubsystemMode::Nominal { redundant_bus: true }, 3),
///     FdirDirective::EnterSafeMode
/// );
/// # Ok::<(), &'static str>(())
/// ```
#[must_use]
pub const fn evaluate_fdir_escalation(
    current_mode: SubsystemMode,
    consecutive_faults: u8,
) -> FdirDirective {
    if consecutive_faults < 3 {
        return FdirDirective::RetryCurrent;
    }
    match current_mode {
        SubsystemMode::Nominal {
            redundant_bus: false,
        } => FdirDirective::FailoverRedundant,
        SubsystemMode::Nominal {
            redundant_bus: true,
        }
        | SubsystemMode::Idle
        | SubsystemMode::Safe => FdirDirective::EnterSafeMode,
    }
}
```
