---
name: rust-no-std-and-embedded
description: >-
  Guides bare-metal #![no_std] firmware, volatile MMIO registers, typestate
  PAC/HAL drivers (embedded-hal), ISR concurrency, and zero-allocation sat-rs
  flight-software FDIR systems in Rust 2024: host-testable #![cfg_attr(not(test),
  no_std)] layering, #[panic_handler] and #[unsafe(link_section)], reference-free
  read_volatile/write_volatile MMIO with Write-1-to-Clear (W1C) type policies,
  move-only pin typestates, deadlock-free ISR SPSC atomic rings and
  critical-section, and sat-rs generational static packet pools, hierarchical
  Mode Trees, and FDIR fault recovery. Use when writing MCU firmware, no_std
  libraries, embedded drivers, or safety-critical flight/control software.
---

# Bare-Metal `#![no_std]`, `volatile` MMIO, Typestate HAL & Flight FDIR

Deterministic embedded and space/flight-software patterns distilled from **The Embedded Rust Book (`src/doc/embedded-book`)**, **Comprehensive Rust (`bare-metal/microcontrollers`)**, **Univ. Stuttgart `sat-rs` Flight Software Architecture (ESA OPS-SAT)**, and **`RELEASES.md` (`1.90`–`1.100.1`)**.

> **Scope Distinction:** Use **`rust-no-std-and-embedded`** for `#![no_std]`/`#![no_main]` layering, `volatile` MMIO registers, `embedded-hal` typestate drivers, ISR rings, and zero-allocation flight/FDIR architectures. Use **`rust-unsafe-soundness-memory-and-ffi`** for general C FFI and Strict Provenance, **`rust-concurrency-atomics-and-async-core`** for OS-hosted threads and futures, and **`rust-cargo-workspaces-features-and-targets`** for Cargo workspace profiles.

## Core `#![no_std]`, Embedded & Flight-Software Rules

### 1. `#![cfg_attr(not(test), no_std)]` Layering & Bare-Metal Linkage
- **Keep firmware logic testable on the host:** Gate `#![cfg_attr(not(test), no_std)]` on protocol, control, HAL-mocked driver, and FDIR crates so `cargo test`, `cargo test --doc`, and `cargo miri test` run at native workstation speed while firmware binaries build `#![no_std]` + `#![no_main]` with `panic = "abort"`.
- **Edition 2024 linker & runtime symbol hygiene:** Annotate vector tables and boot entrypoints with `#[unsafe(link_section = ".vector_table.reset_vector")]` and `#[unsafe(no_mangle)]`. Never hand-roll global `memcpy`/`memset`/`strlen` symbols with mismatched signatures (`1.98`/`1.99` `invalid_runtime_symbol_definitions` denies ABI-corrupting definitions!).

### 2. Reference-Free `volatile` MMIO & Write-1-to-Clear (`W1C`) Safety
- **Never form `&RegBlock` or `&mut u32` over MMIO addresses:** Rust references grant LLVM permission to speculate, deduplicate, or elide loads/stores! Store peripheral addresses as raw `*mut T` (using `ptr::without_provenance_mut(ADDR)`) and touch hardware **solely** via **`read_volatile`** and **`write_volatile`** (`1.90` permits volatile access to non-Rust addresses including `0x0`; `1.100` permits volatile traps on non-AM memory).
- **Ban read-modify-write on `W1C` status registers:** Executing `status.write(status.read() | CLEAR_TX)` writes `1` back to *every other* active interrupt flag, silently dropping concurrent hardware interrupts! Encode `ReadOnly`, `WriteOnly`, `ReadWrite`, and `Write1ToClear` register permissions as zero-sized marker types.

### 3. Move-Only Typestate Peripherals & `embedded-hal` `1.0` Drivers
- **Compile-time pin/clock exclusivity:** Peripheral and GPIO pin handles must be **non-`Copy`, non-`Clone` linear values**. Reconfiguring `Pin<Disabled>` → `Pin<PushPullOutput>` consumes `self` by value, making illegal pin operations or duplicate peripheral ownership uncompilable.
- **Portable driver boundaries:** Depend on `embedded-hal` (`1.0`) traits (`spi::SpiDevice` rather than raw `SpiBus` so chip-select assertion and bus sharing stay atomic; `i2c::I2c`, `digital::OutputPin`) and propagate `Result<T, E>` without ever panicking inside driver code.

### 4. Deadlock-Free ISR Concurrency (Wait-Free SPSC Rings & `critical-section`)
- **Never acquire a blocking spinlock inside an ISR:** Preempting a main-thread lock holder deadlocks a single-core MCU instantly! Transfer bytes/events between ISRs and the main loop via wait-free **SPSC static ring buffers** (`Acquire`/`Release` indices where `target_has_atomic` exists) or short, bounded `critical_section::with(|cs| ...)` blocks.

### 5. Zero-Runtime-Allocation Flight Architecture (`sat-rs` Pools, Mode Trees & FDIR)
- **Zero post-init heap allocation (`sat-rs`):** Pre-allocate fixed static pools for variable-size **CCSDS / ECSS** telemetry & telecommand packets, passing generation-checked handles (`PoolAddr { slot, generation }`) instead of `Box`/`Vec` so heap fragmentation and OOM are impossible in flight.
- **Hierarchical Mode Trees & FDIR:** Propagate mode commands (`SAFE`, `IDLE`, `NOMINAL`) down a tree of subsystem state machines governed by explicit transition tables, and route typed fault events (`Severity`, `Subsystem`, `EventId`) into an autonomous **FDIR (Fault Detection, Isolation, and Recovery)** isolator (`Retry` → `FailoverRedundant` → `CommandSafeMode`).

## Embedded & `#![no_std]` Verification Commands

```sh
# 1. Verify full host unit tests + doctests + strict Clippy on dual-targeted no_std crates
cargo test --all-features && cargo test --doc --all-features
cargo clippy --all-targets --all-features -- -D warnings -D invalid_runtime_symbol_definitions

# 2. Verify pure `#![no_std]` target check (e.g., Cortex-M4F or RISC-V when target stdlib is installed)
# cargo check --target thumbv7em-none-eabihf --no-default-features
```

## References
- [`#![no_std]` Layering, Policy-Typed `volatile` MMIO (`W1C`) & Typestate Drivers](./references/no-std-volatile-mmio-w1c-and-typestate-hal.md) — Host-testable `#![cfg_attr(not(test), no_std)]` setup, reference-free `MmioReg<T, Policy>` (`W1C` safe!), move-only GPIO typestates, and `embedded-hal`-style mockable bus traits.
- [Wait-Free ISR SPSC Rings & `sat-rs` Zero-Alloc Flight Pools, Mode Trees & FDIR](./references/isr-spsc-rings-and-sat-rs-flight-fdir-architecture.md) — Static ISR-to-task SPSC ring (`Acquire`/`Release`) and `sat-rs` generational CCSDS packet pool, table-driven Mode Tree, and FDIR escalation engine.
