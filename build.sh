#!/bin/sh
set -eu
OUT_DIR="$1"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$OUT_DIR"
OUT_ABS="$(cd "$OUT_DIR" && pwd)/vialcheck"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
cp "$SCRIPT_DIR/src/cli/validate.blood" "$STAGE/validate.blood"
cp "$SCRIPT_DIR/src/toolchains/resolve.blood" "$STAGE/resolve.blood"
cp "$SCRIPT_DIR/src/toolchains/pin.blood" "$STAGE/pin.blood"
cp "$SCRIPT_DIR/src/toolchains/stage.blood" "$STAGE/stage.blood"
cp "$SCRIPT_DIR/src/toolchains/commands.blood" "$STAGE/commands.blood"
cp "$SCRIPT_DIR/src/toolchains/store.blood" "$STAGE/store.blood"
cp "$SCRIPT_DIR/src/toolchains/probe.blood" "$STAGE/probe.blood"
cat > "$STAGE/package.blood" <<'PKG'
Package { name: "vialcheck", entry: "vialcheck.main", ffi: Ffi {} }
PKG
cd "$STAGE"
blood --all-errors build --dev vialcheck.main -o "$OUT_ABS"
echo "built $OUT_ABS"
