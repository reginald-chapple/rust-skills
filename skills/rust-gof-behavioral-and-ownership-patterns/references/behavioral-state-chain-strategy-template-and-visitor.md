# Dynamic Dispatch & Control Flow: `State`, `Chain of Responsibility`, `Strategy`, `Template Method` & `Visitor`

Modernized to **Rust Edition 2024 (`rustc 1.100.1`)** from **Fadeev's *Design Patterns in Rust* (`behavioral/{state,chain-of-responsibility,strategy,template-method,visitor}`)**, completing Rust's 3-way `State` spectrum and upgrading `Visitor` / `Chain of Responsibility` to panic-free `Result` & `ControlFlow`.

## 1. Rust's 3-Way `State` Spectrum & Control-Flow Matrix

| State / Behavioral Pattern | Choose When... | Idiomatic Rust 2024 Shape |
| :--- | :--- | :--- |
| **Typestate (`Conn<Open>`)** | Illegal transitions must fail at **compile time** | Zero-sized marker generics consuming `self` (`rust-types-patterns-and-control-flow`) |
| **Closed `enum` (`mem::take`)** | Fixed state set, runtime transitions, **zero heap alloc** | `enum Stage { ... }` transitioned via `core::mem::take` (`rust-design-patterns-and-ddd-architecture`) |
| **GoF `Box<dyn State>`** | Open/extensible state set or large heterogeneous per-state payloads | `fn play(self: Box<Self>, ctx: &mut Ctx) -> Box<dyn State>` + non-overridable `impl dyn State` |
| **Chain of Responsibility** | Runtime-configured ordered handler pipeline | `Option<Box<dyn Handler>>` or `Vec<Box<dyn Handler>>` returning `core::ops::ControlFlow` |
| **Strategy** | Interchangeable algorithm inside a context | Generic `S: Policy` (zero cost), `Box<dyn Policy>` (runtime swap), or `fn` / `F: Fn(...)` |
| **Template Method** | Fixed algorithm skeleton with overridable steps | Trait default method calling required step methods + optional no-op hooks |
| **Visitor (Data Driver)** | Decouple `N` input formats from `M` output types (`serde` model) | `Deserializer` drives `trait Visitor { type Value; fn visit_... }` |

---

## 2. GoF Dynamic `State` (`self: Box<Self>` + Non-Overridable `impl dyn State`)

Using `self: Box<Self> -> Box<dyn PlayerState>` guarantees **one-shot consuming transitions** (the old state cannot be accidentally reused), while placing shared non-transitioning actions inside `impl dyn PlayerState` prevents concrete states from overriding them:

```rust
//! Dynamic `State` with `self: Box<Self>` consuming transitions and `impl dyn PlayerState`.

/// Shared domain context passed top-down into state transitions.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct AudioPlayer {
    /// Active track index.
    pub track: usize,
    /// Playback position in seconds.
    pub cursor_secs: u32,
}

/// Open-ended dynamic state machine contract.
pub trait PlayerState {
    /// Human-readable state label.
    fn label(&self) -> &'static str;
    /// Consumes the current boxed state and returns the successor state on "Play".
    fn play(self: Box<Self>, player: &mut AudioPlayer) -> Box<dyn PlayerState>;
    /// Consumes the current boxed state and returns the successor state on "Stop".
    fn stop(self: Box<Self>, player: &mut AudioPlayer) -> Box<dyn PlayerState>;
}

// WHY: Methods on `impl dyn PlayerState` are shared across all states and cannot be overridden.
impl dyn PlayerState {
    /// Advances to the next track without altering the active state.
    #[must_use]
    pub fn next_track(self: Box<Self>, player: &mut AudioPlayer) -> Box<dyn PlayerState> {
        player.track = player.track.saturating_add(1);
        player.cursor_secs = 0;
        self
    }
}

/// Initial idle state.
pub struct Stopped;
/// Active playback state.
pub struct Playing;
/// Suspended playback state.
pub struct Paused;

impl PlayerState for Stopped {
    fn label(&self) -> &'static str { "stopped" }

    fn play(self: Box<Self>, player: &mut AudioPlayer) -> Box<dyn PlayerState> {
        player.cursor_secs = 1;
        Box::new(Playing)
    }

    fn stop(self: Box<Self>, _: &mut AudioPlayer) -> Box<dyn PlayerState> { self }
}

impl PlayerState for Playing {
    fn label(&self) -> &'static str { "playing" }

    fn play(self: Box<Self>, _: &mut AudioPlayer) -> Box<dyn PlayerState> {
        Box::new(Paused)
    }

    fn stop(self: Box<Self>, player: &mut AudioPlayer) -> Box<dyn PlayerState> {
        player.cursor_secs = 0;
        Box::new(Stopped)
    }
}

impl PlayerState for Paused {
    fn label(&self) -> &'static str { "paused" }

    fn play(self: Box<Self>, _: &mut AudioPlayer) -> Box<dyn PlayerState> {
        Box::new(Playing)
    }

    fn stop(self: Box<Self>, player: &mut AudioPlayer) -> Box<dyn PlayerState> {
        player.cursor_secs = 0;
        Box::new(Stopped)
    }
}
```

---

## 3. Dynamic `Chain of Responsibility` with `ControlFlow` Short-Circuiting

When links are assembled dynamically at runtime, boxing (`Option<Box<dyn Handler>>`) avoids nested `LinkA<LinkB<LinkC>>` generic type explosion, and `core::ops::ControlFlow` lets any link short-circuit cleanly without panics:

```rust
//! Dynamic `Chain of Responsibility` supporting early termination via `core::ops::ControlFlow`.

use core::ops::ControlFlow;

/// Request traveling down the handler chain.
#[derive(Debug, Default, PartialEq, Eq)]
pub struct Ticket {
    /// Whether authentication passed.
    pub authenticated: bool,
    /// Whether billing cleared.
    pub billed: bool,
}

/// Chain link trait with default forwarding logic.
pub trait Stage {
    /// Executes this stage, forwarding to [`Self::next_mut`] unless [`ControlFlow::Break`] is returned.
    fn execute(&mut self, ticket: &mut Ticket) -> ControlFlow<&'static str> {
        self.handle(ticket)?;
        if let Some(next) = self.next_mut() {
            next.execute(ticket)
        } else {
            ControlFlow::Continue(())
        }
    }

    /// Stage-specific logic; return `ControlFlow::Break(reason)` to halt the chain early.
    fn handle(&mut self, ticket: &mut Ticket) -> ControlFlow<&'static str>;

    /// Mutable slot holding the optional next handler.
    fn next_mut(&mut self) -> &mut Option<Box<dyn Stage>>;
}

/// Authentication stage that rejects unauthenticated requests unless `allow_guest` is set.
pub struct AuthStage {
    allow_guest: bool,
    next: Option<Box<dyn Stage>>,
}

impl AuthStage {
    /// Wraps `next` behind an authentication gate.
    #[must_use]
    pub fn new(allow_guest: bool, next: impl Stage + 'static) -> Self {
        Self { allow_guest, next: Some(Box::new(next)) }
    }
}

impl Stage for AuthStage {
    fn handle(&mut self, ticket: &mut Ticket) -> ControlFlow<&'static str> {
        if !ticket.authenticated && !self.allow_guest {
            return ControlFlow::Break("unauthorized");
        }
        ticket.authenticated = true;
        ControlFlow::Continue(())
    }

    fn next_mut(&mut self) -> &mut Option<Box<dyn Stage>> { &mut self.next }
}

/// Terminal billing stage.
#[derive(Default)]
pub struct BillingStage {
    next: Option<Box<dyn Stage>>,
}

impl Stage for BillingStage {
    fn handle(&mut self, ticket: &mut Ticket) -> ControlFlow<&'static str> {
        ticket.billed = true;
        ControlFlow::Continue(())
    }

    fn next_mut(&mut self) -> &mut Option<Box<dyn Stage>> { &mut self.next }
}
```

---

## 4. `Strategy` (Closure vs. Trait), `Template Method` Hooks & `serde`-Style `Visitor`

- **Strategy:** When a strategy is a single stateless or capturing operation, accept `F: Fn(...)` directly—no ceremony trait required.
- **Template Method:** Express the fixed algorithm in a trait default method calling required steps and optional empty hooks.
- **Data-Driver `Visitor` (`serde` model):** Decouple `N` input formats (`CsvPairDeserializer`, `SliceDeserializer`) from `M` output types (`Point`, `[i32; 2]`) via an associated-type `PairVisitor::Value`—zero `.unwrap()`, zero panics:

```rust
//! Functional `Strategy`, `Template Method` default skeleton, and `serde`-style data-driver `Visitor`.

/// **Functional Strategy**: generic over any `F: Fn(u32) -> u32` (inlined, zero allocation).
#[must_use]
pub fn apply_pricing_strategy<F: Fn(u32) -> u32>(base_cents: u32, strategy: F) -> u32 {
    strategy(base_cents)
}

/// **Template Method**: fixed workflow skeleton with required steps and optional hooks.
pub trait ReportJob {
    /// Non-overridden algorithm skeleton executing gather -> optional transform -> render.
    fn run(&self) -> String {
        let raw = self.gather();
        let transformed = self.before_render(raw);
        self.render(&transformed)
    }

    /// Required step: collects raw data.
    fn gather(&self) -> String;

    /// Optional hook: defaults to identity.
    fn before_render(&self, input: String) -> String { input }

    /// Required step: formats the final report.
    fn render(&self, body: &str) -> String;
}

/// Concrete [`ReportJob`] overriding the optional hook.
pub struct UppercaseReport;

impl ReportJob for UppercaseReport {
    fn gather(&self) -> String { String::from("ok") }
    fn before_render(&self, input: String) -> String { input.to_ascii_uppercase() }
    fn render(&self, body: &str) -> String { format!("[REPORT:{body}]") }
}

/// **`serde`-style Data-Driver `Visitor`**: constructs a target `Value` from a parsed `(i32, i32)` pair.
pub trait PairVisitor {
    /// Output domain type constructed by this visitor.
    type Value;

    /// Consumes a parsed pair and produces [`Self::Value`].
    fn visit_pair(self, a: i32, b: i32) -> Self::Value;
}

/// Target struct acting as its own [`PairVisitor`] factory.
#[derive(Debug, PartialEq, Eq)]
pub struct Point {
    /// X coordinate.
    pub x: i32,
    /// Y coordinate.
    pub y: i32,
}

/// Visitor producing [`Point`].
pub struct PointVisitor;

impl PairVisitor for PointVisitor {
    type Value = Point;

    fn visit_pair(self, a: i32, b: i32) -> Self::Value {
        Point { x: a, y: b }
    }
}

/// Format-specific **Deserializer** driving any [`PairVisitor`] without knowing the output type.
///
/// # Errors
///
/// Returns `Err(&'static str)` if `input` does not contain two whitespace-separated `i32` values.
pub fn deserialize_whitespace_pair<V: PairVisitor>(
    input: &str,
    visitor: V,
) -> Result<V::Value, &'static str> {
    let mut parts = input.split_ascii_whitespace();
    let a: i32 = parts.next().ok_or("missing first integer")?.parse().map_err(|_| "invalid first integer")?;
    let b: i32 = parts.next().ok_or("missing second integer")?.parse().map_err(|_| "invalid second integer")?;
    if parts.next().is_some() {
        return Err("unexpected trailing tokens");
    }
    Ok(visitor.visit_pair(a, b))
}
```
