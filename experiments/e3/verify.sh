#!/bin/bash
# E3 mismatch verifier: rejects a replaced WASM or MIR against the manifest.
set -euo pipefail
OUT="${1:-/tmp/e3-out}"
MANIFEST="${2:-$OUT/manifest.json}"
[ -f "$MANIFEST" ] || { echo "missing manifest $MANIFEST" >&2; exit 2; }
WASM_SHA=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["wasm"]["sha256"])' "$MANIFEST")
MIR_SHA=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["mir"]["sha256"])' "$MANIFEST")
WASM="$OUT/vialcheck_e3.wasm"
MIR="$OUT/vialcheck_e3.mir"
fail=0
[ -f "$WASM" ] || { echo "FAIL: missing wasm $WASM"; fail=1; }
[ -f "$MIR" ] || { echo "FAIL: missing mir $MIR"; fail=1; }
if [ "$fail" -eq 0 ]; then
  ACT_WASM=$(sha256sum "$WASM" | cut -d' ' -f1)
  ACT_MIR=$(sha256sum "$MIR" | cut -d' ' -f1)
  if [ "$ACT_WASM" != "$WASM_SHA" ]; then echo "FAIL: wasm digest mismatch (expected $WASM_SHA, got $ACT_WASM)"; fail=1; else echo "OK: wasm digest matches"; fi
  if [ "$ACT_MIR" != "$MIR_SHA" ]; then echo "FAIL: mir digest mismatch (expected $MIR_SHA, got $ACT_MIR)"; fail=1; else echo "OK: mir digest matches"; fi
fi
exit $fail
