# `core::error::Error` Chains, SemVer-Shielded Library Errors & `ControlFlow`

Distilled from **`core::error::Error`**, **`core::ops::ControlFlow`**, **Rust API Guidelines (`C-GOOD-ERR`)**, and **Clippy (`result_large_err`)**.

## 1. Return-Type Contract Matrix (`Result` vs. `Option` vs. `ControlFlow`)

| Outcome Shape | Canonical Return Type | Why This Type Wins |
| :--- | :--- | :--- |
| Operation may fail for ≥1 environmental or input reason | **`Result<T, E>`** | Preserves typed cause & `Error::source()` chain; `#[must_use]` by default |
| Lookup or iterator step may simply find nothing | **`Option<T>`** | Communicates normal absence without fabricating dummy error variants |
| Fold / tree walk / batch scan stops early once target is found | **`ControlFlow<B, C>`** | Separates early `Break(found)` from `Continue(acc)` without misusing `Err(found)`! |
| Broken internal invariant (`index` out of proven bounds) | **`panic!` / `assert!`** | Flags a bug in the program itself rather than poisoning public `Error` enums |

---

## 2. Zero-Dependency `core::error::Error`, Compact `Result` Size & Causal Chain Formatting

Two subtle mistakes plague AI-generated Rust error types:
1. **Fat `Error` enums (`clippy::result_large_err`):** Putting a `PathBuf` + `String` + `Backtrace` directly inside `pub enum Error` balloons `Result<(), Error>` to 128+ bytes on *every* `Ok(())` return! Box the inner `ErrorKind` when `size_of::<Error>() > 32` bytes (and keep `ErrorKind` private or `#[non_exhaustive]` to protect SemVer).
2. **Duplicate causal messages:** If `Display` writes `format!("read {}: {source}", self.path)` **and** `Error::source()` returns `Some(source)`, every structured logger/reporter prints `source` twice!

```rust
//! SemVer-shielded `core::error::Error` with compact stack footprint and `ControlFlow` scanning.

use core::error::Error;
use core::fmt;
use core::num::ParseIntError;
use core::ops::ControlFlow;

/// Compact, SemVer-safe public error (`8` bytes on 64-bit targets via boxed inner kind).
#[derive(Debug)]
pub struct ConfigError(Box<ConfigErrorKind>);

const _: () = assert!(core::mem::size_of::<Result<(), ConfigError>>() <= 16);

/// Structured error categories exposed for programmatic caller inspection.
#[non_exhaustive]
#[derive(Debug)]
pub enum ConfigErrorKind {
    /// Required key was absent from configuration input.
    MissingKey {
        /// Name of the missing configuration key.
        key: &'static str,
    },
    /// Key existed, but its integer value failed parsing.
    InvalidNumber {
        /// Key whose value failed parsing.
        key: &'static str,
        /// Underlying integer parse failure (exposed via [`Error::source`], NOT duplicated in [`fmt::Display`]).
        source: ParseIntError,
    },
}

impl ConfigError {
    /// Inspects the structured [`ConfigErrorKind`].
    #[must_use]
    pub fn kind(&self) -> &ConfigErrorKind {
        &self.0
    }
}

impl From<ConfigErrorKind> for ConfigError {
    fn from(kind: ConfigErrorKind) -> Self {
        Self(Box::new(kind))
    }
}

impl fmt::Display for ConfigError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        // WHY: High-level context only—never interpolate `source` here when `Error::source()` returns `Some(source)`!
        match &*self.0 {
            ConfigErrorKind::MissingKey { key } => write!(f, "missing required config key `{key}`"),
            ConfigErrorKind::InvalidNumber { key, .. } => {
                write!(f, "invalid integer value for config key `{key}`")
            }
        }
    }
}

impl Error for ConfigError {
    fn source(&self) -> Option<&(dyn Error + 'static)> {
        match &*self.0 {
            ConfigErrorKind::MissingKey { .. } => None,
            ConfigErrorKind::InvalidNumber { source, .. } => Some(source),
        }
    }
}

/// Formats an entire [`core::error::Error`] causal chain into `"top: cause1: cause2"` without duplication.
///
/// # Examples
///
/// ```
/// # use tier2_errors::{ConfigError, ConfigErrorKind, format_error_chain, parse_max_workers};
/// let err = parse_max_workers(&[("workers", "not_an_int")]).unwrap_err();
/// let report = format_error_chain(&err);
/// assert!(report.starts_with("invalid integer value for config key `workers`: "));
/// assert!(matches!(err.kind(), ConfigErrorKind::InvalidNumber { key: "workers", .. }));
/// ```
#[must_use]
pub fn format_error_chain(err: &dyn Error) -> String {
    use fmt::Write as _;
    let mut out = err.to_string();
    let mut cursor = err.source();
    while let Some(cause) = cursor {
        let _ = write!(out, ": {cause}");
        cursor = cause.source();
    }
    out
}

/// Parses `"workers"` from a key-value slice using [`ControlFlow`] lookup + typed [`ConfigError`].
///
/// # Errors
///
/// Returns [`ConfigError`] with [`ConfigErrorKind::MissingKey`] or [`ConfigErrorKind::InvalidNumber`].
pub fn parse_max_workers(pairs: &[(&str, &str)]) -> Result<u32, ConfigError> {
    // Use `ControlFlow` inside `try_fold` to short-circuit scan as soon as `"workers"` is found:
    let flow = pairs.iter().try_fold((), |(), &(k, v)| {
        if k == "workers" {
            ControlFlow::Break(v)
        } else {
            ControlFlow::Continue(())
        }
    });

    let ControlFlow::Break(raw_val) = flow else {
        return Err(ConfigErrorKind::MissingKey { key: "workers" }.into());
    };

    raw_val.parse::<u32>().map_err(|source| {
        ConfigErrorKind::InvalidNumber {
            key: "workers",
            source,
        }
        .into()
    })
}
```
