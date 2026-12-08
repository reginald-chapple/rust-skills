---
name: rust-types-patterns-and-control-flow
description: >-
  Guides Rust 2024 algebraic data types, newtypes, the stabilized ! never type
  (1.100), exhaustive pattern matching, overflow-safe integer/float arithmetic,
  and lossless conversions: state-machine enums over boolean flags,
  #[repr(transparent)] and NonZero* niche optimizations, #[non_exhaustive],
  infallible ! branches, let-else, 1.88 let chains, 1.95 if-let match guards,
  slice/@ patterns, checked/saturating/wrapping/strict integer math, f64
  total_cmp, and From/TryFrom over lossy as casts. Use when modeling domain
  types, matching complex states, validating numeric bounds, or eliminating as
  cast truncation and overflow bugs.
---

# Rust Algebraic Types, Pattern Matching, Control Flow & Safe Numerics

Type-driven domain modeling, pattern-matching control flow, and numeric safety rules distilled from **The Rust Reference (`types`, `patterns`, `expressions`)**, **`core` (`num`, `convert`)**, **Clippy Numeric/Cast Lints**, and **`RELEASES.md` (`1.88`, `1.95`, `1.100`)**.

> **Scope Distinction:** Use **`rust-types-patterns-and-control-flow`** for ADTs (`struct`/`enum`), newtypes, `!`, pattern matching, control-flow guards, numeric overflow, and `From`/`TryFrom` conversions. Use **`rust-traits-generics-and-coherence`** for trait hierarchies and generic bounds, **`rust-error-handling-panics-and-diagnostics`** for `core::error::Error` chains and `Result` boundary architecture, and **`rust-numerical-and-scientific-computing`** for SIMD/FMA/BLAS scientific kernels.

## Core Type, Pattern & Numeric Safety Rules

### 1. Make Invalid States Unrepresentable with Sum Types & Newtypes
- **State enums over correlated `Option`s / booleans (`clippy::struct_excessive_bools`):** Never store `{ is_connected: bool, socket: Option<Stream>, retry_at: Option<Instant> }`; model mutually exclusive states as a closed `enum Connection { Connecting { retry_at: Instant }, Active(Stream), Closed }`.
- **Zero-cost newtypes & niche layout:** Wrap distinct IDs/units in `#[repr(transparent)]` tuple structs (`pub struct TenantId(NonZeroU64);`) with private fields and `TryFrom`/named constructors. Using `NonZero*`, references, or Niche-bearing enums lets `Option<TenantId>` occupy the **exact same size (`8` bytes)** as `u64`.
- **Intentional exhaustiveness:** Add `#[non_exhaustive]` on public library enums/config structs expected to grow across minor releases; **omit** wildcard `_ =>` arms on internal enums so compiler exhaustiveness flags every call site when a new variant is added.

### 2. Stabilized Never Type `!` (`1.100`) & Uninhabited Branches
- **First-class `!` in Rust `1.100`:** `!` is stabilized across type positions (`core::convert::Infallible` is now a type alias to `!`, and `Result<(), !>` / `ControlFlow<!, ()>` satisfy `#[must_use]` when the payload is `()`).
- Use `type Error = !;` on infallible trait implementations, `-> !` on diverging loops/exit handlers, and zero-arm/single-arm exhaustive destructuring (`let Ok(v) = infallible_res;`) instead of `unreachable!()` panics.

### 3. `let`-`else`, `let` Chains (`1.88`), `if let` Match Guards (`1.95`) & Slice Patterns
- **Guard clauses with `let`-`else`:** Extract happy-path bindings flatly at top level (`let Some(frame) = buf.first() else { return Err(ParseError::Empty); };`) instead of rightward-drifting `match` pyramids.
- **`let` chains (`1.88`) & `if let` match guards (`1.95`):** Combine boolean predicates and refutable bindings in `if`/`while` via `&&` (`if let Some(s) = input && !s.is_empty() && let Ok(n) = s.parse()`), and attach refutable destructuring directly to `match` arms (`Packet::Tag(raw) if let Some(id) = table.lookup(raw) => ...`).
- **Slice & `@` range patterns:** Match binary headers and sequences declaratively (`[0x89, b'P', b'N', b'G', rest @ ..]`, `port @ 1024..=65535`), and keep Edition 2024 reference prefixes explicit (`let &[ref head, mut count] = pair;`).

### 4. Explicit Integer Overflow & IEEE-754 Float Ordering Contracts
- **Never use bare `+`/`*`/`-` on untrusted lengths, offsets, or capacities:** Default operators panic in debug and **silently wrap in release** (unless `[profile.release] overflow-checks = true`).
  - Untrusted wire sizes / buffer indices / capacities → **`checked_add` / `checked_mul`** returning a domain `Err`.
  - Clamped metrics / deadlines / retry budgets → **`saturating_add` / `saturating_sub`**.
  - Modular hashes / ring-buffer sequence numbers → **`wrapping_add`** or `Wrapping<T>`.
  - Internal invariant math that must trap in *all* profiles → **`strict_add` / `strict_mul`**.
- **Float ordering & equality:** `f32`/`f64` implement `PartialOrd`, not `Ord` (`NaN != NaN`). Sort floats deterministically with **`f64::total_cmp`** (`slice.sort_by(f64::total_cmp)`), reject NaNs/infinities at boundaries via `.is_finite()`, and compare approximations with bounded absolute + relative tolerances.

### 5. Ban Lossy `as` Numeric Casts — Prefer `From` & `TryFrom`
- Primitive `as` silently truncates high bits, flips negative signed integers into huge `usize` values, and saturates floats. Use **`T::from(x)`** for infallible widening (`u64::from(port_u16)`) and **`T::try_from(x)`** for fallible narrowing or `u64`↔`usize` boundary checks (`usize::try_from(payload_len)?`).

## Type & Numeric Safety Verification Commands

```sh
# Deny silent `as` truncation/sign-loss/wrap, wildcard enum masks, and unchecked arithmetic in critical crates
cargo clippy --all-targets --all-features -- \
  -D warnings -D clippy::cast_possible_truncation -D clippy::cast_sign_loss \
  -D clippy::cast_possible_wrap -W clippy::wildcard_enum_match_arm \
  -W clippy::float_cmp
```

## References
- [Algebraic Data Types, Newtypes, Stabilized `!` (`1.100`) & Modern Pattern Matching](./references/adts-newtypes-never-type-and-pattern-matching.md) — State-enum refactoring, `#[repr(transparent)]` niche proofs, `!` never-type patterns, `let`-`else`, `1.88` `let` chains, `1.95` `if let` match guards, and slice patterns.
- [Overflow-Safe Integer Math, IEEE-754 Floats & `From`/`TryFrom` Conversions](./references/integer-overflow-floating-point-and-safe-conversions.md) — Arithmetic method matrix, safe allocation-size calculators, `f64::total_cmp` finite-validated wrappers, and `as`-free numeric conversion patterns.
