# Rust-to-Lean Extraction (`Charon + Aeneas`, `Hax`, `h5i`), Monomorphic Kernels & AI Provers

Distilled from **Klaus, Conejero & Tolmach (`arXiv:2605.30106v2`, Runtime Verification / Verified zkEVM)** and **Takahashi's `h5i-app` Verified Web Kernel Architecture**.

## 1. The Four-Stage Rust → Lean 4 Verification Pipeline

```text
 [Pure Safe Rust Kernel Crate] ──► (1. Extract) Charon (MIR -> LLBC) + Aeneas (LLBC -> Types.lean / Funs.lean)
                                                 OR `cargo hax into lean` (THIR -> RustM)
                               ──► (2. Specify) Pure Mathlib4 / ArkLib / CompPoly or Tenant-Isolation Theorems
                               ──► (3. Prove)   Aeneas (`progress`, `scalar_tac`), Mathlib (`omega`, `ring`, `bv_decide`)
                                                 + AI Provers (`Aleph`, `Aristotle`) closing monadic/bounds sublemmas
                               ──► (4. Kernel)  Lean 4 Kernel type-checks every proof (`#print axioms` == zero `sorryAx`!)
```

### How `Aeneas` (`Result α`) & `Hax` (`RustM α`) Expose Hidden Rust Panics as Proof Obligations

Every Rust integer addition `a + b`, subtraction `a - b`, division `a / b`, or slice index `s[i]` is lowered into a Lean 4 monadic bind over **`Result α`** (`ok v | fail err | div`):
- Proving **`∃ r, transition actor snap cmd = .ok r`** (`transition_total`) mechanically proves **for ALL possible 64-bit inputs** ($2^{64} \times \dots$ states, not just 5 unit tests!) that the Rust function **never panics, never overflows/underflows, never divides by zero, and never indexes out of bounds**!
- Proving **`∀ other ≠ actor.user, memory_of (apply snap write_set) other = memory_of snap other`** mechanically proves **strict multi-tenant / per-user non-interference (zero BOLA/IDOR!)** across every reachable command!

---

## 2. Extraction Limits & The Three Production Workarounds (`arXiv:2605.30106 §7`)

| Rust Construct That Blocks Aeneas / Hax | Production Engineering Workaround |
| :--- | :--- |
| **Trait-generic math (`fn fold<F: TwoAdicField>(...)`)** | **Extract a Monomorphic Model:** Factor the core formula into a concrete `u64`/`u128` kernel function (`fold_step_u64`), verify equivalence to `ArkLib`/`CompPoly` in Lean 4, and delegate from the generic wrapper |
| **Web/DB I/O (`axum::Router`, `sqlx::PgPool`, `rayon`)** | **Hexagonal `h5i` Kernel Split:** `Axum` authenticates `Principal`, `sqlx` loads `Snapshot` inside `BEGIN`, passes pure `(&Principal, &Snapshot, &Command)` to the zero-dep `kernel` crate, and commits `(WriteSet, Reply)` |
| **Unbounded `while` loops** | Aeneas translates `while` into recursive Lean defs requiring termination proofs; prefer bounded `while idx < n` with explicit decreasing measure `n - idx` |
| **Widening `u128` modular casts (`(a as u128 * b as u128) % p`)** | `omega` handles linear `Nat`/`Int` goals only; discharge `p^2 <= u64::MAX` / `u128` nonlinear side conditions with Mathlib's **`nlinarith`** |
| **Isolated `unsafe` SIMD / FFI blocks** | **Layered Verification:** Prove the safe algorithmic core in Aeneas/Hax; verify `unsafe` blocks separately with **`cargo-anneal`** + **Miri** |
| **Lean 4 toolchain version drift** | Pin a single `lean-toolchain` version (e.g., `leanprover/lean4:v4.28.0`) shared across Aeneas, Mathlib4, and your `lakefile.toml` |

---

## 3. Extraction-Ready Pure Rust Verification Kernels (zkVM Arity + Multi-Tenant State Transition)

Both functions below stay strictly inside the **Aeneas / Hax safe, zero-I/O, monomorphic Rust subset**—every arithmetic path is total or explicitly guarded so Lean's `progress` + `scalar_tac` / `omega` (or AI provers like `Aleph`) can prove totality, bounds, and tenant isolation cleanly:

```rust
//! Aeneas / Hax extraction-ready pure Rust kernels: Plonky3 FRI round-arity scheduler
//! and `h5i`-style multi-tenant state transition kernel with overflow and BOLA non-interference guarantees.

/// Computes the FRI folding log-arity for a round (`Plonky3` `compute_log_arity_for_round` kernel).
///
/// Extracted into Lean 4, this satisfies two machine-checked theorems closed by `Aleph` (`arXiv:2605.30106 §4`):
/// 1. `arity_respects_max_bound`: `result <= max_log_arity` for all inputs where `Ok(result)` is returned.
/// 2. `arity_respects_target_distance`: `result <= log_current_height - log_final_height` whenever
///    `log_current_height > log_final_height`.
///
/// # Errors
///
/// Returns `Err("height underflow")` if `log_current_height < log_final_height` or `next > log_current_height`.
///
/// # Examples
///
/// ```
/// # use tier5_lean_verify_demo::compute_log_arity_for_round;
/// assert_eq!(compute_log_arity_for_round(10, Some(7), 2, 4), Ok(3));
/// assert_eq!(compute_log_arity_for_round(10, None, 2, 4), Ok(4));
/// assert!(compute_log_arity_for_round(2, None, 5, 4).is_err());
/// ```
pub const fn compute_log_arity_for_round(
    log_current_height: usize,
    next_input_log_height: Option<usize>,
    log_final_height: usize,
    max_log_arity: usize,
) -> Result<usize, &'static str> {
    let Some(max_fold_to_target) = log_current_height.checked_sub(log_final_height) else {
        return Err("height underflow: current < final");
    };
    let max_fold = match next_input_log_height {
        None => max_fold_to_target,
        Some(next) => {
            let Some(to_next) = log_current_height.checked_sub(next) else {
                return Err("height underflow: current < next_input");
            };
            if to_next < max_fold_to_target {
                to_next
            } else {
                max_fold_to_target
            }
        }
    };
    Ok(if max_fold < max_log_arity {
        max_fold
    } else {
        max_log_arity
    })
}

// --- Verified Web-Application Kernel (`h5i` Pure Transition Pattern) ---

/// Authenticated caller identity passed from `axum` into the pure verification kernel.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct VerifiedPrincipal {
    /// Tenant organization ID.
    pub org_id: u64,
    /// User ID within `org_id`.
    pub user_id: u64,
}

/// Per-user ledger slot inside a tenant [`VaultSnapshot`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct UserVaultSlot {
    /// Owning organization ID.
    pub org_id: u64,
    /// Owning user ID.
    pub user_id: u64,
    /// Non-negative balance in minor units (`u64` enforces `>= 0` by type; kernel guards overflow/underflow!).
    pub balance_units: u64,
}

/// Pure database snapshot loaded at transaction start (zero `sqlx` types -> 100% Aeneas-extractable!).
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct VaultSnapshot {
    /// All active slots in the tenant scope.
    pub slots: Vec<UserVaultSlot>,
}

/// Pure command evaluated by [`transition_vault_kernel`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum VaultCommand {
    /// Credits `amount` to `actor`'s own slot (checked against `u64::MAX` overflow).
    CreditSelf {
        /// Units to credit.
        amount: u64,
    },
    /// Debits `amount` from `actor`'s own slot (checked against underflow below `0`).
    DebitSelf {
        /// Units to debit.
        amount: u64,
    },
}

/// Domain rejection returned cleanly inside `Ok(Err(KernelError))` in Aeneas's `Result` monad (zero panics!).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KernelError {
    /// Credit would overflow `u64::MAX`.
    BalanceOverflow,
    /// Debit exceeds caller's current `balance_units`.
    InsufficientBalance,
}

/// Looks up `(org_id, user_id)` balance inside `slots` using a bounded index loop friendly to Aeneas recursion.
#[must_use]
pub fn lookup_balance(slots: &[UserVaultSlot], org_id: u64, user_id: u64) -> u64 {
    let mut idx = 0;
    while idx < slots.len() {
        if let Some(slot) = slots.get(idx)
            && slot.org_id == org_id
            && slot.user_id == user_id
        {
            return slot.balance_units;
        }
        idx += 1;
    }
    0
}

/// Pure, panic-free state transition kernel ready for `Charon + Aeneas` extraction into Lean 4.
///
/// Key Lean 4 theorems provable over the Aeneas-extracted `transition_vault_kernel`:
/// 1. **Totality (`transition_total`):** Never hits `Result.fail` (zero panics, overflows, or OOB reads for all inputs).
/// 2. **Tenant & User Non-Interference:** Returned `UserVaultSlot` ALWAYS has `(org_id, user_id) == (actor.org_id, actor.user_id)`,
///    so applying the write can NEVER mutate another user's or another organization's balance!
///
/// # Errors
///
/// Returns [`KernelError::BalanceOverflow`] or [`KernelError::InsufficientBalance`].
///
/// # Examples
///
/// ```
/// # use tier5_lean_verify_demo::{
/// #     KernelError, UserVaultSlot, VaultCommand, VaultSnapshot, VerifiedPrincipal, transition_vault_kernel,
/// # };
/// let alice = VerifiedPrincipal { org_id: 1, user_id: 10 };
/// let snap = VaultSnapshot {
///     slots: vec![UserVaultSlot { org_id: 1, user_id: 10, balance_units: 500 }],
/// };
/// let updated = transition_vault_kernel(&alice, &snap, VaultCommand::DebitSelf { amount: 200 })?;
/// assert_eq!(updated, UserVaultSlot { org_id: 1, user_id: 10, balance_units: 300 });
/// assert_eq!(
///     transition_vault_kernel(&alice, &snap, VaultCommand::DebitSelf { amount: 900 }),
///     Err(KernelError::InsufficientBalance),
/// );
/// # Ok::<(), KernelError>(())
/// ```
pub fn transition_vault_kernel(
    actor: &VerifiedPrincipal,
    snap: &VaultSnapshot,
    cmd: VaultCommand,
) -> Result<UserVaultSlot, KernelError> {
    let current = lookup_balance(&snap.slots, actor.org_id, actor.user_id);
    let next_balance = match cmd {
        VaultCommand::CreditSelf { amount } => {
            if current > u64::MAX - amount {
                return Err(KernelError::BalanceOverflow);
            }
            current + amount
        }
        VaultCommand::DebitSelf { amount } => {
            if current < amount {
                return Err(KernelError::InsufficientBalance);
            }
            current - amount
        }
    };
    Ok(UserVaultSlot {
        org_id: actor.org_id,
        user_id: actor.user_id,
        balance_units: next_balance,
    })
}
```
