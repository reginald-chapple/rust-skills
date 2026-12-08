# OAuth 2.0 Security BCP (`RFC 9700` / `RFC 8252`): PKCE `S256`, Exact Redirects & Refresh Rotation

Distilled from **IETF RFC 9700 (BCP 240, Jan 2025)**, **RFC 8252 (Native Apps)**, **RFC 7636 (PKCE)**, and **OWASP OAuth2 Cheat Sheet**.

## 1. RFC 9700 (BCP 240) Mandatory OAuth 2.0 Threat & Mitigation Matrix

| Legacy RFC 6749 Feature / Attack | RFC 9700 Status & Section | Required Rust 2026 Implementation |
| :--- | :--- | :--- |
| **Implicit Grant (`response_type=token`)** | **Deprecated (`SHOULD NOT`, `§2.1.2`)** | Use **Authorization Code + PKCE `S256`** for SPAs, mobile, CLI, and server apps |
| **Password Grant (`grant_type=password`)** | **FORBIDDEN (`MUST NOT`, `§2.4`)** | Breaks MFA/Passkeys & exposes credentials to client; remove completely |
| **Authorization Code Injection & CSRF (`§4.5`, `§4.7`)** | **PKCE `S256` Mandatory (`§2.1.1`)** | `code_challenge_method=S256` (`plain` forbidden unless physically impossible); bind `state`/PKCE to user-agent cookie |
| **PKCE Downgrade Attack (`§4.8`)** | **`MUST` reject mismatch (`§2.1.1`)** | Reject token request if `code_challenge` was stored and `code_verifier` is missing, **or** if `code_verifier` is sent when no `code_challenge` was stored! |
| **Prefix / Wildcard `redirect_uri` (`§4.1`)** | **Exact String Match (`MUST`, `§2.1`)** | Byte-exact URI match; sole exception: ephemeral port on `http://127.0.0.1` or `http://[::1]` for native CLI/desktop apps (`RFC 8252 §7.3`) |
| **Multi-IdP Mix-Up Attack (`§4.4`)** | **`iss` Verification (`REQUIRED`, `§2.1`)** | Verify callback `iss` parameter (`RFC 9207`) or per-issuer distinct callback URI before sending code to token endpoint |
| **Stolen Refresh Token Replay (`§4.14`)** | **Sender-Constrain or Rotate (`MUST`, `§2.2.2`)** | Issue a new refresh token on every use; if an **already-rotated** token is replayed, **revoke the entire token family** immediately! |
| **`307 Temporary Redirect` on POST (`§4.12`)** | **`MUST` use `303 See Other`** | `307` forwards POST body credentials to redirect target; always redirect via `303 See Other` |

---

## 2. Verifiable RFC 9700 + RFC 8252 Redirect Validator, PKCE Downgrade Guard & Refresh-Family Revocation

```rust
//! Pure-Rust IETF RFC 9700 (BCP 240) & RFC 8252 validators: exact/loopback `redirect_uri` matching,
//! anti-downgrade PKCE state enforcement, and replay-detecting refresh-token family rotation.

use std::collections::BTreeMap;

/// Client profile governing `redirect_uri` rules under RFC 9700 §2.1 and RFC 8252 §7.3.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OAuthClientKind {
    /// Web / SPA / confidential server client: requires HTTPS (no plaintext HTTP!) and byte-exact URI match.
    WebOrConfidential,
    /// Native desktop / CLI app (`RFC 8252 §7.3`): permits dynamic port on `http://127.0.0.1` or `http://[::1]` ONLY.
    NativeLoopback,
}

/// Validates `requested_uri` against `registered_uri` per **RFC 9700 §2.1 / §2.6** and **RFC 8252 §7.3**.
///
/// - Rejects URI fragments (`#...`) and open-redirector path traversal (`..`).
/// - Requires `https://` for [`OAuthClientKind::WebOrConfidential`] with **exact string equality**.
/// - Allows ephemeral port variation (`1024..=65535`) *only* on `http://127.0.0.1:<port>/path` or
///   `http://[::1]:<port>/path` for [`OAuthClientKind::NativeLoopback`] (`http://localhost` is rejected per
///   RFC 8252 §8.3 DNS hijack guidance!).
///
/// # Examples
///
/// ```
/// # use tier5_authn_oauth_demo::{OAuthClientKind, validate_redirect_uri_rfc9700};
/// assert!(validate_redirect_uri_rfc9700(
///     "https://app.example.com/oauth/cb",
///     "https://app.example.com/oauth/cb",
///     OAuthClientKind::WebOrConfidential,
/// ));
/// // Subpath / query tampering rejected by exact string match:
/// assert!(!validate_redirect_uri_rfc9700(
///     "https://app.example.com/oauth/cb",
///     "https://app.example.com/oauth/cb?next=https://evil.test",
///     OAuthClientKind::WebOrConfidential,
/// ));
/// // RFC 8252 §7.3 native loopback dynamic port allowed when scheme, IP literal, and path match exactly:
/// assert!(validate_redirect_uri_rfc9700(
///     "http://127.0.0.1/callback",
///     "http://127.0.0.1:54321/callback",
///     OAuthClientKind::NativeLoopback,
/// ));
/// ```
#[must_use]
pub fn validate_redirect_uri_rfc9700(
    registered_uri: &str,
    requested_uri: &str,
    kind: OAuthClientKind,
) -> bool {
    if requested_uri.contains('#') || requested_uri.contains("..") {
        return false;
    }
    match kind {
        OAuthClientKind::WebOrConfidential => {
            registered_uri.starts_with("https://") && registered_uri == requested_uri
        }
        OAuthClientKind::NativeLoopback => {
            if registered_uri.starts_with("https://") {
                return registered_uri == requested_uri;
            }
            match (
                split_loopback_http(registered_uri),
                split_loopback_http(requested_uri),
            ) {
                (Some((reg_host, None, reg_path)), Some((req_host, Some(port), req_path))) => {
                    reg_host == req_host && port >= 1024 && reg_path == req_path
                }
                _ => false,
            }
        }
    }
}

fn split_loopback_http(uri: &str) -> Option<(&str, Option<u16>, &str)> {
    let rest = uri.strip_prefix("http://")?;
    let slash_idx = rest.find('/')?;
    let (authority, path) = rest.split_at(slash_idx);
    if let Some(port_part) = authority.strip_prefix("127.0.0.1:") {
        Some(("127.0.0.1", Some(port_part.parse().ok()?), path))
    } else if authority == "127.0.0.1" {
        Some(("127.0.0.1", None, path))
    } else if let Some(port_part) = authority.strip_prefix("[::1]:") {
        Some(("[::1]", Some(port_part.parse().ok()?), path))
    } else if authority == "[::1]" {
        Some(("[::1]", None, path))
    } else {
        None
    }
}

/// Stored PKCE `S256` binding attached to a single-use authorization code (`RFC 9700 §2.1.1`, `§4.8.2`).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct StoredPkceChallenge {
    /// Expected `BASE64URL-NOPAD(SHA256(code_verifier))` (43 ASCII chars).
    pub s256_challenge: String,
}

/// Enforces RFC 9700 §2.1.1 & §4.8.2 PKCE verification and **downgrade prevention** at `/oauth/token`.
///
/// `compute_s256_b64url` hashes the raw `code_verifier` (`43..=128` RFC 7636 unreserved chars) using
/// `sha2::Sha256` + `base64::engine::general_purpose::URL_SAFE_NO_PAD`.
///
/// # Errors
///
/// Rejects missing verifiers, unexpected verifiers when no challenge was registered (downgrade probe!),
/// invalid RFC 7636 verifier length/charset, or mismatched `S256` digests.
///
/// # Examples
///
/// ```
/// # use tier5_authn_oauth_demo::{StoredPkceChallenge, verify_pkce_no_downgrade};
/// let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk";
/// let stored = Some(StoredPkceChallenge { s256_challenge: String::from("derived_s256_tag") });
/// assert!(verify_pkce_no_downgrade(stored.as_ref(), Some(verifier), |_| String::from("derived_s256_tag")).is_ok());
/// // RFC 9700 §4.8.2 downgrade guard: sending `code_verifier` when auth request had NO `code_challenge` MUST fail!
/// assert!(verify_pkce_no_downgrade(None, Some(verifier), |_| String::from("derived_s256_tag")).is_err());
/// ```
pub fn verify_pkce_no_downgrade(
    stored: Option<&StoredPkceChallenge>,
    provided_verifier: Option<&str>,
    compute_s256_b64url: impl FnOnce(&str) -> String,
) -> Result<(), &'static str> {
    match (stored, provided_verifier) {
        (Some(challenge), Some(verifier)) => {
            if !(43..=128).contains(&verifier.len())
                || !verifier.bytes().all(|b| {
                    b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~')
                })
            {
                return Err("PKCE code_verifier violates RFC 7636 §4.1 length/charset");
            }
            let derived = compute_s256_b64url(verifier);
            if derived == challenge.s256_challenge {
                Ok(())
            } else {
                Err("PKCE S256 code_verifier mismatch")
            }
        }
        (Some(_), None) => Err("missing required PKCE code_verifier"),
        (None, Some(_)) => Err("RFC 9700 §4.8.2 PKCE downgrade detected: verifier sent without challenge"),
        (None, None) => Err("RFC 9700 §2.1.1 requires PKCE S256 on authorization code flows"),
    }
}

/// Replay-detecting Refresh-Token Rotation tracker (`RFC 9700 §2.2.2` / `§4.14.2`).
///
/// Whenever a refresh token is exchanged, its generation advances. If an **older generation** in the same
/// family is ever presented again (either attacker or victim replayed a stolen token!), the **entire family**
/// is immediately revoked, forcing fresh interactive re-authentication!
#[derive(Debug, Default)]
pub struct RefreshTokenFamilyStore {
    /// Maps `family_id -> (active_generation, revoked)`.
    families: BTreeMap<u64, (u32, bool)>,
}

impl RefreshTokenFamilyStore {
    /// Issues generation `1` for a newly authenticated `family_id`.
    pub fn issue_family(&mut self, family_id: u64) -> u32 {
        self.families.insert(family_id, (1, false));
        1
    }

    /// Rotates `(family_id, presented_generation)` -> `Ok(next_generation)`, or revokes the whole family on replay!
    ///
    /// # Errors
    ///
    /// Returns `Err` and permanently revokes `family_id` if `presented_generation` was already consumed!
    ///
    /// # Examples
    ///
    /// ```
    /// # use tier5_authn_oauth_demo::RefreshTokenFamilyStore;
    /// let mut store = RefreshTokenFamilyStore::default();
    /// let gen1 = store.issue_family(9001);
    /// let gen2 = store.rotate(9001, gen1)?; // Legitimate rotation -> gen 2 active
    /// // Attacker replays stolen `gen1`: detected AND revokes `gen2` across the entire family!
    /// assert!(store.rotate(9001, gen1).is_err());
    /// assert!(store.rotate(9001, gen2).is_err()); // Victim's `gen2` is now safely revoked too!
    /// # Ok::<(), &'static str>(())
    /// ```
    pub fn rotate(&mut self, family_id: u64, presented_generation: u32) -> Result<u32, &'static str> {
        let Some((active_gen, revoked)) = self.families.get_mut(&family_id) else {
            return Err("unknown refresh token family");
        };
        if *revoked {
            return Err("refresh token family revoked");
        }
        if presented_generation != *active_gen {
            // REPLAY DETECTED! Compromised token family—burn every active token in this family immediately!
            *revoked = true;
            return Err("refresh token replay detected; entire token family revoked");
        }
        *active_gen = active_gen.saturating_add(1);
        Ok(*active_gen)
    }
}
```
