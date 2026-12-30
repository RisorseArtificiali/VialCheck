#!/bin/sh
set -eu
OUT_DIR="$1"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT_ABS="$(cd "$(dirname "$OUT_DIR")" 2>/dev/null && pwd)/$(basename "$OUT_DIR")" || OUT_ABS="$OUT_DIR"
mkdir -p "$OUT_ABS"
STAGE="$(mktemp -d)"
cp "$SCRIPT_DIR/src/cli/validate.blood" "$STAGE/validate.blood"
cat > "$STAGE/package.blood" <<'PKG'
Package { name: "vialcheck", entry: "vialcheck.main", ffi: Ffi {} }
PKG
cd "$STAGE"
blood --all-errors build --dev vialcheck.main -o "$OUT_ABS/vialcheck"
echo "built $OUT_ABS/vialcheck"
