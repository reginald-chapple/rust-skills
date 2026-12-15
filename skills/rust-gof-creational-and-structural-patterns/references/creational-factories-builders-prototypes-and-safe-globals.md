# Creational Patterns: Factories, Director Builders, Prototypes & Edition 2024 Safe Globals

Modernized to **Rust Edition 2024 (`rustc 1.100.1`)** from **Fadeev's *Design Patterns in Rust* (`creational/`)**, replacing `lazy_static!`/`once_cell` with stdlib `OnceLock`/`LazyLock` and eliminating `.unwrap()` / `expect()` panics.

## 1. Creational Pattern Selection Matrix

| Pattern | When to Use in Rust | Idiomatic Rust 2024 Shape | Static vs. Dynamic Dispatch |
| :--- | :--- | :--- | :--- |
| **Static Creation Method** | Named constructors with domain clarity or fallibility | `T::new(...)`, `T::try_from(...)`, `#[derive(Default)]` | Static (zero cost) |
| **Simple Factory** | One conditional chooses concrete variant from input | `fn make(cfg) -> Product` (`enum`) or `Box<dyn Trait>` | Closed `enum` preferred; `Box<dyn>` if open |
| **Factory Method** | Trait default workflow delegates product construction | `trait Dialog { type Btn: Button; fn create_button(&self) -> Self::Btn; }` | Static via associated type; `Box<dyn>` if runtime-chosen |
| **Abstract Factory** | Coordinated multi-product families across crates/backends | `trait UiFactory { type B: Button; type C: Checkbox; }` | Static associated types or `UiFactoryDyn` (`Box<dyn>`) |
| **GoF Builder + Director** | One build recipe producing *different* output types | `trait Builder { type Output; ... }` driven by `Director` | Static (`&mut impl Builder`) |
| **Prototype** | Duplicating configured objects or trait objects | `#[derive(Clone)]` or `trait CloneBox { fn clone_box(&self) -> Box<dyn ...>; }` | Static `Clone`; `clone_box` for `dyn Trait` |
| **Singleton (Replacement)** | Process-wide resource or logging facade | **1st:** Root DI in `main()`; **2nd:** `const Mutex::new`; **3rd:** `OnceLock` / `LazyLock` | Static (`OnceLock` can hold `Box<dyn Log + Send + Sync>`) |

---

## 2. Abstract Factory (Static Associated Types vs. Dynamic Plugin Boundary)

Keep the abstract trait crate dependency-free (`ui_core`), implement platform backends in sibling crates, and pick **associated types** for compile-time backends or **`Box<dyn>`** when selected from runtime configuration:

```rust
//! Static associated-type Abstract Factory vs. dynamic `Box<dyn>` Abstract Factory.

/// Platform-independent button contract.
pub trait Button {
    /// Renders a label describing the button click.
    fn press(&self) -> &'static str;
}

/// Platform-independent checkbox contract.
pub trait Checkbox {
    /// Renders a label describing the checkbox toggle.
    fn toggle(&self) -> &'static str;
}

/// Zero-cost static Abstract Factory: all products are monomorphized with no heap allocation.
pub trait UiFactory {
    /// Concrete button type for this family.
    type Btn: Button;
    /// Concrete checkbox type for this family.
    type Chk: Checkbox;

    /// Constructs a family-consistent button.
    fn create_button(&self) -> Self::Btn;
    /// Constructs a family-consistent checkbox.
    fn create_checkbox(&self) -> Self::Chk;
}

/// Runtime-selected Abstract Factory for config-driven or plugin-loaded UI backends.
pub trait UiFactoryDyn {
    /// Allocates a boxed button trait object.
    fn create_button_dyn(&self) -> Box<dyn Button>;
    /// Allocates a boxed checkbox trait object.
    fn create_checkbox_dyn(&self) -> Box<dyn Checkbox>;
}

/// macOS button widget.
pub struct MacButton;
impl Button for MacButton {
    fn press(&self) -> &'static str { "mac:press" }
}

/// macOS checkbox widget.
pub struct MacCheckbox;
impl Checkbox for MacCheckbox {
    fn toggle(&self) -> &'static str { "mac:toggle" }
}

/// macOS factory implementing both static and dynamic contracts.
pub struct MacFactory;
impl UiFactory for MacFactory {
    type Btn = MacButton;
    type Chk = MacCheckbox;
    fn create_button(&self) -> Self::Btn { MacButton }
    fn create_checkbox(&self) -> Self::Chk { MacCheckbox }
}
impl UiFactoryDyn for MacFactory {
    fn create_button_dyn(&self) -> Box<dyn Button> { Box::new(MacButton) }
    fn create_checkbox_dyn(&self) -> Box<dyn Checkbox> { Box::new(MacCheckbox) }
}

/// Static client: zero heap allocations, fully inlineable.
#[must_use]
pub fn render_static(factory: &impl UiFactory) -> (&'static str, &'static str) {
    (factory.create_button().press(), factory.create_checkbox().toggle())
}

/// Dynamic client: accepts any runtime-chosen factory via `&dyn UiFactoryDyn`.
#[must_use]
pub fn render_dynamic(factory: &dyn UiFactoryDyn) -> (&'static str, &'static str) {
    (factory.create_button_dyn().press(), factory.create_checkbox_dyn().toggle())
}
```

---

## 3. GoF `Director` + `trait Builder` (Multi-Representation Outputs)

Unlike a fluent/typestate builder that configures *one* struct, the GoF `Builder` trait decouples **how** steps are sequenced (`Director`) from **what** representation is built (`Vehicle` vs. `OwnerManual`), returning `Result` instead of panicking on missing steps:

```rust
//! Gang-of-Four `Director` + `trait Builder` emitting distinct product types from one recipe.

/// Vehicle body style.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BodyStyle {
    /// Two-seat compact car.
    City,
    /// High-output sports car.
    Sports,
}

/// Error returned when a required build step was omitted.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BuildError {
    /// `set_style` was never called.
    MissingStyle,
    /// `set_seats` was never called.
    MissingSeats,
}

/// Common assembly protocol shared across heterogeneous output representations.
pub trait VehicleBuilder {
    /// Concrete artifact produced by [`Self::build`].
    type Output;

    /// Selects the vehicle body style.
    fn set_style(&mut self, style: BodyStyle);
    /// Sets passenger seat count.
    fn set_seats(&mut self, seats: u8);

    /// Finalizes construction, returning [`BuildError`] if mandatory steps were skipped.
    ///
    /// # Errors
    ///
    /// Returns [`BuildError::MissingStyle`] or [`BuildError::MissingSeats`].
    fn build(self) -> Result<Self::Output, BuildError>;
}

/// Assembled runtime vehicle.
#[derive(Debug, PartialEq, Eq)]
pub struct Vehicle {
    /// Body style.
    pub style: BodyStyle,
    /// Seat capacity.
    pub seats: u8,
}

/// Human-readable owner's manual built from the exact same `Director` recipe.
#[derive(Debug, PartialEq, Eq)]
pub struct OwnerManual {
    /// Formatted specification summary.
    pub summary: String,
}

/// Builder producing a [`Vehicle`].
#[derive(Default)]
pub struct CarBuilder {
    style: Option<BodyStyle>,
    seats: Option<u8>,
}

impl VehicleBuilder for CarBuilder {
    type Output = Vehicle;

    fn set_style(&mut self, style: BodyStyle) { self.style = Some(style); }
    fn set_seats(&mut self, seats: u8) { self.seats = Some(seats); }

    fn build(self) -> Result<Self::Output, BuildError> {
        Ok(Vehicle {
            style: self.style.ok_or(BuildError::MissingStyle)?,
            seats: self.seats.ok_or(BuildError::MissingSeats)?,
        })
    }
}

/// Builder producing an [`OwnerManual`] instead of a [`Vehicle`].
#[derive(Default)]
pub struct ManualBuilder {
    style: Option<BodyStyle>,
    seats: Option<u8>,
}

impl VehicleBuilder for ManualBuilder {
    type Output = OwnerManual;

    fn set_style(&mut self, style: BodyStyle) { self.style = Some(style); }
    fn set_seats(&mut self, seats: u8) { self.seats = Some(seats); }

    fn build(self) -> Result<Self::Output, BuildError> {
        let style = self.style.ok_or(BuildError::MissingStyle)?;
        let seats = self.seats.ok_or(BuildError::MissingSeats)?;
        Ok(OwnerManual {
            summary: format!("Manual: {style:?} ({seats} seats)"),
        })
    }
}

/// Encapsulates reusable build recipes independent of the concrete output type.
pub struct Director;

impl Director {
    /// Drives any [`VehicleBuilder`] through the standard sports-car recipe.
    pub fn construct_sports_car(builder: &mut impl VehicleBuilder) {
        builder.set_style(BodyStyle::Sports);
        builder.set_seats(2);
    }
}
```

---

## 4. `dyn`-Safe Prototype (`clone_box`) & Edition 2024 `OnceLock` Global Facade

1. **Prototype:** Derive `Clone` for concrete types. Because `Clone` requires `Self: Sized` and is not `dyn`-compatible, expose a `clone_box(&self) -> Box<dyn Shape>` method when cloning behind trait objects.
2. **Singleton Replacement:** Prefer passing `&AppState` from `main()`. When a true global facade is required (like the `log` crate), use **`std::sync::OnceLock`** (zero `unsafe`, zero external crates, Edition 2024 safe):

```rust
//! `dyn`-compatible Prototype (`clone_box`) and Edition 2024 `std::sync::OnceLock` logger facade.

use std::sync::{LazyLock, Mutex, OnceLock};

/// Trait-object-safe Prototype enabling cloning of heterogeneous shapes.
pub trait Shape {
    /// Clones the concrete shape into a new heap-allocated trait object.
    fn clone_box(&self) -> Box<dyn Shape>;
    /// Area in square units.
    fn area(&self) -> u32;
}

/// Concrete prototype shape.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Rect {
    /// Width in units.
    pub w: u32,
    /// Height in units.
    pub h: u32,
}

impl Shape for Rect {
    fn clone_box(&self) -> Box<dyn Shape> {
        Box::new(*self)
    }

    fn area(&self) -> u32 {
        self.w.saturating_mul(self.h)
    }
}

/// Global log sink trait (must be `Send + Sync` to live in a `static OnceLock`).
pub trait LogSink: Send + Sync {
    /// Emits a structured log message.
    fn record(&self, message: &str);
}

/// Error returned when a global sink was already installed.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SinkAlreadySet;

// WHY: `OnceLock` (stdlib since 1.70) replaces `once_cell` and `static mut` with zero `unsafe`.
static GLOBAL_SINK: OnceLock<Box<dyn LogSink>> = OnceLock::new();

// WHY: `LazyLock` (stdlib since 1.80) replaces `lazy_static!` for fixed lazy defaults.
static DEFAULT_PREFIX: LazyLock<String> = LazyLock::new(|| String::from("[app]"));

// WHY: `Mutex::new` is `const`, enabling safe mutable globals without lazy init when needed.
static EVENT_COUNT: Mutex<u64> = Mutex::new(0);

/// Installs the process-wide [`LogSink`] exactly once.
///
/// # Errors
///
/// Returns [`SinkAlreadySet`] if a sink was already registered.
pub fn init_global_sink(sink: Box<dyn LogSink>) -> Result<(), SinkAlreadySet> {
    GLOBAL_SINK.set(sink).map_err(|_| SinkAlreadySet)
}

/// Logs `msg` if a global sink has been installed and increments the global counter.
pub fn emit_log(msg: &str) {
    if let Ok(mut guard) = EVENT_COUNT.lock() {
        *guard = guard.saturating_add(1);
    }
    if let Some(sink) = GLOBAL_SINK.get() {
        sink.record(&format!("{} {msg}", *DEFAULT_PREFIX));
    }
}
```
