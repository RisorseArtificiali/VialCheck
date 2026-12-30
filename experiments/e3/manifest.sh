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
python3 - "$MANIFEST" "$RUSTC_VER" "$TARGET" "$WASM" "$MIR" "$WASM_SHA" "$MIR_SHA" <<'PY'
import json, os, sys
manifest_path, rustc_ver, target, wasm, mir, wasm_sha, mir_sha = sys.argv[1:]
manifest = {
  "schema": "vialcheck-e3-manifest/v1",
  "toolchain": rustc_ver,
  "target": target,
  "crate": "vialcheck-e3",
  "crate_type": "cdylib",
  "emit": "mir,link",
  "wasm": {"path": wasm, "sha256": wasm_sha, "bytes": os.path.getsize(wasm)},
  "mir": {"path": mir, "sha256": mir_sha, "bytes": os.path.getsize(mir)}
}
with open(manifest_path, "w") as f:
    json.dump(manifest, f, indent=2)
    f.write("\n")
PY
cat "$MANIFEST"
