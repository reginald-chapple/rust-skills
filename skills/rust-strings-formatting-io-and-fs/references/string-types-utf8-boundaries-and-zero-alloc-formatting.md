# String / Path / Byte Vocabulary Types, UTF-8 Boundaries & Zero-Alloc Formatting

Distilled from **`core::str`**, **`core::ffi::CStr`**, **`core::fmt`**, **`std::ffi::OsStr`**, **`std::path::Path`**, and **`RELEASES.md` (`1.91`, `1.93`, `1.95`, `1.100`)**.

## 1. Rust Text & Byte Type Matrix (Never Force Everything Into `String`)

| Borrowed / Owned Pair | Encoding Invariant | Zero-Cost Conversions | Use For |
| :--- | :--- | :--- | :--- |
| **`&str` / `String`** | Valid UTF-8 | `as_bytes() -> &[u8]`, `AsRef<Path>`, `AsRef<OsStr>` | Human text, JSON, SQL, identifiers |
| **`&[u8]` / `Vec<u8>`** | Arbitrary octets | `str::from_utf8(b)`, `String::from_utf8_lossy(b)` | Wire packets, digests, raw file chunks |
| **`&OsStr` / `OsString`** | Platform-native (WTF-8 on Win, bytes on Unix) | `AsRef<Path>`, `to_string_lossy()` | `env::args_os()`, `env::var_os()`, `Command` args |
| **`&Path` / `PathBuf`** | Thin wrapper over `OsStr` | `as_os_str()`, `components()`, `1.100` `trim_prefix` | Filesystem paths, extensions, traversal checks |
| **`&CStr` / `CString`** | No interior `\0`, trailing `\0` | `c"hello"` (`&'static CStr`), `to_bytes()` | `unsafe extern "C"` string parameters |

---

## 2. Panic-Free UTF-8 Truncation (`1.91` `floor_char_boundary`) & `1.100` Prefix Trimming

Slicing `&text[..max_bytes]` panics at runtime whenever byte `max_bytes` lands inside a multi-byte UTF-8 character (`'🦀'` = 4 bytes, `'é'` = 2 bytes). Use `str::floor_char_boundary` (`1.91`):

```rust
//! UTF-8 boundary-safe truncation, `1.100` `trim_prefix`, and zero-allocation `fmt::from_fn`.

use core::ffi::CStr;
use core::fmt;

/// Static C ABI identifier constructed at compile time with zero heap allocation.
pub const DEFAULT_C_TAG: &CStr = c"rust-skills/1.100";

/// Truncates `text` to at most `max_bytes` UTF-8 bytes without ever splitting a codepoint.
///
/// Also strips an optional `"log:"` prefix via Rust `1.100` [`str::trim_prefix`].
///
/// # Examples
///
/// ```
/// # use tier2_strings_io::preview_utf8_safe;
/// // '🦀' occupies 4 UTF-8 bytes (indices 2..6); `max_bytes = 4` steps back cleanly to index 2!
/// assert_eq!(preview_utf8_safe("log:hi🦀!", 4), "hi");
/// assert_eq!(preview_utf8_safe("hi🦀!", 6), "hi🦀");
/// ```
#[must_use]
pub fn preview_utf8_safe(text: &str, max_bytes: usize) -> &str {
    let clean = text.trim_prefix("log:");
    let end = clean.floor_char_boundary(max_bytes);
    &clean[..end]
}
```

---

## 3. Zero-Allocation Formatting (`core::fmt::from_fn` & Streaming `fmt::Write`)

Building intermediate `Vec<String>` + `.join(", ")` or `format!("{b:02x}")` inside logging/protocol hot loops churns the heap. `core::fmt::from_fn` (stabilized in `1.93`, `const` in `1.95`) turns any `Fn(&mut Formatter<'_>) -> fmt::Result` closure directly into an inline `Display` value!

```rust
/// Returns a zero-allocation [`fmt::Display`] view rendering `bytes` as lowercase hex (`"deadbeef"`).
///
/// # Examples
///
/// ```
/// # use tier2_strings_io::{comma_separated, hex_display};
/// let msg = format!("mac={} roles=[{}]", hex_display(&[0xDE, 0xAD, 0x05]), comma_separated(&["admin", "auditor"]));
/// assert_eq!(msg, "mac=dead05 roles=[admin, auditor]");
/// ```
#[must_use]
pub const fn hex_display(bytes: &[u8]) -> impl fmt::Display + '_ {
    fmt::from_fn(move |f| {
        for &b in bytes {
            write!(f, "{b:02x}")?;
        }
        Ok(())
    })
}

/// Joins any `Clone`able iterator of [`fmt::Display`] items with `", "` using **zero** intermediate allocations.
#[must_use]
pub fn comma_separated<I>(items: I) -> impl fmt::Display
where
    I: IntoIterator + Clone,
    I::Item: fmt::Display,
{
    fmt::from_fn(move |f| {
        let mut iter = items.clone().into_iter();
        if let Some(first) = iter.next() {
            write!(f, "{first}")?;
            for item in iter {
                write!(f, ", {item}")?;
            }
        }
        Ok(())
    })
}
```
