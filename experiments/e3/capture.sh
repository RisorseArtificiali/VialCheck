#!/bin/bash
# E3 capture: MIR + WASM provenance for the budget export.
# Same-invocation rustc --emit=mir,link; RUST_SYSROOT may be supplied externally.
set -euo pipefail
OUT="${1:-/tmp/e3-out}"
mkdir -p "$OUT"
SYSROOT="${RUST_SYSROOT:-}"
SYSROOT_ARG=()
if [ -n "$SYSROOT" ]; then
  SYSROOT_ARG=(--sysroot "$SYSROOT")
fi
RUSTFLAGS="${RUSTFLAGS:-}" rustc "${SYSROOT_ARG[@]}" --edition=2021 \
  --target wasm32-unknown-unknown --crate-type cdylib --emit=mir,link -O \
  --crate-name vialcheck_e3 experiments/e3/src/lib.rs --out-dir "$OUT"
WASM="$OUT/vialcheck_e3.wasm"
MIR="$OUT/vialcheck_e3.mir"
sha256sum "$WASM" "$MIR" > "$OUT/digests.txt"
cat "$OUT/digests.txt"
