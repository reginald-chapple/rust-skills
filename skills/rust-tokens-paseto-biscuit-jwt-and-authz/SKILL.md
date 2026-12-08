---
name: rust-tokens-paseto-biscuit-jwt-and-authz
description: Guides cryptographic bearer tokens (`PASETO v4`, Eclipse `Biscuit`, hardened `JWT`) and fine-grained authorization (`casbin-rs` RBAC/ABAC) in Rust 2024: algorithm-lucid `rusty_paseto` (`V4`, `Local`/`Public`, `Footer`, `ImplicitAssertion`) over JOSE footguns; offline public-key capability attenuation with `biscuit-auth` Datalog `authorizer!` blocks; `jsonwebtoken >= 10.3.0` hardening against `alg: none` and RSA/HMAC confusion (pinned `Algorithm::EdDSA`, mandatory `exp`/`iss`/`aud`, `RFC 9700 §2.3` audience restriction, `401` + `WWW-Authenticate: Bearer`); and multi-tenant `casbin-rs` `PERM` (`RBAC with domains` + `deny-override` + ABAC ownership) without global write-lock bottlenecks. Use when issuing/verifying API tokens or designing RBAC/ABAC/capability authorization in Rust.
---

# Rust Security Tokens (`PASETO v4`, `Biscuit`, Hardened `JWT`) & Authorization (`Casbin`)

Distilled from **`rusty_paseto`**, **`paseto-auth`**, **Eclipse `biscuit-rust` (`biscuit-auth`)**, **Apache `casbin-rs`**, **IETF RFC 9700 (`§2.3` Audience Restriction) / RFC 9068 / RFC 6750**, **OWASP JWT Cheat Sheet**, and **Awesome Rust Security Guide (`CRY-2`)**.

> **Scope Distinction:** For interactive password login (Argon2id), stateful browser cookies (`tower-sessions` / `axum-login`), FIDO2 Passkeys, and OAuth 2.0 redirect/PKCE flows, use `rust-authn-sessions-passkeys-and-oauth2`.

## Core Engineering Rules

1. **Default to `PASETO v4` (`rusty_paseto`) Over JWT for First-Party Stateless Tokens:**
   - JOSE/JWT embeds attacker-controlled `alg` / `kid` headers before verification; PASETO binds version and purpose directly into the type system and wire prefix (**`v4.local.`** = XChaCha20 + BLAKE2b-MAC symmetric encryption; **`v4.public.`** = Ed25519 asymmetric signature) with **zero runtime algorithm negotiation**.
   - Bind tenant/channel context via V4 **`ImplicitAssertion`** (authenticated AEAD/signature AAD never transmitted in the token!) and key rotation IDs via authenticated **`Footer`**.
2. **Choose Eclipse `Biscuit` (`biscuit-auth`) for Microservice Delegation & Offline Attenuation:**
   - When an API gateway or user delegates a token to a downstream worker, forwarding a broad bearer JWT violates least privilege (`RFC 9700 §2.3`). A `Biscuit` holder can **offline-attenuate** a token (`biscuit.append(block!("check if resource(\"/orders/42\"), operation(\"read\");"))`) using only public-key cryptography—no round-trip to the central auth service!
3. **Harden External OIDC / OAuth2 `JWT` Verification (`jsonwebtoken >= 10.3.0`, `CRY-2`):**
   - Never use `jsonwebtoken < 10.3.0` (`RUSTSEC-2026-0068`) and **never** use `Validation::default()` or dispatch keys from `decode_header(token)?.alg` (enables `RS256` → `HS256` public-key HMAC forgery!).
   - Construct `Validation::new(Algorithm::EdDSA)` (or a single pinned asymmetric algorithm), call `set_issuer(&[...])`, `set_audience(&[...])`, and `set_required_spec_claims(&["exp", "iss", "aud", "sub"])`, cap `kid` lookup against a bounded in-memory JWKS map, and return **`401 Unauthorized` + `WWW-Authenticate: Bearer error="invalid_token"`** (never `400 Bad Request`!) on failure.
4. **Separate Coarse Token Scopes from Fine-Grained Multi-Tenant Authorization (`casbin-rs` + ABAC):**
   - Verify **both** functional role (`RBAC with domains`: `(subject, tenant_id, resource, action)` with `deny-override`) **and** object-level ownership (`ABAC` / SQL `WHERE tenant_id = $1 AND id = $2`) on every handler to eliminate Broken Object Level Authorization (BOLA / IDOR). Return `404 Not Found` (or uniform `403`) across tenant boundaries so cross-tenant IDs cannot be enumerated.
5. **Eliminate Global Write-Lock Bottlenecks Around `casbin::Enforcer`:**
   - `casbin::Enforcer` is `!Sync`. Never serialize 10,000 req/s behind `Mutex<Enforcer>`; share an immutable `Arc<Enforcer>` snapshot via `arc-swap` (`ArcSwap::load`) for lock-free concurrent `enforce(...)` reads, rebuilding and swapping a fresh `Enforcer` in the background only when policy rows change!

## Verification Commands

```sh
CARGO_BUILD_WARNINGS=deny cargo test --workspace --all-targets --all-features
cargo deny check advisories
```

## Reference Guides

- **[`PASETO v4`, `Biscuit` Capability Attenuation & Hardened `JWT` Verification](./references/paseto-v4-biscuit-attenuation-and-hardened-jwt.md)** — Token selection matrix, `rusty_paseto` V4 `Local`/`Public` + `ImplicitAssertion`, `biscuit-auth` Datalog attenuation/authorizer, `jsonwebtoken >= 10.3` anti-confusion `FromRequestParts` extractor, and verifiable claim/header validator.
- **[Multi-Tenant Authorization: `casbin-rs` `PERM`, Deny-Override RBAC & Object-Level ABAC](./references/casbin-perm-rbac-abac-and-tenant-isolation.md)** — `casbin-rs` `PERM` multi-tenant model, lock-free `ArcSwap` policy snapshots, BOLA/IDOR SQL tenant scoping, and verifiable multi-tenant RBAC + deny-override + ABAC evaluator.
