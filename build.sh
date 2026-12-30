#!/bin/sh
set -eu
OUT_DIR="$1"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$OUT_DIR"
OUT_ABS="$(cd "$OUT_DIR" && pwd)/vialcheck"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
for f in "$SCRIPT_DIR"/src/cli/*.blood; do
  cp "$f" "$STAGE/"
done
for f in "$SCRIPT_DIR"/src/core/*.blood; do
  cp "$f" "$STAGE/"
done
for f in "$SCRIPT_DIR"/src/verification/*.blood; do
  cp "$f" "$STAGE/"
done
cp "$SCRIPT_DIR/src/toolchains/resolve.blood" "$STAGE/resolve.blood"
cp "$SCRIPT_DIR/src/toolchains/pin.blood" "$STAGE/pin.blood"
cp "$SCRIPT_DIR/src/toolchains/stage.blood" "$STAGE/stage.blood"
cp "$SCRIPT_DIR/src/toolchains/commands.blood" "$STAGE/commands.blood"
cp "$SCRIPT_DIR/src/toolchains/store.blood" "$STAGE/store.blood"
cp "$SCRIPT_DIR/src/toolchains/probe.blood" "$STAGE/probe.blood"
cp "$SCRIPT_DIR/package.blood" "$STAGE/package.blood"
cp "$SCRIPT_DIR/package.lock" "$STAGE/package.lock"
cd "$STAGE"
blood pkg fetch
blood --all-errors build --dev vialcheck.main -o "$OUT_ABS"
echo "built $OUT_ABS"
