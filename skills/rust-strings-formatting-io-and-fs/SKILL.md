---
name: rust-strings-formatting-io-and-fs
description: >-
  Guides Rust 2024 text representations, zero-allocation formatting, buffered
  I/O, traversal-safe filesystem operations, subprocesses, clocks, and blocking
  sockets: str/String (1.91 floor_char_boundary, 1.100 trim_prefix) vs [u8] vs
  OsStr/Path vs CStr (c"..." literals), write!/format_args!/1.95 const
  fmt::from_fn, BufReader/BufWriter explicit flush() and Read::take DoS bounds,
  PathBuf::push traversal defense and atomic rename writes, shell-free
  process::Command::arg/.env, Instant vs SystemTime, and TcpStream timeouts.
  Use when handling UTF-8 or OS strings, formatting logs/protocols, reading or
  writing files/sockets, or spawning subprocesses.
---

# Rust Strings, Zero-Alloc Formatting, Buffered I/O & Filesystem Safety

Text-type invariants, zero-allocation formatting, syscall-efficient I/O, and OS boundary hygiene distilled from **`core::str`**, **`core::fmt`**, **`std::path`**, **`std::io`**, **`std::fs`**, **`std::process`**, **`std::time`**, and **`RELEASES.md` (`1.91`–`1.100.1`)**.

> **Scope Distinction:** Use **`rust-strings-formatting-io-and-fs`** for string/path/byte vocabulary types, `fmt`/`io` traits, `std::fs` persistence, `Command`/`env`, `Instant`/`SystemTime`, and synchronous `std::net`. Use **`rust-axum-http-services-and-sqlx`** for async Tokio/Axum HTTP services, **`rust-secure-coding-supply-chain-and-hardening`** for OWASP/TLS hardening, and **`rust-unsafe-soundness-memory-and-ffi`** for raw C pointer FFI marshaling.

## Core Text, Formatting, I/O & Filesystem Rules

### 1. Pick the Exact Text / Byte Representation
- **`&str` / `String` (guaranteed UTF-8):** Never byte-index `&s[..max]` blindly—slicing mid-codepoint panics! Truncate safely at **`&s[..s.floor_char_boundary(max)]`** (`1.91`) or check `s.get(..max)`. Strip prefixes/suffixes with `strip_prefix` (`Option`) or `1.100` `trim_prefix` / `trim_suffix`.
- **`&[u8]` / `Vec<u8>` (arbitrary bytes):** Parse wire formats and hashes as bytes, converting for human display via `String::from_utf8_lossy` (`0` alloc when already valid UTF-8).
- **`&OsStr` / `&Path` (native OS names):** Read CLI args and paths via `env::args_os()`, `env::var_os()`, and `Path` (`1.100` `Path::trim_prefix`). Never `.to_str().unwrap()` on real OS paths—use `.display()` for logs and `OsStr` APIs for execution.
- **`&CStr` / `CString` (NUL-terminated ABI):** Use compile-time `c"..."` literals for static C strings and `CString::new(bytes)?` (which rejects interior `\0` bytes) for dynamic FFI inputs.

### 2. Zero-Allocation Formatting (`write!`, `format_args!`, `fmt::from_fn`)
- **Stream, don't materialize:** Write directly to sinks with `write!(writer, ...)` instead of `writer.write_all(format!(...).as_bytes())?`.
- **Composable `Display` adapters (`1.93` / `1.95` `const` `core::fmt::from_fn`):** Wrap ad-hoc formatting closures in `fmt::from_fn(|f| ...)` to format joined lists, hex dumps, or redacted fields directly into `Formatter` with **zero heap allocation**.

### 3. Buffered I/O (`BufReader` / `BufWriter`), Short-Read Bans & Bounded `take()`
- **Batch syscalls & ban bare `.read()` / `.write()` (`clippy::unused_io_amount`):** Wrap `File` and `TcpStream` in `BufReader` / `BufWriter` for small I/O, and use `read_exact` / `write_all` (bare `read`/`write` legally transfer fewer bytes than requested!).
- **Mandatory `BufWriter::flush()?` & OOM bounds:** `Drop` on `BufWriter` **silently ignores flush errors**! Always call `buf_writer.flush()?` (and `file.sync_all()?` when durability matters). Cap untrusted readers with `reader.take(MAX_BYTES)` and reuse a single `.clear()`ed `String`/`Vec<u8>` across `read_line` loops!

### 4. Traversal-Safe `Path` Joining & Atomic Write-Then-Rename
- **`Path::join` / `PathBuf::push` overwrite trap:** `Path::new("/var/data").join("/etc/passwd")` evaluates to **`"/etc/passwd"`**! Reject `Component::Prefix`, `RootDir`, `ParentDir` (`..`), and empty paths before joining any external relative path onto a base directory.
- **Atomic file replacement:** Write to a unique sibling temp file in the **same directory**, `flush()?`, `sync_all()?`, and `std::fs::rename(&tmp, dest)?` so readers never observe truncated half-written files.

### 5. Shell-Free `Command`, `Instant` vs. `SystemTime` & Socket Timeouts
- **Subprocess & env safety:** Invoke binaries directly (`Command::new(prog).args([...]).env("K", "V")`), never via `"sh" "-c"` string concatenation, and never mutate multithreaded process state with `unsafe { env::set_var(...) }`.
- **Monotonic vs. wall clock:** Measure durations/timeouts exclusively with **`Instant`** (`SystemTime` can jump backward across NTP adjustments!). Set `set_read_timeout` and `set_write_timeout` on every blocking `std::net::TcpStream`.

## Text & I/O Safety Verification Commands

```sh
# Catch silent partial reads/writes, lossy Path->str unwraps, and wasteful format! allocations
cargo clippy --all-targets --all-features -- \
  -D warnings -D clippy::unused_io_amount -W clippy::path_buf_push_overwrite \
  -W clippy::format_in_format_args -W clippy::string_slice
```

## References
- [String/Path/Byte Vocabulary Types, UTF-8 Boundaries & Zero-Alloc Formatting](./references/string-types-utf8-boundaries-and-zero-alloc-formatting.md) — Type selection matrix, `1.91` `floor_char_boundary` safe truncation, `c"..."` `CStr` literals, and zero-alloc `fmt::from_fn` hex/list formatters.
- [Buffered I/O, Path-Traversal Firewalls, Atomic Persistence, Clocks & `Command`](./references/buffered-io-safe-filesystem-paths-clocks-and-process.md) — Bounded `Read::take` line scanner, `Component::Normal` sandbox join, atomic `sync_all`+`rename` writer, `Instant` deadlines, and shell-free `Command`.
