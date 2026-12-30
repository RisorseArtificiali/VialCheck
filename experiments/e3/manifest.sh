#!/bin/bash
# E3 manifest generator: versioned MIR/WASM capture with digests.
set -euo pipefail
OUT="${1:-/tmp/e3-out}"
MANIFEST="${2:-$OUT/manifest.json}"
WASM="$OUT/vialcheck_e3.wasm"
MIR="$OUT/vialcheck_e3.mir"
[ -f "$WASM" ] && [ -f "$MIR" ] || { echo "missing artifacts in $OUT" >&2; exit 2; }
WASM_SHA=$(sha256sum "$WASM" | cut -d' ' -f1)
MIR_SHA=$(sha256sum "$MIR" | cut -d' ' -f1)
RUSTC_VER=$(rustc --version)
TARGET=$(rustc --print target-list 2>/dev/null | grep -x wasm32-unknown-unknown || echo wasm32-unknown-unknown)
cat > "$MANIFEST" <<JSON
{
  "schema": "vialcheck-e3-manifest/v1",
  "toolchain": "$RUSTC_VER",
  "target": "wasm32-unknown-unknown",
  "crate": "vialcheck-e3",
  "crate_type": "cdylib",
  "emit": "mir,link",
  "wasm": {"path": "$WASM", "sha256": "$WASM_SHA", "bytes": $(stat -c%s "$WASM")},
  "mir": {"path": "$MIR", "sha256": "$MIR_SHA", "bytes": $(stat -c%s "$MIR")}
}
JSON
cat "$MANIFEST"
