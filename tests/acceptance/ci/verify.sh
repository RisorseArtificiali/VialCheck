#!/bin/sh
# Public acceptance entry point for issue #8.
# Takes inputs from the clean checkout and documented prerequisites.
# Uses an isolated output directory. Returns zero only when every expected
# result, including each negative control, matches.
set -eu
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"

OUT_DIR="${1:-$(mktemp -d)}"
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
echo "verify: output dir $OUT_DIR"

# Prerequisites
command -v blood >/dev/null || { echo "verify: blood not found" >&2; exit 1; }
command -v wasm-tools >/dev/null || { echo "verify: wasm-tools not found" >&2; exit 1; }

# Build
sh build.sh build >"$OUT_DIR/build.log" 2>&1
BIN="$ROOT/build/vialcheck"
[ -x "$BIN" ] || { echo "verify: build/vialcheck missing" >&2; exit 1; }

# Smoke: valid module passes, truncated rejected
"$BIN" validate wasm tests/acceptance/foundation/empty.wasm >"$OUT_DIR/smoke-valid.json"
if "$BIN" validate wasm tests/acceptance/foundation/truncated.wasm >"$OUT_DIR/smoke-truncated.json" 2>&1; then
  echo "verify: truncated module unexpectedly passed" >&2; exit 1
fi

# README example check
bash tools/ci/check-readme.sh >"$OUT_DIR/readme.log" 2>&1

# Schema check
bash tools/ci/check-schema.sh >"$OUT_DIR/schema.log" 2>&1

# Negative controls
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cp -r . "$TMP/repo"
sed -i.bak 's|vialcheck validate wasm tests/acceptance/foundation/empty.wasm|vialcheck validate wasm tests/acceptance/foundation/does-not-exist.wasm|' "$TMP/repo/README.md"
if (cd "$TMP/repo" && bash tools/ci/check-readme.sh) >"$OUT_DIR/readme-negative.log" 2>&1; then
  echo "verify: README negative control unexpectedly passed" >&2; exit 1
fi

STUB="$TMP/stub-vialcheck"
cat > "$STUB" <<'STUB'
#!/bin/sh
echo '{"schema_version":1,"input_kind":"wasm","ok":true}'
STUB
chmod +x "$STUB"
set +e
OUT="$(VIALCHECK_BIN="$STUB" bash tools/ci/check-schema.sh 2>&1)"
RC=$?
set -e
if [ "$RC" -eq 0 ]; then
  echo "verify: schema negative control unexpectedly passed" >&2; exit 1
fi
echo "$OUT" | grep -q 'check-schema: invalid envelope' || { echo "verify: schema negative control failed with wrong message" >&2; exit 1; }

# Record architecture and versions
{
  echo "arch=$(uname -m)"
  echo "os=$(uname -s)"
  echo "blood=$(blood --version 2>&1 | head -1)"
  echo "wasm-tools=$(wasm-tools --version 2>&1 | head -1)"
} >"$OUT_DIR/versions.txt"

echo "verify: PASS"
cat "$OUT_DIR/versions.txt"
