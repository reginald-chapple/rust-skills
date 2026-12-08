# RFC 430 Naming, `C-CONV` Prefixes, `rustfmt` 2024 & C++ Mental-Model Deltas

Distilled from **RFC 430**, **Rust API Guidelines (`C-CASE`, `C-CONV`, `C-GETTER`, `C-ITER`)**, **The Rust Style Guide (`src/doc/style-guide`)**, and **Alheraki's *Programming Principles of Rust for C++ Developers* (Ch. 2, 6–7)**.

## 1. RFC 430 Casing & Conversion Cost Matrix (`C-CASE`, `C-CONV`)

In Rust, method prefixes communicate **ownership transfer and runtime cost** before a reviewer even inspects the signature:

| Prefix / Convention | Receiver | Cost & Allocation Contract | Canonical Examples |
| :--- | :---: | :--- | :--- |
| **`as_*`** | `&self` (or `&mut self`) | **Free (`O(1)`, zero allocation)** borrow-to-borrow view | `Path::as_os_str(&self) -> &OsStr`, `String::as_bytes(&self) -> &[u8]` |
| **`to_*`** | `&self` (or `Copy` `self`) | **Expensive / allocating** conversion producing a new value | `str::to_lowercase(&self) -> String`, `Path::to_path_buf(&self) -> PathBuf` |
| **`into_*`** | `self` (moves owner) | **Variable (often `O(1)` buffer reuse)** ownership-consuming peel | `String::into_bytes(self) -> Vec<u8>`, `BufWriter::into_inner(self)` |
| **Getters (no `get_`)** | `&self` / `&mut self` | Direct field/property access (`get_*` reserved only for indexed/fallible lookup like `slice::get(i)`) | `fn timeout(&self) -> Duration`, `fn timeout_mut(&mut self) -> &mut Duration` |
| **Collection views** | `&self` / `&mut self` / `self` | Standard 3-method iteration triad + `IntoIterator` on `&C`, `&mut C`, `C` | `iter(&self)`, `iter_mut(&mut self)`, `into_iter(self)` |
| **Acronyms in `UpperCamelCase`** | Types / Traits / Variants | Count acronyms as ordinary words (`Uuid`, `Http2Frame`, `Stdin`, `RpcError`) | Never `UUID`, `HTTP2Frame`, or `RPCError` (`clippy::upper_case_acronyms`) |

---

## 2. `rustfmt.toml` Style Edition 2024 & `#[expect]` Lint Discipline

Many editors invoke `rustfmt <file>` directly without Cargo context, which defaults to the legacy 2015 style edition unless `rustfmt.toml` pins `style_edition = "2024"`:

```toml
# rustfmt.toml — keeps editor format-on-save identical to `cargo fmt` in Edition 2024
edition = "2024"
style_edition = "2024" # Enables version-number sorting (`v2` before `v10`) & 2024 expression layout
use_field_init_shorthand = true
use_try_shorthand = true
```

### Scoped `#[expect(..., reason = "...")]` Over `#[allow(...)]`

Enable `-W clippy::allow_attributes` and `-W clippy::allow_attributes_without_reason` so every lint suppression is **narrowly scoped to a single item/statement**, **self-documenting**, and **automatically flagged when obsolete**:

```rust
/// Legacy wire-header parser retaining an uppercase C protocol field name.
#[expect(
    non_snake_case,
    reason = "matches external ISO-8583 wire schema field `DE003_ProcCode` verbatim"
)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct WireField {
    /// Processing code extracted from data element 003.
    pub DE003_ProcCode: u32,
}
```

---

## 3. C++20/23 → Rust 2024 Mental-Model Translation Table

Engineers arriving from C++20/23 hit predictable friction when applying C++ object-model instincts to Rust:

| C++20/23 Instinct | Why It Misleads or Hurts in Rust | Idiomatic Rust 2024 Design |
| :--- | :--- | :--- |
| **Move ctor `T(T&&)` leaves a "valid but unspecified" shell whose `~T()` still runs** | Rust has **no custom move constructors**; every move is a bitwise `memcpy` and the moved-from variable is **statically uninitialized** (no `Drop` runs on it!) | Values are always relocation-safe unless pinned (`Pin<P>`); resource wrappers implement `Drop` once with zero "empty sentinel" state |
| **`void process(const std::string& s, const std::vector<int>& v)`** | Taking `&String` or `&Vec<T>` forces callers holding `&'static str`, slices, or stack arrays to heap-allocate (`clippy::ptr_arg`) | Always accept borrowed unsized views: `fn process(s: &str, v: &[i32])` (callers pass `&my_string` or `&my_vec` seamlessly via `Deref` coercion) |
| **`const T&` means "I won't mutate via *this* pointer, though others might"** | Rust's `&T` guarantees **no active `&mut T` exists anywhere** (unless wrapped in `UnsafeCell`: `Cell`/`RefCell`/`Mutex`/`Atomic*`) | Treat `&T` as a true immutable snapshot and `&mut T` as an **exclusive capability** (`noalias`), unlocking fearless borrow splitting |
| **Constructor overloading + `explicit` + `init()` two-phase setup** | Rust bans ad-hoc function overloading and partially initialized objects | Use named constructors (`new`, `with_capacity`, `from_parts`), `From`/`TryFrom` conversions, or typestate builders returning a fully valid `Self` |
| **Inheritance hierarchies (`class Derived : public Base`) for code reuse & dispatch** | Rust separates data layout (`struct`/`enum`) from behavior (`trait`); `Deref` polymorphism is an anti-pattern | Use **closed `enum`s** when the variant set is known, **generic `T: Trait`** for static monomorphized dispatch, and **`&dyn Trait` / `Box<dyn Trait>`** only for open runtime heterogeneity |

### Idiomatic View Signatures & `C-CONV` API Design

```rust
/// Validated normalized service name demonstrating `C-CONV` and borrowed-slice signatures.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ServiceName(String);

impl ServiceName {
    /// Validates and normalizes `raw` (accepting `&str`, `&String`, or `Cow<str>` via deref).
    ///
    /// # Errors
    ///
    /// Returns `Err("service name must be non-empty ASCII")` if `raw.trim()` is empty or non-ASCII.
    pub fn parse(raw: &str) -> Result<Self, &'static str> {
        let trimmed = raw.trim();
        if trimmed.is_empty() || !trimmed.is_ascii() {
            return Err("service name must be non-empty ASCII");
        }
        Ok(Self(trimmed.to_ascii_lowercase()))
    }

    /// Returns a zero-cost borrowed string slice (`as_*`: `O(1)`, zero allocation).
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }

    /// Formats a metric prefix string (`to_*`: allocates a new `String`).
    #[must_use]
    pub fn to_metric_namespace(&self) -> String {
        format!("svc.{}.requests", self.0)
    }

    /// Consumes `self` and returns the underlying `String` (`into_*`: `O(1)` buffer transfer).
    #[must_use]
    pub fn into_inner(self) -> String {
        self.0
    }
}
```
