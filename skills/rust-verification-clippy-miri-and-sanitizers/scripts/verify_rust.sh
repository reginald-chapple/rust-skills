#!/usr/bin/env bash
# Multi-layer Rust 2024 verification runner (Layers 1-4 + optional Layer 5 Miri).
set -euo pipefail

RUN_MIRI=0
MANIFEST="Cargo.toml"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --miri)
      RUN_MIRI=1
      shift
      ;;
    --manifest-path|-m)
      MANIFEST="$2"
      shift 2
      ;;
    *)
      echo "usage: $0 [--miri] [--manifest-path <Cargo.toml>]" >&2
      exit 2
      ;;
  esac
done

echo "==> [Layer 1/5] Formatting & Feature-Matrix Check (${MANIFEST})"
cargo fmt --manifest-path "${MANIFEST}" --all -- --check
CARGO_BUILD_WARNINGS=deny cargo check --manifest-path "${MANIFEST}" --workspace --no-default-features
CARGO_BUILD_WARNINGS=deny cargo check --manifest-path "${MANIFEST}" --workspace --all-targets --all-features

echo "==> [Layer 2/5] Strict rustc + Clippy Lint Gate"
CARGO_BUILD_WARNINGS=deny cargo clippy --manifest-path "${MANIFEST}" --workspace --all-targets --all-features -- \
  -D warnings \
  -D unsafe_op_in_unsafe_fn \
  -D mismatched_lifetime_syntaxes \
  -D let_underscore_drop \
  -D clippy::undocumented_unsafe_blocks \
  -D clippy::multiple_unsafe_ops_per_block \
  -D clippy::await_holding_lock

echo "==> [Layer 3/5] Rustdoc Intra-Doc Link Gate & Edition 2024 Doctests"
CARGO_BUILD_WARNINGS=deny RUSTDOCFLAGS="-D warnings" cargo doc \
  --manifest-path "${MANIFEST}" --workspace --no-deps --document-private-items --all-features
CARGO_BUILD_WARNINGS=deny cargo test --manifest-path "${MANIFEST}" --workspace --doc --all-features

echo "==> [Layer 4/5] Debug & Release Unit/Integration Test Parity"
CARGO_BUILD_WARNINGS=deny cargo test --manifest-path "${MANIFEST}" --workspace --all-targets --all-features
CARGO_BUILD_WARNINGS=deny cargo test --manifest-path "${MANIFEST}" --workspace --release --all-features

if [[ "${RUN_MIRI}" -eq 1 ]]; then
  echo "==> [Layer 5/5] Miri Stacked Borrows + Tree Borrows + Strict Provenance"
  MIRIFLAGS="-Zmiri-strict-provenance -Zmiri-symbolic-alignment-check" \
    cargo +nightly miri test --manifest-path "${MANIFEST}" --workspace
  MIRIFLAGS="-Zmiri-tree-borrows -Zmiri-tree-borrows-implicit-writes -Zmiri-many-seeds=0..4" \
    cargo +nightly miri test --manifest-path "${MANIFEST}" --workspace
fi

echo "==> All requested Rust verification layers PASSED."
