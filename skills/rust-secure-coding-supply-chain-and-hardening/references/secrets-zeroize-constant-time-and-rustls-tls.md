# Secret Zeroization, Constant-Time Verification, CSPRNG & `rustls` (`RFC 8996`)

Distilled from **Awesome Rust Security Guide (`CRY-1`–`CRY-10`)**, **OWASP Cryptographic Storage & TLS Cheat Sheets**, and **IETF RFC 8996 (BCP 195)**.

## 1. 2026 Rust Cryptography & TLS Selection Matrix

| Security Capability | Production Crate & Floor Version | Explicitly Avoid (Vulnerability / Debt) |
| :--- | :--- | :--- |
| **TLS 1.2 / TLS 1.3 (`RFC 8996`)** | **`rustls >= 0.23.45`** (default `aws-lc-rs` provider: hybrid PQ `X25519MLKEM768` + TLS 1.3/1.2) + **`rustls-platform-verifier`** (or `rustls-webpki >= 0.103.13`) | TLS 1.0 / 1.1 (**banned by RFC 8996**); unmaintained `webpki`; `danger_accept_invalid_certs`; missing `CryptoProvider` |
| **Secret Memory & Log Redaction** | **`secrecy >= 0.10`** (`SecretString`, `SecretBox<T>`) + **`zeroize`** | `#[derive(Debug)]` on key/token structs; `.env` files in prod (`dotenv` unmaintained); env vars leaked to child processes |
| **MAC / Tag Equality** | **`hmac::Mac::verify_slice`** (`>= 0.13`) or **`subtle::ConstantTimeEq`** (`>= 2.6`) | `tag_a == tag_b` (`[u8]::eq` branches early, leaking prefix length via timing!) |
| **CSPRNG Keys / Nonces / Tokens** | **`getrandom::fill`** (`>= 0.4.3`) | `rand % alphabet.len()` (modulo bias); `StdRng::seed_from_u64` for secrets |
| **AEAD Symmetric Encryption** | **`aes-gcm >= 0.10.3`** or **`chacha20poly1305`** (unique 96-bit nonce; `XChaCha20Poly1305` for random nonces > $2^{32}$ msgs) | Nonce reuse under the same key (total confidentiality + authenticity loss!); `sodiumoxide` (deprecated) |
| **Digital Signatures** | **`ed25519-dalek >= 2.0`** (`curve25519-dalek >= 4.1.3`), **`aws-lc-rs`** for constant-time RSA | `rsa` crate signing/decryption (`RUSTSEC-2023-0071` Marvin timing side-channel!) |
| **Cryptographic Hashing & KDF** | **`sha2 >= 0.11`**, **`blake3 >= 1.8`**, **`hkdf >= 0.13`** (passwords → **`argon2 >= 0.6`** Argon2id!) | MD5, SHA-1 (collision-broken); fast hashes (SHA-256/BLAKE3) directly on user passwords |

---

## 2. Redacted Zeroizing Secrets, Constant-Time Equality & Unbiased Token Generation

Even before pulling external crates (or inside zero-dependency security primitives), understand and enforce the exact mechanics behind `secrecy`/`zeroize`, `subtle`, and rejection-sampled token generation:
1. **Dead-store-proof zeroization:** Plain `buf.fill(0)` inside `Drop` can be **deleted by LLVM dead-store elimination**! Use `write_volatile` byte stores followed by `core::sync::atomic::compiler_fence(Ordering::SeqCst)` + `core::hint::black_box` (the exact mechanism inside `zeroize`).
2. **Constant-time byte equality:** Accumulate XOR differences across **all** bytes without short-circuiting (`black_box` barrier prevents LLVM from transforming the loop back into `memcmp` early-exit!).
3. **Unbiased alphabet mapping:** `byte % 62` biases bytes `0..8` because $256 = 4 \times 62 + 8$; reject bytes $\ge 248$ (`256 - (256 % 62)`):

```rust
//! Redacted zeroizing secret buffer, constant-time tag comparison, and unbiased rejection sampling.

use core::fmt;
use core::hint::black_box;
use core::sync::atomic::{Ordering, compiler_fence};

/// Fixed-capacity secret key buffer that redacts [`fmt::Debug`] and wipes memory via volatile writes on [`Drop`].
pub struct SecretKeyBytes<const N: usize> {
    bytes: [u8; N],
}

impl<const N: usize> SecretKeyBytes<N> {
    /// Wraps non-zero secret key material, failing closed on all-zero placeholder keys.
    ///
    /// # Errors
    ///
    /// Returns `Err("refusing all-zero secret key")` if every byte in `raw` is `0`.
    ///
    /// # Examples
    ///
    /// ```
    /// # use tier4_security_demo::SecretKeyBytes;
    /// assert!(SecretKeyBytes::from_non_zero([0_u8; 32]).is_err()); // Fails closed!
    /// let key = SecretKeyBytes::from_non_zero([0x42_u8; 32])?;
    /// assert_eq!(format!("{key:?}"), "SecretKeyBytes([REDACTED])");
    /// # Ok::<(), &'static str>(())
    /// ```
    pub fn from_non_zero(raw: [u8; N]) -> Result<Self, &'static str> {
        let mut any_nonzero = 0_u8;
        for &b in &raw {
            any_nonzero |= b;
        }
        if black_box(any_nonzero) == 0 {
            return Err("refusing all-zero secret key");
        }
        Ok(Self { bytes: raw })
    }

    /// Explicitly exposes secret bytes for a cryptographic operation (`secrecy::ExposeSecret` pattern).
    #[must_use]
    pub const fn expose_secret(&self) -> &[u8; N] {
        &self.bytes
    }
}

impl<const N: usize> fmt::Debug for SecretKeyBytes<N> {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("SecretKeyBytes([REDACTED])")
    }
}

impl<const N: usize> Drop for SecretKeyBytes<N> {
    #[expect(
        unsafe_code,
        reason = "write_volatile prevents LLVM dead-store elimination during secret zeroization"
    )]
    fn drop(&mut self) {
        // WHY: `write_volatile` + `compiler_fence` prevents LLVM dead-store elimination from eliding the wipe!
        for slot in &mut self.bytes {
            // SAFETY: `slot` is a valid, aligned mutable byte owned exclusively during `Drop`.
            unsafe {
                (&raw mut *slot).write_volatile(0);
            }
        }
        compiler_fence(Ordering::SeqCst);
        black_box(&self.bytes);
    }
}

/// Compares two fixed-size authentication tags in constant time without early-exit branches.
///
/// In service crates with dependencies, prefer `subtle::ConstantTimeEq` or `hmac::Mac::verify_slice`.
///
/// # Examples
///
/// ```
/// # use tier4_security_demo::constant_time_tag_eq;
/// assert!(constant_time_tag_eq(&[0xAA; 32], &[0xAA; 32]));
/// assert!(!constant_time_tag_eq(&[0xAA; 32], &[0xAB; 32]));
/// ```
#[must_use]
pub fn constant_time_tag_eq<const N: usize>(expected: &[u8; N], candidate: &[u8; N]) -> bool {
    let mut diff = 0_u8;
    for (&lhs, &rhs) in expected.iter().zip(candidate.iter()) {
        diff |= black_box(lhs ^ rhs);
    }
    black_box(diff) == 0
}

/// Maps CSPRNG entropy bytes onto `ALPHABET` (`62` base62 chars) with **zero modulo bias** via rejection sampling.
///
/// Pass raw CSPRNG bytes filled by `getrandom::fill(&mut entropy)`.
#[must_use]
pub fn unbiased_base62_from_entropy(entropy: &[u8], max_chars: usize) -> String {
    const ALPHABET: &[u8; 62] = b"0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz";
    // Largest multiple of 62 <= 256 is `4 * 62 = 248`; reject 248..=255 to eliminate modulo bias!
    const UNBIASED_CEILING: u8 = 248;

    let mut token = String::with_capacity(max_chars);
    for &byte in entropy {
        if token.len() == max_chars {
            break;
        }
        if byte < UNBIASED_CEILING
            && let Some(&ch) = ALPHABET.get(usize::from(byte % 62))
        {
            token.push(char::from(ch));
        }
    }
    token
}
```

---

## 3. RFC 8996 TLS 1.2 / 1.3 Enforcement Rules (`rustls >= 0.23.45`)

Per **IETF RFC 8996 (BCP 195)**, TLS 1.0 and TLS 1.1 **MUST NOT** be negotiated:
- `rustls` supports **exclusively TLS 1.3 and RFC-compliant AEAD TLS 1.2** out of the box (TLS 1.0/1.1, CBC/RC4/3DES, and static RSA key exchange do not even exist in `rustls`!).
- Always keep the default `aws-lc-rs` crypto provider active (or call `CryptoProvider::install_default` once in `main` if disabling default features so `ClientConfig::builder()` cannot panic at runtime!).
- Never implement `rustls::client::danger::ServerCertVerifier` to bypass hostname, expiry, or CA chain verification—even in staging/tests, generate a local root CA (`rcgen`) and load it into a test `RootCertStore` instead!
