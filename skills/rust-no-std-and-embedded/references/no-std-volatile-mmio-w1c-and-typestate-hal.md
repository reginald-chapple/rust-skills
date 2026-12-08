# `#![no_std]` Layering, Policy-Typed `volatile` MMIO (`W1C`) & Typestate Drivers

Distilled from **The Embedded Rust Book**, **Comprehensive Rust (`bare-metal/microcontrollers`)**, and **`RELEASES.md` (`1.90`, `1.98`, `1.100`)**.

## 1. Policy-Typed Reference-Free `volatile` MMIO (`W1C` Corruption Prevention)

Two fatal embedded bugs in C and naive Rust drivers:
1. Casting `0x4001_1000 as *mut UartRegs` to `&mut UartRegs`: creating `&mut` over hardware registers invites LLVM dead-store elimination and speculative reads!
2. Performing `status |= CLEAR_BIT` on a **Write-1-to-Clear (`W1C`)** interrupt status register: reading `0b0101` and writing back `0b0101 | 0b0010` writes `1` to bits `0` and `2`, **wiping two unhandled hardware interrupts**!

Encode access capabilities as zero-sized policy markers around `*mut u32`:

```rust
//! `#![no_std]`-compatible policy-typed `volatile` MMIO (`W1C` safe) and move-only typestate HAL pins.

use core::marker::PhantomData;

/// Marker for read-only hardware status/counter registers.
pub struct ReadOnly;
/// Marker for standard read/write configuration registers.
pub struct ReadWrite;
/// Marker for Write-1-to-Clear interrupt flag registers (forbids Read-Modify-Write!).
pub struct Write1ToClear;

/// Zero-overhead typed MMIO register wrapper that **never** materializes `&T` or `&mut T`.
#[repr(transparent)]
pub struct MmioReg<T: Copy, Policy> {
    addr: *mut T,
    _policy: PhantomData<Policy>,
}

impl<T: Copy, Policy> MmioReg<T, Policy> {
    /// Wraps a hardware or simulated register pointer.
    ///
    /// For fixed physical MCU addresses, pass `core::ptr::without_provenance_mut(0x4000_1000)`.
    ///
    /// # Safety
    ///
    /// `addr` must be properly aligned for `T` and point to a valid MMIO register (or live
    /// test memory) for the lifetime of this `MmioReg`.
    #[must_use]
    pub const unsafe fn from_ptr(addr: *mut T) -> Self {
        Self {
            addr,
            _policy: PhantomData,
        }
    }
}

impl<T: Copy> MmioReg<T, ReadOnly> {
    /// Performs a single `read_volatile` load.
    #[must_use]
    pub fn read(&self) -> T {
        // SAFETY: `self.addr` was validated aligned and readable at construction (`from_ptr`).
        unsafe { self.addr.read_volatile() }
    }
}

impl<T: Copy> MmioReg<T, ReadWrite> {
    /// Performs a single `read_volatile` load.
    #[must_use]
    pub fn read(&self) -> T {
        // SAFETY: `self.addr` was validated aligned and readable at construction.
        unsafe { self.addr.read_volatile() }
    }

    /// Performs a single `write_volatile` store.
    pub fn write(&self, val: T) {
        // SAFETY: `self.addr` was validated aligned and writable at construction.
        unsafe {
            self.addr.write_volatile(val);
        }
    }
}

impl MmioReg<u32, Write1ToClear> {
    /// Reads active status flags (`read_volatile`).
    #[must_use]
    pub fn active_flags(&self) -> u32 {
        // SAFETY: `self.addr` was validated aligned and readable at construction.
        unsafe { self.addr.read_volatile() }
    }

    /// Clears **only** the `mask` bits by writing `mask` directly—never merging prior `active_flags()`!
    ///
    /// # Examples
    ///
    /// ```
    /// # use tier3_no_std_fdir::{MmioReg, Write1ToClear};
    /// let mut fake_hw_isr_reg = 0b0101_u32;
    /// // SAFETY: Pointing at aligned local `u32` simulating an MMIO register in host doctest.
    /// let isr_status = unsafe { MmioReg::<u32, Write1ToClear>::from_ptr(&raw mut fake_hw_isr_reg) };
    /// assert_eq!(isr_status.active_flags(), 0b0101);
    /// isr_status.clear_flags(0b0001); // Writes ONLY `0b0001` (no accidental RMW of bit 2!)
    /// assert_eq!(fake_hw_isr_reg, 0b0001);
    /// ```
    pub fn clear_flags(&self, mask: u32) {
        // WHY: `Write1ToClear` exposes NO `.modify(|old| ...)` API, making accidental W1C RMW impossible!
        // SAFETY: `self.addr` was validated aligned and writable at construction.
        unsafe {
            self.addr.write_volatile(mask);
        }
    }
}
```

---

## 2. Move-Only Typestate Peripherals & `embedded-hal`-Style Mockable Drivers

Encode hardware pin/bus configuration states as zero-sized type parameters on **non-`Copy`, non-`Clone`** handles so calling `.set_high()` on an unconfigured pin is a compile-time error—and write higher-level device drivers against traits so 100% of protocol logic runs in host tests without hardware!

```rust
/// Unconfigured power-on-reset GPIO state.
pub struct FloatingInput;
/// Configured push-pull digital output state.
pub struct PushPullOutput;

/// Linear (non-`Copy`, non-`Clone`) GPIO pin parameterized by hardware mode `Mode`.
pub struct GpioPin<const PIN: u8, Mode> {
    latched_high: bool,
    _mode: PhantomData<Mode>,
}

impl<const PIN: u8> GpioPin<PIN, FloatingInput> {
    /// Claims pin `PIN` in its power-on [`FloatingInput`] state.
    #[must_use]
    pub const fn claim() -> Self {
        Self {
            latched_high: false,
            _mode: PhantomData,
        }
    }

    /// Consumes the input pin and reconfigures it into [`PushPullOutput`] (`0` runtime bytes overhead).
    #[must_use]
    pub const fn into_push_pull_output(self, initial_high: bool) -> GpioPin<PIN, PushPullOutput> {
        GpioPin {
            latched_high: initial_high,
            _mode: PhantomData,
        }
    }
}

impl<const PIN: u8> GpioPin<PIN, PushPullOutput> {
    /// Drives output pin high (method does **not** exist on [`GpioPin<PIN, FloatingInput>`]!).
    pub fn set_high(&mut self) {
        self.latched_high = true;
    }

    /// Drives output pin low.
    pub fn set_low(&mut self) {
        self.latched_high = false;
    }

    /// Returns current latched level.
    #[must_use]
    pub const fn is_set_high(&self) -> bool {
        self.latched_high
    }
}

/// Minimal `embedded-hal` `1.0`-style atomic SPI device boundary (manages CS framing per transaction).
pub trait SpiDevice {
    /// Bus error type (`core::fmt::Debug` for diagnostics, never panics).
    type Error: core::fmt::Debug;

    /// Asserts CS, writes `tx` and reads `rx` atomically, then deasserts CS.
    ///
    /// # Errors
    ///
    /// Returns `Self::Error` if the bus transaction times out or faults.
    fn transfer(&mut self, rx: &mut [u8], tx: &[u8]) -> Result<(), Self::Error>;
}

/// Platform-independent barometer driver testable on macOS/Linux via a mock [`SpiDevice`].
///
/// # Errors
///
/// Propagates `B::Error` on bus fault.
///
/// # Examples
///
/// ```
/// # use tier3_no_std_fdir::{GpioPin, SpiDevice, read_sensor_who_am_i};
/// struct MockSpi;
/// impl SpiDevice for MockSpi {
///     type Error = ();
///     fn transfer(&mut self, rx: &mut [u8], tx: &[u8]) -> Result<(), ()> {
///         assert_eq!(tx[0], 0x8F); // Read mask `0x80 | WHO_AM_I (0x0F)`
///         rx.copy_from_slice(&[0x00, 0xB1]);
///         Ok(())
///     }
/// }
/// let mut pin = GpioPin::<5, _>::claim().into_push_pull_output(false);
/// pin.set_high();
/// assert!(pin.is_set_high());
/// assert_eq!(read_sensor_who_am_i(&mut MockSpi)?, 0xB1);
/// # Ok::<(), ()>(())
/// ```
pub fn read_sensor_who_am_i<B: SpiDevice>(bus: &mut B) -> Result<u8, B::Error> {
    let mut rx = [0_u8; 2];
    bus.transfer(&mut rx, &[0x80 | 0x0F, 0x00])?;
    Ok(rx[1])
}
```
