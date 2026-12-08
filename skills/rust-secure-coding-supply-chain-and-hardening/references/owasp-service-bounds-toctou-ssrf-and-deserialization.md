# OWASP Service Hardening: Deserialization, TOCTOU, SSRF IP Firewalls & Log Hygiene

Distilled from **OWASP `CheatSheetSeries` (Input Validation, Deserialization, SSRF, Logging, File Upload)** and **Awesome Rust Security Guide (`SVC-1`–`SVC-14`, `CON-6`)**.

## 1. Service Boundary Defense Checklist (`SVC-1`–`SVC-14`)

| Threat Vector | Vulnerable Rust Default / Mistake | Hardened Production Control |
| :--- | :--- | :--- |
| **Slowloris & connection exhaustion (`SVC-1`)** | Bare `axum::serve` (no HTTP/1 header read timeout, uncapped sockets) | `hyper::server::conn::http1::Builder::new().timer(TokioTimer::new()).header_read_timeout(10s)` + `Semaphore` connection cap; `h2 >= 0.4.16` `max_concurrent_streams` |
| **Payload & decompression bombs (`SVC-4`, `SVC-5`)** | Streaming body / `flate2`/`zstd` decoder without `Read::take` cap | `tower_http::limit::RequestBodyLimitLayer` + `decoder.take(MAX_DECOMPRESSED + 1)` |
| **Unvalidated deserialization (`SVC-6`, `SVC-7`)** | `#[derive(Deserialize)]` directly onto domain structs | Deserialize into raw DTO or **`#[serde(try_from = "RawDto")]`** enforcing length/charset/range invariants |
| **Path TOCTOU & Zip-Slip (`CON-6`, `SVC-9`, `SVC-10`)** | `fs::metadata(&p)` then `File::open(&p)` (symlink swap!); `Entry::unpack` | Capability handle `cap_std::fs::Dir` (`>= 4.0.3`); `tar >= 0.4.46` `unpack_in` / `zip >= 2.3.0` `extract` into empty dir |
| **Child-process env leak (`SVC-11`)** | `Command::new(tool)` inherits all parent cloud/DB env vars | Call **`Command::new(tool).env_clear()`** and pass only allowlisted `.env("PATH", ...)` vars! |
| **SSRF on outbound webhooks (`SVC-12`)** | `reqwest::Client::new()` (no timeout, 10 redirects, system proxy, `169.254.169.254` allowed!) | `timeout(5s)` + `redirect::Policy::none()` + `no_proxy()` + **custom DNS resolver rejecting non-global IPs** (Section 2)! |
| **Log injection & PII leaks (`SVC-13`, `SVC-14`)** | `#[tracing::instrument]` (logs all args!) + `%user_input` newlines + `{err}` in HTTP 500 | `#[tracing::instrument(skip_all, fields(req_id = %id))]` + sanitize control chars + generic `"internal error"` HTTP body |

---

## 2. SSRF Outbound IP Firewall (Catching Cloud Metadata, Loopback & IPv4-Mapped IPv6!)

Validating URL hostnames as strings fails against DNS rebinding, decimal IP encodings, and **IPv4-mapped IPv6 addresses (`::ffff:169.254.169.254` / `::ffff:127.0.0.1`)**! Always validate **every resolved `IpAddr` inside your HTTP client's custom DNS resolver** right before connecting:

```rust
//! SSRF outbound IP firewall (covering IPv4-mapped IPv6) and control-character log sanitization.

use std::net::{IpAddr, Ipv4Addr, Ipv6Addr};

/// Returns `true` iff `ip` is a public routable unicast Internet address safe for outbound webhook/URL fetches.
///
/// Rejects loopback, RFC 1918 private networks, link-local / cloud IMDS (`169.254.0.0/16`, `fe80::/10`),
/// CGNAT (`100.64.0.0/10`), unique-local IPv6 (`fc00::/7`), documentation/benchmarking ranges, multicast,
/// unspecified, broadcast, **and IPv4-mapped IPv6 (`::ffff:x.x.x.x`) wrappers**!
///
/// # Examples
///
/// ```
/// use std::net::IpAddr;
/// # use tier4_security_demo::is_public_egress_ip;
/// assert!(is_public_egress_ip("93.184.216.34".parse::<IpAddr>()?));
/// assert!(!is_public_egress_ip("169.254.169.254".parse::<IpAddr>()?)); // AWS/GCP IMDS blocked!
/// assert!(!is_public_egress_ip("100.64.0.1".parse::<IpAddr>()?));      // Tailscale/CGNAT blocked!
/// assert!(!is_public_egress_ip("::ffff:127.0.0.1".parse::<IpAddr>()?)); // Mapped loopback blocked!
/// assert!(!is_public_egress_ip("fd00::1".parse::<IpAddr>()?));         // IPv6 ULA blocked!
/// # Ok::<(), std::net::AddrParseError>(())
/// ```
#[must_use]
pub const fn is_public_egress_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => is_public_ipv4(v4),
        IpAddr::V6(v6) => {
            // CRITICAL: Unwrap IPv4-mapped (`::ffff:a.b.c.d`) addresses so attackers cannot bypass IPv4 blocks!
            if let Some(mapped_v4) = v6.to_ipv4_mapped() {
                return is_public_ipv4(mapped_v4);
            }
            is_public_ipv6(v6)
        }
    }
}

const fn is_public_ipv4(ip: Ipv4Addr) -> bool {
    let octets = ip.octets();
    if ip.is_private()
        || ip.is_loopback()
        || ip.is_link_local()
        || ip.is_broadcast()
        || ip.is_documentation()
        || ip.is_unspecified()
        || ip.is_multicast()
    {
        return false;
    }
    // Block Shared Address Space / CGNAT (RFC 6598: `100.64.0.0/10`), IETF protocol assignments (`192.0.0.0/24`),
    // benchmarking (`198.18.0.0/15`), and reserved Class E (`240.0.0.0/4`):
    let is_cgnat = octets[0] == 100 && (octets[1] & 0b1100_0000) == 64;
    let is_ietf_proto = octets[0] == 192 && octets[1] == 0 && octets[2] == 0;
    let is_benchmark = octets[0] == 198 && (octets[1] == 18 || octets[1] == 19);
    let is_reserved = octets[0] >= 240;
    !(is_cgnat || is_ietf_proto || is_benchmark || is_reserved)
}

const fn is_public_ipv6(ip: Ipv6Addr) -> bool {
    let segs = ip.segments();
    if ip.is_loopback() || ip.is_unspecified() || ip.is_multicast() || ip.is_unique_local() || ip.is_unicast_link_local() {
        return false;
    }
    // Block IPv6 documentation (`2001:db8::/32`) and discard-only (`100::/64`):
    let is_doc = segs[0] == 0x2001 && segs[1] == 0x0db8;
    let is_discard = segs[0] == 0x0100 && segs[1] == 0 && segs[2] == 0 && segs[3] == 0;
    !(is_doc || is_discard)
}
```

---

## 3. Log-Injection Sanitization & Fail-Closed Domain Input Validation

Attackers embed `\r`, `\n`, and ANSI escape sequences (`\x1b[...`) inside HTTP headers or usernames to forge fake audit log lines (`SVC-13`):

```rust
/// Scrubs ASCII/Unicode control characters (including `\r`, `\n`, `\x1b`) and caps length for safe single-line logging.
///
/// # Examples
///
/// ```
/// # use tier4_security_demo::sanitize_for_log_field;
/// assert_eq!(sanitize_for_log_field("alice\nINFO fake=admin", 64), "alice_INFO fake=admin");
/// ```
#[must_use]
pub fn sanitize_for_log_field(untrusted: &str, max_chars: usize) -> String {
    untrusted
        .chars()
        .take(max_chars)
        .map(|c| if c.is_control() { '_' } else { c })
        .collect()
}
```
