# rust-skills

A curated collection of **24 progressive-disclosure Rust Edition 2024 (`rustc 1.100.1` baseline) engineering skills** for AI coding agents, spanning modern Rust 2024 language & `1.85–1.100.1` standard-library idioms, ownership/lifetimes/`Pin` projections, algebraic data types (`!` never type) & overflow-safe conversions, traits/GATs/precise-capturing RPIT (`use<..>`), structured `core::error::Error` diagnostics & panic firewalls, zero-cost collections/iterators/UTF-8/filesystem I/O, lock-free atomics & cancel-safe `async` concurrency, hygienic macros & `const` `.rodata` LUTs, Strict-Provenance `unsafe` & `cxx` FFI, `std::alloc::Allocator` (`1.100`) arenas & safe `#[target_feature]` SIMD, Resolver-v3 Cargo workspaces & hermetic `build.rs`, `no_std` MMIO & `sat-rs` flight-software FDIR, **first-class `rustdoc` & Zero-Dread human-first code explanation**, 5-layer `Clippy`/Miri (Stacked & Tree Borrows)/Sanitizer/`loom` verification, severity-tiered PR & `unsafe`/`.await` code review, supply-chain/OWASP/`rustls` hardening, Hexagonal Domain-Driven Design & CQRS/Event Sourcing, RFC 9110 `axum 0.8` + `sqlx 0.8` services, Argon2id/Session/Passkey/OAuth 2.0 (`RFC 9700` BCP 240) authentication, `PASETO v4`/Eclipse `Biscuit`/hardened `JWT` + `Casbin` authorization, superscalar CPU numerical/scientific computing (`PyO3`/`maturin`), and neurosymbolic **Lean 4 formal verification** (`Charon + Aeneas`, `Hax`, `leanfran`, and `@[export]` `lean-sys` C FFI).

## Architecture & Design Principles

Each skill under [`skills/`](./skills/) is organized for **progressive disclosure** so agents keep a small prompt footprint (`~40–70` lines per `SKILL.md`) until deep reference tables and patterns are needed:

```text
skills/
└── rust-<skill-name>/
    ├── SKILL.md            # ~40–70 lines: activation triggers, Scope Distinction, 5 core rules, CLI gates
    ├── scripts/            # Optional executable verification helpers (e.g., verify_rust.sh)
    └── references/
        └── *.md            # ~100–260 lines: decision matrices & compiler/Clippy/doctest-verified Rust 2024 code
```

- **Modern Rust Edition 2024 (`rustc 1.100.1` Verified Baseline):** Embraces Edition 2024 defaults and `1.85–1.100.1` stabilizations—including RPIT lifetime capture & `use<..>`, `AsyncFn*`, `let` chains (`1.88`) & `if let` match guards (`1.95`), `[T]::as_chunks`, `str::floor_char_boundary` (`1.91`), `&raw const` / `&raw mut` (banning `static mut` references), `#[unsafe(no_mangle)]` / `#[unsafe(naked)]`, stabilized `!` never type (`1.100`), `std::alloc::Allocator` (`1.100`), `core::mem::DropGuard` (`1.100`), Cargo Resolver v3 (`resolver = "3"`), `[workspace.lints.cargo] unused_dependencies` (`1.100`), and `CARGO_BUILD_WARNINGS=deny` (`1.97`).
- **First-Class "Zero-Dread" Self-Explaining Code Standard:** Elevated as a dedicated core skill ([`rust-documentation-rustdoc-and-explanation`](./skills/rust-documentation-rustdoc-and-explanation/SKILL.md)) and modeled across all 50 reference guides: every module starts with a `//!` mental-model narrative, every public API documents `# Errors` / `# Panics` / `# Safety` / `# Cancel Safety` + executable `# Examples`, and non-obvious borrow splits, field drop ordering, and single-operation `unsafe` blocks carry structured `// WHY:`, `// INVARIANT:`, and `// SAFETY:` comments so human code review feels effortless.
- **Empirically Compiler-, Clippy- & Doctest-Verified:** Standalone Rust code across all 24 skills (`88/88` Edition 2024 merged doctests, including `standalone_crate` and negative `compile_fail,E0xxx` invariant proofs) was compiled and tested on `rustc 1.100.1` / `cargo 1.100.1` / `clippy 0.1.100` with **zero warnings** under `CARGO_BUILD_WARNINGS=deny`, `RUSTDOCFLAGS="-D warnings"`, `clippy::unwrap_used = "deny"`, `clippy::indexing_slicing = "deny"`, `clippy::undocumented_unsafe_blocks = "deny"`, and `clippy::multiple_unsafe_ops_per_block = "deny"`.

---

## Skill Catalog (24 Skills Across 7 Tiers)

### Tier 1 — Foundations: Idioms, Ownership, Types & Traits

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`rust-edition-2024-idioms-and-style`](./skills/rust-edition-2024-idioms-and-style/SKILL.md) | Edition 2024 semantic shifts (`RPIT` capture, temporary drop order in `if let`/`match`/tail exprs, `unsafe_op_in_unsafe_fn`, `#[unsafe(..)]`, `gen` reservation), `1.85–1.100.1` stdlib baseline (`DropGuard`, `Vec::from_fn`, `trim_prefix`), RFC 430 `C-CONV` naming, and C++ → Rust mental-model shifts | `edition-2024-migration-and-modern-1-100-baseline.md`, `rfc430-naming-style-edition-and-cpp-mental-model.md` |
| [`rust-ownership-borrowing-lifetimes-and-pin`](./skills/rust-ownership-borrowing-lifetimes-and-pin/SKILL.md) | Move vs. `Copy`, deterministic top-to-bottom struct/enum field `Drop` order, disjoint field borrow splitting & `split_at_mut`, `mismatched_lifetime_syntaxes` (`1.89`), variance (`PhantomData`), `Cell`/`RefCell`/`OnceLock`/`LazyLock`, `Cow<'a, B>`, `Rc`/`Weak`, and structural `Pin` projections (`!Unpin`) | `moves-drop-order-borrow-splitting-and-variance.md`, `interior-mutability-cow-rc-and-pin-projections.md` |
| [`rust-types-patterns-and-control-flow`](./skills/rust-types-patterns-and-control-flow/SKILL.md) | Parse-don't-validate newtypes, typestate machines, `#[non_exhaustive]` evolution, stabilized `!` never type (`1.100`), Edition 2024 `ref`/`mut` binding ergonomics, `let` chains (`1.88`) & `if let` guards (`1.95`), `checked_*`/`saturating_*` arithmetic, `f64::total_cmp`, and `From`/`TryFrom` over `as` casts | `adts-newtypes-never-type-and-pattern-matching.md`, `integer-overflow-floating-point-and-safe-conversions.md` |
| [`rust-traits-generics-and-coherence`](./skills/rust-traits-generics-and-coherence/SKILL.md) | Orphan rule & coherence, sealed traits, associated types vs. generics, GATs (`LendingIterator`), RPIT/RPITIT `use<..>` (`E0799` trait vs. impl rules), `dyn` compatibility & supertrait upcasting (`1.86`), `Fn`/`FnMut`/`FnOnce` & `AsyncFn*` (`1.85`), and `const` generics (`_` inference `1.89`) | `coherence-sealed-traits-gats-and-rpit-capturing.md`, `dyn-compatibility-upcasting-closures-and-const-generics.md` |

### Tier 2 — Core Standard Library, Error Handling, Text/I/O & Concurrency

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`rust-error-handling-panics-and-diagnostics`](./skills/rust-error-handling-panics-and-diagnostics/SKILL.md) | `core::error::Error` `source()` chains (never interpolating `{source}` twice in `Display`), library typed `thiserror` enums vs. application `anyhow` context, `ControlFlow<B, C>`, `#[track_caller]`, `catch_unwind` FFI/worker firewalls (`panic = "unwind"` vs. `"abort"`), and `#[diagnostic::on_unimplemented]` / `do_not_recommend` (`1.85`) | `core-error-chains-library-vs-app-and-control-flow.md`, `unwind-boundaries-track-caller-and-diagnostic-attributes.md` |
| [`rust-collections-iterators-and-slices`](./skills/rust-collections-iterators-and-slices/SKILL.md) | Container selection (`Vec`, `VecDeque`, `BTreeMap`, `HashMap`), `Borrow<Q>` zero-alloc `HashMap` lookup, `entry()` API, `try_reserve` OOM resistance, `[T]::as_chunks` (`1.88`) & pattern matching, `size_hint` pre-sizing, `Iterator::try_fold`, `collect::<Result<Vec<_>, _>>()`, and custom `FusedIterator` adapters | `container-selection-presizing-slices-and-hashmap-lookup.md`, `zero-cost-iterators-try-fold-and-custom-adapters.md` |
| [`rust-strings-formatting-io-and-fs`](./skills/rust-strings-formatting-io-and-fs/SKILL.md) | `String`/`&str` vs. `OsString`/`Path` vs. `CStr`/`&[u8]`, panic-free UTF-8 slicing (`floor_char_boundary`/`ceil_char_boundary` `1.91`, `trim_prefix` `1.100`), `const fmt::from_fn` (`1.95`), `BufReader`/`BufWriter` explicit `.flush()?`, `Path::Component::Normal` traversal firewalls, atomic temp-file + `sync_all` + `rename`, `Instant` vs. `SystemTime`, and deadlock-free `Command` pipes | `string-types-utf8-boundaries-and-zero-alloc-formatting.md`, `buffered-io-safe-filesystem-paths-clocks-and-process.md` |
| [`rust-concurrency-atomics-and-async-core`](./skills/rust-concurrency-atomics-and-async-core/SKILL.md) | `std::thread::scope` zero-`Arc` borrowing, `Send`/`Sync` auto-trait laws, `Mutex` poisoning vs. `RwLock`, `Condvar` predicate loops, bounded `mpsc::sync_channel`, C11 atomic `Acquire`/`Release` ordering, 64/128-byte `CachePadded<T>` false-sharing isolation, `Future`/`Waker` state machines, `await_holding_lock` elimination, and `tokio::select!` permit-reservation cancel safety | `scoped-threads-sync-primitives-atomics-and-cache-lines.md`, `async-futures-wakers-lock-across-await-and-cancel-safety.md` |

### Tier 3 — Metaprogramming, `unsafe` / FFI, Low-Level Performance, Cargo & Embedded

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`rust-macros-const-eval-and-metaprogramming`](./skills/rust-macros-const-eval-and-metaprogramming/SKILL.md) | `macro_rules!` hygiene (`$crate::`, fully qualified `$crate::core::result::Result::Ok`), incremental TT munchers & trailing-comma repetition, `proc-macro2`/`syn`/`quote` span-preserving `compile_error!` (`parse_macro_input!`), `const fn` & `const { ... }` inline compile-time assertions, and zero-startup `.rodata` lookup tables | `declarative-macros-hygiene-and-proc-macro-spans.md`, `const-fn-inline-const-blocks-and-rodata-luts.md` |
| [`rust-unsafe-soundness-memory-and-ffi`](./skills/rust-unsafe-soundness-memory-and-ffi/SKILL.md) | Safe encapsulation boundaries, single-op `unsafe` blocks with `// SAFETY:`, Strict Provenance (`addr`/`with_addr`/`.cast()`), `&raw const`/`&raw mut` on packed & union (`1.92`) fields, `MaybeUninit<T>` partial-init `DropGuard` (`1.100`) rollbacks, `#[repr(C)]`/`#[repr(transparent)]`, C-ABI null/discriminant/unwind firewalls, `cxx` C++ bridge rules, and `#[unsafe(naked)]` `naked_asm!` (`1.88`) | `strict-provenance-raw-borrows-maybeuninit-and-repr.md`, `c-abi-firewalls-cxx-cpp-interop-and-inline-asm.md` |
| [`rust-performance-allocators-and-simd`](./skills/rust-performance-allocators-and-simd/SKILL.md) | Stabilized `std::alloc::Allocator` (`1.100`: `Box::new_in`, `Vec::with_capacity_in`, `&Arena` shared allocator, `Layout::dangling_ptr` `1.95`), hot/cold AoS → SoA cache layout & small-enum `size_of` asserts, `#[cold]` + `select_unpredictable` (`1.88`), bounds-check-free `as_chunks` autovectorization, safe `#[target_feature]` (`1.86`) runtime SIMD dispatch, and LTO / `codegen-units = 1` / sample PGO (`1.100`) | `allocator-api-arenas-soa-layout-and-branch-hints.md`, `autovectorization-safe-target-feature-simd-and-pgo-lto.md` |
| [`rust-cargo-workspaces-features-and-targets`](./skills/rust-cargo-workspaces-features-and-targets/SKILL.md) | Edition 2024 Resolver v3 (`resolver = "3"` MSRV-aware), `[workspace.dependencies]` + `1.99` `default-features = false` overrides, `[workspace.lints]` + `unused_dependencies` (`1.100`), strictly additive `dep:` features, `CARGO_BUILD_WARNINGS=deny` (`1.97`), SemVer governance, hermetic `OUT_DIR`-only `build.rs` (`CARGO_CFG_TARGET_*` cross-compile rules), and `[profile.release]` tuning | `workspace-manifests-resolver-v3-features-and-lints.md`, `build-rs-hermeticity-profiles-and-cross-targets.md` |
| [`rust-no-std-and-embedded`](./skills/rust-no-std-and-embedded/SKILL.md) | Layered `#![no_std]` (`core`-only vs. `alloc` + `#[global_allocator]` + `#[panic_handler]`), `read_volatile`/`write_volatile` MMIO (never `&mut RegBlock`!), typestate Write-1-to-Clear (`W1C`) status registers preventing silent IRQ loss, zero-cost typestate GPIO/peripheral HALs, `critical-section` & lock-free ISR `SpscRing`, and `sat-rs` flight-software FDIR & pre-allocated telemetry pools | `no-std-volatile-mmio-w1c-and-typestate-hal.md`, `isr-spsc-rings-and-sat-rs-flight-fdir-architecture.md` |

### Tier 4 — Documentation, Verification & Code Review Quality Gates

| Skill | Focus & Key Coverage | Reference Guides & Scripts |
| :--- | :--- | :--- |
| [`rust-documentation-rustdoc-and-explanation`](./skills/rust-documentation-rustdoc-and-explanation/SKILL.md) | **First-class human-first code explanation & `rustdoc` standard:** `//!` module architecture stories, `///` summary + `# Errors`/`# Panics`/`# Safety`/`# Cancel Safety`/`# Examples`, verified intra-doc links (`[`Type::method`]`), `doc(cfg)`/`doc(inline)`/`invalid_markdown_table` (`1.100`), fast Edition 2024 merged doctests & `compile_fail,E0xxx` proofs, and `// INVARIANT:`/`// WHY:`/`// SAFETY:` comments + PR walkthrough maps | `rustdoc-contracts-links-and-attributes.md`, `edition-2024-doctests-and-compile-fail-proofs.md`, `decision-comments-and-zero-dread-explanations.md` |
| [`rust-verification-clippy-miri-and-sanitizers`](./skills/rust-verification-clippy-miri-and-sanitizers/SKILL.md) | 5-layer verification pipeline + executable `scripts/verify_rust.sh`: production `[workspace.lints]` + `clippy.toml` (`allow-unwrap-in-tests`, `disallowed-methods`), `#[expect(lint, reason = "...")]` governance, `const` compile-time UB/value oracles, `#[cfg(doctest)]` negative `compile_fail,E0xxx` proofs, Miri Stacked + Tree Borrows + Strict Provenance + `s390x` big-endian cross-testing, FFI `ASan`/`TSan`, `loom`, and `-C instrument-coverage` | `scripts/verify_rust.sh`, `compiler-clippy-toml-and-negative-doctest-gates.md`, `miri-tree-borrows-sanitizers-loom-and-coverage.md` |
| [`rust-code-review`](./skills/rust-code-review/SKILL.md) | Read-only pre-Cargo triage for untrusted PRs (`build.rs`, `proc-macro`, `.cargo/config.toml`), 6-category Rust 2024 review rubric (`unsafe`/FFI, panic DoS/numeric casts, async `select!` cancel-loss & lock-across-`.await`, TOCTOU/crypto/secret leaks, Zero-Dread doc readability, Cargo/SemVer), and 4-column symbolic pointer/borrow/`.await` trace tables | `rust-review-checklist-and-grep-triage.md`, `unsafe-and-async-audit-trace.md` |

### Tier 5 — Security Hardening, Software Architecture, CQRS & HTTP Services

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`rust-secure-coding-supply-chain-and-hardening`](./skills/rust-secure-coding-supply-chain-and-hardening/SKILL.md) | `rustc` exploit mitigations (`overflow-checks = true` in release, `--remap-path-scope` `1.95+`, PIE/RELRO/CFI/PAC+BTI), `deny.toml` (`unsound = "all"`, banning `openssl-sys`/`serde_yml`/`bincode`), OIDC `--no-verify` isolated publishing + `cargo-auditable`/CycloneDX SBOMs, round-trip `cargo-fuzz` oracles, volatile secret zeroization (`secrecy`/`zeroize`), constant-time MACs, unbiased rejection sampling, `rustls >= 0.23.45` (`RFC 8996`), SSRF IPv4-mapped-IPv6 DNS firewall, `cap-std` TOCTOU defense, and log-injection scrubbing | `binary-mitigations-supply-chain-and-cargo-deny.md`, `secrets-zeroize-constant-time-and-rustls-tls.md`, `owasp-service-bounds-toctou-ssrf-and-deserialization.md` |
| [`rust-design-patterns-and-ddd-architecture`](./skills/rust-design-patterns-and-ddd-architecture/SKILL.md) | GoF OOP → idiomatic Rust 2024 translation (banning `Deref` polymorphism & `Rc<RefCell<T>>` graphs), `&mut Self` vs. Typestate builders, zero-clone `mem::take`/`mem::replace` owned-enum transitions, consumed-arg `Rejected<T>` recovery, zero-`Box` on-stack `&mut dyn Trait`, AST `Fold`, and pure Edition 2024 Hexagonal / DDD (`Value Objects`, `Aggregate Roots`, and GAT + RPITIT transactional `UnitOfWork` with zero `sqlx` leakage) | `idiomatic-rust-patterns-builders-visitors-and-antipatterns.md`, `hexagonal-ddd-value-objects-aggregates-and-unit-of-work.md` |
| [`rust-cqrs-and-event-driven-systems`](./skills/rust-cqrs-and-event-driven-systems/SKILL.md) | `cqrs-es` architecture: fallible `handle(&self, cmd) -> Result<Vec<Event>, Error>` vs. infallible `apply(&mut self, event)`, minor-unit integer ledgers (zero `f64`!), `Given-When-Then` pure aggregate test harness, `(aggregate_type, aggregate_id, sequence)` optimistic locking, `EventEnvelope` metadata & idempotent `ReadView` projections, `EventUpcaster` schema evolution, Transactional Outbox (`FOR UPDATE SKIP LOCKED`), Kafka (`rdkafka`) vs. RabbitMQ (`lapin`) vs. Redis Streams, poison-message DLQs, `CircuitBreaker`, and full-jitter exponential backoff | `cqrs-aggregates-event-sourcing-and-upcasters.md`, `transactional-outbox-brokers-dlq-and-resilience.md` |
| [`rust-axum-http-services-and-sqlx`](./skills/rust-axum-http-services-and-sqlx/SKILL.md) | IETF RFC 9110 HTTP Semantics (`201` + `Location`, `401` + `WWW-Authenticate`, `409` vs. `422`, strong `ETag`/`If-Match` → `412` lost-update guard, `429`/`503` + `Retry-After`) with redacted `500` envelopes, `axum 0.8` `{id}`/`{*path}` route syntax & body-last extractor law, `FromRef` `AppState`, `tower::ServiceBuilder` + dual `SIGINT`/`SIGTERM` graceful shutdown, `sqlx 0.8` `VerifyFull` pool tuning & `.sqlx/` offline CI (`SQLX_OFFLINE=true`), `on_constraint` mapping, transactional `Idempotency-Key` replay/mismatch detection, `spawn_blocking_with_tracing`, and `#[sqlx::test]` | `rfc9110-axum08-routing-extractors-and-errors.md`, `sqlx-offline-constraints-idempotency-and-testing.md` |

### Tier 6 — Identity, Authentication, Cryptographic Tokens & Authorization

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`rust-authn-sessions-passkeys-and-oauth2`](./skills/rust-authn-sessions-passkeys-and-oauth2/SKILL.md) | OWASP Argon2id (`>= 19 MiB`, `t >= 2`) PHC hashing on `spawn_blocking` (`'static` owned `SecretString`) with dummy-PHC user-enumeration timing defense & transparent cost-upgrade detection, RFC 7617 UTF-8 `Basic` parsing, `tower-sessions` + `axum-login` (`cycle_id` fixation defense, `session_auth_hash` instant revocation, `__Host-` cookies), `webauthn-rs` single-use `GETDEL` Passkey ceremonies + ACID signature-counter updates, and IETF RFC 9700 (OAuth 2.0 Security BCP 240) + RFC 8252 (mandatory PKCE `S256` & downgrade guard, exact/loopback `redirect_uri`, `iss` mix-up defense, refresh-token family replay revocation, banning Implicit & ROPC) | `argon2id-sessions-axum-login-and-passkeys.md`, `oauth2-rfc9700-pkce-redirect-and-refresh-rotation.md` |
| [`rust-tokens-paseto-biscuit-jwt-and-authz`](./skills/rust-tokens-paseto-biscuit-jwt-and-authz/SKILL.md) | First-party `PASETO v4` (`rusty_paseto` `v4.local` / `v4.public`, `Footer`, `ImplicitAssertion` tenant AAD) eliminating JOSE `alg` attacks, Eclipse `Biscuit` (`biscuit-auth`) offline public-key Datalog capability attenuation, hardened OIDC `JWT` (`jsonwebtoken >= 10.3.0`, pinned `Algorithm::EdDSA`, mandatory `exp`/`iss`/`aud`/`sub` per `RFC 9700 §2.3`, `401` + `WWW-Authenticate: Bearer`), and multi-tenant `casbin-rs` `PERM` (`RBAC with domains` + `deny-override` + Separation-of-Duties ABAC + lock-free snapshot sharing) | `paseto-v4-biscuit-attenuation-and-hardened-jwt.md`, `casbin-perm-rbac-abac-and-tenant-isolation.md` |

### Tier 7 — Scientific / Numerical HPC & Formal Verification with Lean 4

| Skill | Focus & Key Coverage | Reference Guides |
| :--- | :--- | :--- |
| [`rust-numerical-and-scientific-computing`](./skills/rust-numerical-and-scientific-computing/SKILL.md) | Rust's strict IEEE-754 `as-if` determinism, 4-way multi-accumulator ILP + single-rounding FMA (`mul_add`), Neumaier compensated summation, cancellation-free Laplacian stencil reformulation, UB-free branchless subnormal flushing (never touching x86 `MXCSR` `FTZ`/`DAZ`!), zero-alloc ping-pong double buffering, `nalgebra` vs. `ndarray` (`s![]`, `multi_slice_mut`, `azip!`) vs. `faer`, L1d/L2 spatial tiling, granularity-gated `rayon` (`par_chunks` + sequential cutoff), combined `atol + rtol` float checks, and FAIR scientific libraries (`pyo3` + `maturin`) | `ieee754-ilp-fma-subnormals-and-stencils.md`, `ndarray-cache-blocking-rayon-and-fair-pyo3.md` |
| [`rust-formal-verification-with-lean4`](./skills/rust-formal-verification-with-lean4/SKILL.md) | 3-way Rust ↔ Lean 4 architecture matrix: (1) `Charon + Aeneas` (`LLBC -> Result α`) & `Hax` (`THIR -> RustM`) extracting safe monomorphic Rust crypto (`Plonky3` ↔ `ArkLib`/`CompPoly`) and `h5i`/DDD web kernels (`transition_total` & tenant non-interference); (2) `leanfran` (`Lean.IR -> .rs` zero-Lean-runtime codegen & `#[leanfran::model]` + `proptest` + `LEANFRAN_REQUIRE=proved`); (3) `@[export]` + `lean-sys` C FFI hardened against `@&` borrowed vs. owned refcount leaks and `!Send` races (`lean_mark_mt` + `lean_initialize_thread`), plus neurosymbolic AI-prover (`Aleph`, `Aristotle`) + `#print axioms` workflows | `charon-aeneas-hax-kernels-and-ai-provers.md`, `leanfran-codegen-and-lean4-c-ffi-safety.md` |

---

## Workflow & Vertical-Slice Skill Activation Map

| Engineering Workflow / Vertical Slice | Primary Skills to Activate |
| :--- | :--- |
| **1. Production REST API + PostgreSQL + AuthN/AuthZ Vertical Slice** | `rust-design-patterns-and-ddd-architecture`, `rust-axum-http-services-and-sqlx`, `rust-authn-sessions-passkeys-and-oauth2`, `rust-tokens-paseto-biscuit-jwt-and-authz`, `rust-secure-coding-supply-chain-and-hardening` |
| **2. Event-Sourced Ledger & Resilient Broker Pipeline (`Kafka` / `RabbitMQ`)** | `rust-cqrs-and-event-driven-systems`, `rust-concurrency-atomics-and-async-core`, `rust-axum-http-services-and-sqlx`, `rust-error-handling-panics-and-diagnostics` |
| **3. Bare-Metal / Flight-Software `#![no_std]` Driver & Telemetry Loop** | `rust-no-std-and-embedded`, `rust-unsafe-soundness-memory-and-ffi`, `rust-macros-const-eval-and-metaprogramming`, `rust-verification-clippy-miri-and-sanitizers` |
| **4. High-Performance Numerical / Scientific Library (`Rust` + `PyO3`/`Python`)** | `rust-numerical-and-scientific-computing`, `rust-performance-allocators-and-simd`, `rust-cargo-workspaces-features-and-targets`, `rust-documentation-rustdoc-and-explanation` |
| **5. Formally Verified Cryptographic or Multi-Tenant Domain Kernel (`Lean 4`)** | `rust-formal-verification-with-lean4`, `rust-design-patterns-and-ddd-architecture`, `rust-types-patterns-and-control-flow`, `rust-verification-clippy-miri-and-sanitizers` |
| **6. Pre-Merge Security Audit, Documentation Polish & CI Verification Gate** | `rust-code-review`, `rust-documentation-rustdoc-and-explanation`, `rust-verification-clippy-miri-and-sanitizers`, `rust-secure-coding-supply-chain-and-hardening` |

---

## Installation & Multi-Layer Verification Runner

### Project-Scoped Installation
Copy the desired skills (or the entire library) into your Rust workspace's `.agents/skills/` directory:

```sh
mkdir -p /path/to/your-rust-workspace/.agents/skills
cp -R skills/rust-* /path/to/your-rust-workspace/.agents/skills/
```

### Machine-Global Installation (Available Across All Workspaces)
Symlink into your global agent skills directory:

```sh
mkdir -p ~/.gemini/config/skills
ln -sfn "$(pwd)"/skills/rust-* ~/.gemini/config/skills/
```

### Running the 5-Layer Rust 2024 Verification Gate
Invoke [`verify_rust.sh`](./skills/rust-verification-clippy-miri-and-sanitizers/scripts/verify_rust.sh) against any `Cargo.toml` workspace (pass `--miri` when `+nightly` Miri is installed to run Stacked Borrows, Tree Borrows, and Strict Provenance checks):

```sh
./skills/rust-verification-clippy-miri-and-sanitizers/scripts/verify_rust.sh --manifest-path Cargo.toml
# With nightly Miri Stacked + Tree Borrows + Strict Provenance:
./skills/rust-verification-clippy-miri-and-sanitizers/scripts/verify_rust.sh --miri --manifest-path Cargo.toml
```

---

## Primary Sources & Attribution

Guidance across this collection is distilled and empirically verified against:
- **Official `rust-lang/rust` (`1.100.1` Baseline)** — *The Rust Reference*, *The Rust Edition Guide (Rust 2024)*, *The Rustonomicon*, *The `rustdoc` Book*, *The `rustc` Book (Exploit Mitigations & Lints)*, *The Rust Style Guide*, *Clippy*, *Miri* (Stacked & Tree Borrows), and `library/core` / `alloc` / `std`
- **Rust API & Idiom References** — *Rust API Guidelines (`RFC 430`)*, *Comprehensive Rust* (Google Android / Chromium / Bare-Metal), *Rust Design Patterns* (`rust-unofficial/patterns`), *Effective Rust* (David Drysdale), *Rust for C++ Developers* (Mustafa Kemal길 / Systems Bridge), and *Design Patterns and Best Practices in Rust* (Willianuga)
- **IETF Standards Track & Best Current Practice RFCs** — **RFC 9110** (*HTTP Semantics, STD 97*), **RFC 9700** (*Best Current Practice for OAuth 2.0 Security, BCP 240, Jan 2025*), **RFC 8996** (*Deprecating TLS 1.0 and TLS 1.1, BCP 195*), **RFC 8252** (*OAuth 2.0 for Native Apps*), **RFC 7617** (*The 'Basic' HTTP Authentication Scheme*), and **RFC 6749**
- **Security, Architecture & Web Service Engineering** — *Awesome Rust Security Guide* (`2026`), OWASP *Cheat Sheet Series*, Luca Palmieri (*Zero To Production In Rust* & *Password Auth in Rust, From Scratch*), `Rust-DDD-kickstart`, `cqrs-es` (`doc.rust-cqrs.org`), *Multi-Model Databases with Rust Ch. 26*, `axum-quickstart` (`axum 0.8`), `realworld-axum-sqlx`, `tower-sessions`, `axum-login`, `webauthn-rs`, `rusty_paseto`, `paseto-auth`, Eclipse `biscuit-rust`, and Apache `casbin-rs`
- **Embedded, Scientific HPC & Lean 4 Formal Verification** — *Investigation of the Rust Programming Language for Flight Software* & `sat-rs`, Hadrien Grasland (*Numerical Computing with Rust on CPU*), Carl M. Kadie (*Nine Rules for Scientific Libraries in Rust*), Veytsman et al. (*Rewrite it in Rust: A Computational Physics Case Study*, `arXiv:2410.19146`), Alastair Droop (*FAIR Reproducible Research in Rust*), Klaus, Conejero & Tolmach (*A Rust-to-Lean Verification Pipeline with AI Provers*, Runtime Verification / Verified zkEVM, `arXiv:2605.30106v2`), Conao3 (*Three Ways to Combine Lean 4 and Rust* / `leanfran`), `circuit-lean-rust-ffi`, and Hideaki Takahashi (*Proving Rust Web Application Correctness with Lean 4* / `h5i-app`)

## License

Released under the [Apache License, Version 2.0](./LICENSE).
