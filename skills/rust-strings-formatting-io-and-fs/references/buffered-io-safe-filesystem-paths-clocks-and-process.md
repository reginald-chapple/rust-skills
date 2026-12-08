# Buffered I/O, Path-Traversal Firewalls, Atomic Persistence, Clocks & `Command`

Distilled from **`std::io`**, **`std::fs`**, **`std::path`**, **`std::process::Command`**, **`std::time`**, and **OWASP Path-Traversal / Command-Injection Defenses**.

## 1. Bounded `Read::take`, Buffer-Reusing `BufRead` & Explicit `BufWriter::flush()`

1. **OOM DoS on `read_to_string` / `read_line`:** An untrusted socket or pipe sending 4 GB without a `\n` causes `read_line` to grow `String` until OOM! Always cap streams via `io::Read::take(limit + 1)` and reuse a single cleared `String` buffer across lines.
2. **Silent data loss on `BufWriter` drop:** `impl Drop for BufWriter` ignores errors from its final flush. Always call `writer.flush()?` (and `file.sync_all()?` for durable disk state) explicitly!

```rust
//! Bounded `BufRead` streaming, `Component::Normal` path firewall, atomic writes, and `Instant` budgets.

use std::fs::{self, File};
use std::io::{self, BufRead, BufReader, BufWriter, Read, Write};
use std::path::{Component, Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

/// Counts non-empty lines from `source`, rejecting streams larger than `max_bytes` and reusing one buffer.
///
/// # Errors
///
/// Returns [`io::ErrorKind::InvalidData`] if `source` exceeds `max_bytes`, or propagates underlying read/UTF-8 errors.
///
/// # Examples
///
/// ```
/// # use tier2_strings_io::count_non_empty_lines_bounded;
/// let payload = &b"alpha\n\nbeta\n"[..];
/// assert_eq!(count_non_empty_lines_bounded(payload, 64)?, 2);
/// assert!(count_non_empty_lines_bounded(payload, 4).is_err());
/// # Ok::<(), std::io::Error>(())
/// ```
pub fn count_non_empty_lines_bounded<R: Read>(source: R, max_bytes: u64) -> io::Result<usize> {
    let mut reader = BufReader::new(source.take(max_bytes.saturating_add(1)));
    let mut line = String::new();
    let mut total_bytes = 0_u64;
    let mut count = 0_usize;

    loop {
        line.clear(); // Reuses heap capacity across every line!
        let n = reader.read_line(&mut line)?;
        if n == 0 {
            return Ok(count);
        }
        total_bytes += n as u64;
        if total_bytes > max_bytes {
            return Err(io::Error::new(
                io::ErrorKind::InvalidData,
                "input stream exceeded maximum byte budget",
            ));
        }
        if !line.trim().is_empty() {
            count += 1;
        }
    }
}
```

---

## 2. Traversal-Safe `Path` Sandboxing & Crash-Safe Atomic File Writes

`base.join(user_input)` does **not** confine `user_input` inside `base`: `Path::new("/srv/uploads").join("/etc/shadow")` returns `"/etc/shadow"`, and `"../../secret"` escapes upward!

```rust
/// Joins an untrusted relative `subpath` onto `sandbox_root`, rejecting `/`, prefixes, and `..`.
///
/// # Errors
///
/// Returns [`io::ErrorKind::PermissionDenied`] if `subpath` is empty or contains non-normal components.
///
/// # Examples
///
/// ```
/// use std::path::Path;
/// # use tier2_strings_io::resolve_confined_subpath;
/// let root = Path::new("/srv/artifacts");
/// assert_eq!(
///     resolve_confined_subpath(root, Path::new("reports/q4.json"))?.as_path(),
///     Path::new("/srv/artifacts/reports/q4.json")
/// );
/// assert!(resolve_confined_subpath(root, Path::new("/etc/passwd")).is_err());
/// assert!(resolve_confined_subpath(root, Path::new("../secrets.env")).is_err());
/// # Ok::<(), std::io::Error>(())
/// ```
pub fn resolve_confined_subpath(sandbox_root: &Path, subpath: &Path) -> io::Result<PathBuf> {
    let mut out = sandbox_root.to_path_buf();
    let mut saw_segment = false;

    for comp in subpath.components() {
        match comp {
            Component::Normal(seg) => {
                out.push(seg);
                saw_segment = true;
            }
            Component::CurDir => {}
            Component::ParentDir | Component::RootDir | Component::Prefix(_) => {
                return Err(io::Error::new(
                    io::ErrorKind::PermissionDenied,
                    "path traversal or absolute root rejected",
                ));
            }
        }
    }

    if !saw_segment {
        return Err(io::Error::new(
            io::ErrorKind::InvalidInput,
            "subpath must contain at least one normal filename segment",
        ));
    }
    Ok(out)
}

/// Atomically persists `contents` to `dest` via a sibling temporary file, explicit flush, `sync_all`, and `rename`.
///
/// # Errors
///
/// Propagates filesystem creation, write, fsync, or rename failures while cleaning up any leftover temp file.
pub fn write_file_atomic(dest: &Path, contents: &[u8]) -> io::Result<()> {
    let parent = dest.parent().unwrap_or_else(|| Path::new("."));
    let file_name = dest
        .file_name()
        .ok_or_else(|| io::Error::new(io::ErrorKind::InvalidInput, "destination has no filename"))?;

    let mut tmp_name = file_name.to_os_string();
    tmp_name.push(".tmp");
    let tmp_path = parent.join(tmp_name);

    let write_res = (|| -> io::Result<()> {
        let file = File::create(&tmp_path)?;
        let mut writer = BufWriter::new(file);
        writer.write_all(contents)?;
        writer.flush()?; // Mandatory: surfaces buffered write errors before `into_inner`
        let file = writer.into_inner().map_err(io::IntoInnerError::into_error)?;
        file.sync_all()?; // Ensures data hits disk before directory pointer swap
        fs::rename(&tmp_path, dest)
    })();

    if write_res.is_err() {
        drop(fs::remove_file(&tmp_path));
    }
    write_res
}
```

---

## 3. Monotonic `Instant` Deadlines & Shell-Free `process::Command`

- **`Instant` vs. `SystemTime`:** Never compute `let start = SystemTime::now();` for timeouts—NTP leaps cause `SystemTime::now().duration_since(start)` to return `Err(SystemTimeError)` or stall! Use `Instant::now()` and `deadline.saturating_duration_since(Instant::now())`.
- **Shell-free `Command` + per-child `.env()`:** Avoid `unsafe { std::env::set_var(...) }` (Edition 2024 `unsafe fn`) and shell metacharacter injection by configuring arguments and env vars directly on `Command`:

```rust
/// Computes remaining timeout budget monotonically (clamping expired deadlines to [`Duration::ZERO`]).
#[must_use]
pub fn remaining_budget(deadline: Instant, now: Instant) -> Duration {
    deadline.saturating_duration_since(now)
}

/// Invokes a git subcommand directly without a shell and with isolated child environment variables.
///
/// # Errors
///
/// Returns an [`io::Error`] if spawning fails or the process exits with a non-zero status.
pub fn run_git_rev_parse(repo_dir: &Path) -> io::Result<String> {
    let output = Command::new("git")
        .current_dir(repo_dir)
        .arg("rev-parse")
        .arg("--short")
        .arg("HEAD")
        // Thread-safe child-only environment override (zero `unsafe` `std::env::set_var` needed!):
        .env("LC_ALL", "C")
        .stdin(Stdio::null())
        .output()?;

    if !output.status.success() {
        return Err(io::Error::other("git rev-parse exited with failure"));
    }
    Ok(String::from_utf8_lossy(&output.stdout).trim().to_owned())
}
```
