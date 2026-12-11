# Three-Tier Arenas, `bytemuck` POD Materialization & 64-Byte `MatrixSoAView`

Distilled from the **Universal Mathematical Planning System Rust 2024 Specification (§§10.1–10.3)**—showing how to enforce deterministic zero-heap-allocation hot paths and compile-time lifetime isolation in `#![forbid(unsafe_code)]` Rust 2024.

## 1. Three-Tier Arena Lifetime Hierarchy

| Arena Tier | Lifetime | Owns | Reclamation | Compile-Time Guarantee |
| :--- | :--- | :--- | :--- | :--- |
| **`PermArena`** | `'plan` | Fitted model parameters, `faer` QR/Cholesky factors, `gauss-quad` nodes/weights, 64-bit Sobol direction tables, `FlatMap` registries, `PlanRevisionSnapshot<'plan>` | Dropped when `Plan` drops | Outlives `'epoch` and `'scratch`; committed state cannot borrow transient buffers |
| **`EpochArena`** | `'epoch` | Per-request RQMC/MCMC scenario matrices, candidate evaluation SoA buffers, quantile-sorting workspaces | `reset(&mut self)` in $O(1)$ between MPC steps | `&mut self` proves **zero live `'epoch` slices** exist at reset time |
| **`ScratchArena<'_>`** + `faer::dyn_stack::MemStack` | `'scratch` | Nested solver workspaces (L-BFGS-B compact history, dual Brent brackets, `faer::qr_in_place` Householder factors, $L_2$ projection breakpoints) | `scratch.reborrow()` scope exit in $O(1)$ | Shortened lifetime prevents escaping references; zero `Drop` overhead |

**Key Rust vs. C++23 Advantage:** Where C++23 required `std::start_lifetime_as_array` (`P2590`) and manual `[[assume(...)]]` disjoint-buffer contracts, Rust uses `bytemuck::{Pod, Zeroable}` for UB-free slice materialization and `&mut [f64]` exclusivity for automatic LLVM `noalias` metadata.

---

## 2. `#![forbid(unsafe_code)]` Core Substrate (`PlanResult`, `ScratchArena`, `MatrixSoAView`, `FlatMap`)

```rust
//! Zero-allocation, `#![forbid(unsafe_code)]` Rust 2024 numerical substrate:
//! - Strict RFC 3514 binary64 (`Real = f64`) and 64-byte SIMD alignment constants
//! - Panic-free `PlanError` / `PlanResult<T>` error propagation
//! - Reborrowable `ScratchArena<'a>` backed by `AlignedChunk` and `bytemuck`
//! - 64-byte padded `MatrixSoAView` / `MatrixSoAViewMut` bridging `faer` and `pulp`
//! - Arena-backed sorted `FlatMap<'a, K, V>` with zero node heap allocations
#![forbid(unsafe_code)]

use bytemuck::{Pod, Zeroable};
use faer::{MatMut, MatRef};

/// Strict IEEE 754 binary64 scalar type across all planning and solver kernels.
pub type Real = f64;
const _: () = assert!(core::mem::size_of::<Real>() == 8);

/// 64-byte alignment matching CPU cache lines and 8-wide `f64` AVX-512 vectors.
pub const SIMD_ALIGN: usize = 64;
pub const SIMD_LANES_F64: usize = SIMD_ALIGN / core::mem::size_of::<Real>();

/// 64-byte aligned 8-lane `f64` block backing `PermArena`, `EpochArena`, and `ScratchArena`.
#[repr(C, align(64))]
#[derive(Clone, Copy, Debug, Pod, Zeroable)]
pub struct AlignedChunk(pub [Real; SIMD_LANES_F64]);

/// Exhaustive recoverable error codes—numerical, feasibility, and capacity failures
/// propagate via `PlanResult<T>` without panics or unwinding.
#[repr(u32)]
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PlanErrorCode {
    DimensionMismatch,
    ArenaExhausted,
    NonFiniteInput,
    SingularOrRankDeficientMatrix,
    HardConstraintViolation,
    InsufficientAlternativesForComparison,
    InfeasibleBudget,
    DualBracketFailure,
    NonConcaveDualityGap,
    LineSearchFailed,
    MaxIterationsReached,
    CyclicDependencyGraph,
    UnverifiedSimulationDiagnostics,
}

/// Structured, zero-allocation diagnostic payload (`Copy`, `'static` context string).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct PlanError {
    pub code: PlanErrorCode,
    pub context: &'static str,
    pub diagnostic_value: Real,
}

impl PlanError {
    #[inline]
    #[must_use]
    pub const fn new(code: PlanErrorCode, context: &'static str, diagnostic_value: Real) -> Self {
        Self { code, context, diagnostic_value }
    }
}

pub type PlanResult<T> = core::result::Result<T, PlanError>;

/// Reborrowable bump workspace: `scratch.reborrow()` lends a shortened-lifetime cursor
/// to a nested solver; returning from the callee restores the caller's cursor in O(1).
pub struct ScratchArena<'a> {
    rem: &'a mut [u8],
}

impl<'a> ScratchArena<'a> {
    #[inline]
    #[must_use]
    pub fn from_aligned_chunks(chunks: &'a mut [AlignedChunk]) -> Self {
        Self { rem: bytemuck::cast_slice_mut(chunks) }
    }

    #[inline]
    #[must_use]
    pub const fn from_bytes(buf: &'a mut [u8]) -> Self {
        Self { rem: buf }
    }

    /// Creates a scoped child workspace for nested calls (e.g., inner L-BFGS-B inside dual Brent).
    // WHY: Reborrowing `&mut *self.rem` locks `self` until the child drops, then leaves
    // `self.rem` at the caller's exact pre-call offset with zero destructors.
    #[inline]
    pub fn reborrow(&mut self) -> ScratchArena<'_> {
        ScratchArena { rem: &mut *self.rem }
    }

    #[inline]
    #[must_use]
    pub const fn remaining_bytes(&self) -> usize {
        self.rem.len()
    }

    /// Splits off an aligned byte slice without `unsafe` pointer arithmetic.
    ///
    /// # Errors
    /// Returns `PlanErrorCode::ArenaExhausted` if `alignment` is not a power of two,
    /// `bytes` overflows `usize`, or remaining capacity is insufficient.
    pub fn allocate_bytes(&mut self, bytes: usize, alignment: usize) -> PlanResult<&'a mut [u8]> {
        if !alignment.is_power_of_two() {
            return Err(PlanError::new(
                PlanErrorCode::ArenaExhausted,
                "Arena alignment must be a power of two",
                alignment as Real,
            ));
        }
        // INVARIANT: On any error path below, `self.rem` is restored to `available` untouched.
        let available = core::mem::take(&mut self.rem);
        let addr = available.as_ptr() as usize;
        let aligned_addr = (addr.wrapping_add(alignment - 1)) & !(alignment - 1);
        let pad = aligned_addr.wrapping_sub(addr);

        let Some(total) = pad.checked_add(bytes) else {
            self.rem = available;
            return Err(PlanError::new(
                PlanErrorCode::ArenaExhausted,
                "ScratchArena byte size overflow",
                bytes as Real,
            ));
        };
        if total > available.len() {
            self.rem = available;
            return Err(PlanError::new(
                PlanErrorCode::ArenaExhausted,
                "ScratchArena capacity exceeded",
                bytes as Real,
            ));
        }

        let (_, aligned_and_rest) = available.split_at_mut(pad);
        let (allocated, rest) = aligned_and_rest.split_at_mut(bytes);
        self.rem = rest;
        Ok(allocated)
    }

    /// Allocates and zero-initializes `count` elements of `T: Pod + Zeroable`.
    ///
    /// # Errors
    /// Returns `PlanErrorCode::ArenaExhausted` on overflow, insufficient space, or alignment failure.
    pub fn allocate<T: Pod + Zeroable>(
        &mut self,
        count: usize,
        alignment: usize,
    ) -> PlanResult<&'a mut [T]> {
        let align = alignment.max(core::mem::align_of::<T>());
        let bytes = count
            .checked_mul(core::mem::size_of::<T>())
            .ok_or_else(|| PlanError::new(PlanErrorCode::ArenaExhausted, "Count overflow", 0.0))?;
        let raw = self.allocate_bytes(bytes, align)?;
        raw.fill(0);
        bytemuck::try_cast_slice_mut(raw).map_err(|_| {
            PlanError::new(
                PlanErrorCode::ArenaExhausted,
                "Aligned Pod slice materialization failed",
                align as Real,
            )
        })
    }
}

/// Rounds `n_options` up to the next 64-byte (`8 * f64`) SIMD row stride.
#[inline]
#[must_use]
pub const fn padded_soa_stride(n_options: usize) -> usize {
    let rem = n_options % SIMD_LANES_F64;
    if rem == 0 { n_options } else { n_options + (SIMD_LANES_F64 - rem) }
}

/// Immutable 64-byte aligned Structure-of-Arrays 2D view: `(j, i) -> data[j * row_stride + i]`.
#[derive(Clone, Copy, Debug)]
pub struct MatrixSoAView<'a> {
    data: &'a [Real],
    n_features: usize,
    n_options: usize,
    row_stride: usize,
}

impl<'a> MatrixSoAView<'a> {
    /// Validates extents and 64-byte row alignment invariants once at view construction.
    ///
    /// # Errors
    /// Returns `PlanErrorCode::DimensionMismatch` if extents overflow, exceed `data.len()`,
    /// or violate 64-byte base/row-stride alignment.
    pub fn new(
        data: &'a [Real],
        n_features: usize,
        n_options: usize,
        row_stride: usize,
    ) -> PlanResult<Self> {
        let required = n_features
            .checked_mul(row_stride)
            .ok_or_else(|| PlanError::new(PlanErrorCode::DimensionMismatch, "SoA overflow", 0.0))?;
        if n_options > row_stride || required > data.len() {
            return Err(PlanError::new(
                PlanErrorCode::DimensionMismatch,
                "MatrixSoAView extents exceed backing slice",
                required as Real,
            ));
        }
        if (data.as_ptr() as usize) % SIMD_ALIGN != 0
            || (n_features > 1 && row_stride % SIMD_LANES_F64 != 0)
        {
            return Err(PlanError::new(
                PlanErrorCode::DimensionMismatch,
                "MatrixSoAView violates 64-byte row alignment invariant",
                row_stride as Real,
            ));
        }
        Ok(Self { data: &data[..required], n_features, n_options, row_stride })
    }

    #[inline]
    #[must_use]
    pub const fn extents(&self) -> (usize, usize) {
        (self.n_features, self.n_options)
    }

    /// Contiguous 64-byte aligned feature row across all `n_options` candidates.
    #[inline]
    #[must_use]
    pub fn feature_row(&self, j: usize) -> &[Real] {
        let start = j * self.row_stride;
        &self.data[start..start + self.n_options]
    }

    /// Zero-copy `faer::MatRef` view over the padded row-major SoA buffer.
    #[inline]
    #[must_use]
    pub fn as_faer_padded(&self) -> MatRef<'a, Real> {
        MatRef::from_row_major_slice(self.data, self.n_features, self.row_stride)
    }
}

/// Mutable 64-byte aligned SoA 2D view with compiler-enforced `noalias`.
#[derive(Debug)]
pub struct MatrixSoAViewMut<'a> {
    data: &'a mut [Real],
    n_features: usize,
    n_options: usize,
    row_stride: usize,
}

impl<'a> MatrixSoAViewMut<'a> {
    pub fn new(
        data: &'a mut [Real],
        n_features: usize,
        n_options: usize,
        row_stride: usize,
    ) -> PlanResult<Self> {
        let required = n_features
            .checked_mul(row_stride)
            .ok_or_else(|| PlanError::new(PlanErrorCode::DimensionMismatch, "SoA overflow", 0.0))?;
        if n_options > row_stride || required > data.len() {
            return Err(PlanError::new(
                PlanErrorCode::DimensionMismatch,
                "MatrixSoAViewMut extents exceed backing slice",
                required as Real,
            ));
        }
        if (data.as_ptr() as usize) % SIMD_ALIGN != 0
            || (n_features > 1 && row_stride % SIMD_LANES_F64 != 0)
        {
            return Err(PlanError::new(
                PlanErrorCode::DimensionMismatch,
                "MatrixSoAViewMut violates 64-byte row alignment invariant",
                row_stride as Real,
            ));
        }
        Ok(Self { data: &mut data[..required], n_features, n_options, row_stride })
    }

    #[inline]
    #[must_use]
    pub fn as_const(&self) -> MatrixSoAView<'_> {
        MatrixSoAView {
            data: self.data,
            n_features: self.n_features,
            n_options: self.n_options,
            row_stride: self.row_stride,
        }
    }

    #[inline]
    #[must_use]
    pub fn feature_row_mut(&mut self, j: usize) -> &mut [Real] {
        let start = j * self.row_stride;
        &mut self.data[start..start + self.n_options]
    }

    #[inline]
    #[must_use]
    pub fn as_faer_padded_mut(&mut self) -> MatMut<'_, Real> {
        MatMut::from_row_major_slice_mut(self.data, self.n_features, self.row_stride)
    }
}

/// Arena-backed sorted associative registry: O(log N) binary search, zero heap nodes.
#[derive(Clone, Copy, Debug)]
pub struct FlatMap<'a, K, V> {
    entries: &'a [(K, V)],
}

impl<'a, K: Ord, V> FlatMap<'a, K, V> {
    #[must_use]
    pub fn from_sorted_slice(entries: &'a mut [(K, V)]) -> Self {
        entries.sort_by(|a, b| a.0.cmp(&b.0));
        Self { entries }
    }

    #[inline]
    #[must_use]
    pub fn get(&self, key: &K) -> Option<&'a V> {
        self.entries
            .binary_search_by(|(k, _)| k.cmp(key))
            .ok()
            .map(|idx| &self.entries[idx].1)
    }
}
```
