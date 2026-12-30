#!/bin/sh
set -eu
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
cd "$ROOT"
make setup
make build
make install PREFIX="$OUT/prefix"
BIN="$OUT/prefix/bin/vialcheck"

"$BIN" validate wasm tests/acceptance/foundation/empty.wasm
"$BIN" validate wasm tests/acceptance/foundation/truncated.wasm && { echo "truncated unexpectedly passed" >&2; exit 1; } || true
"$BIN" validate wasm /nonexistent.wasm && { echo "missing input unexpectedly passed" >&2; exit 1; } || true
"$BIN" validate wasm tests/acceptance/foundation/empty.wasm | grep -q '"verdict":"valid"'
"$BIN" validate wasm tests/acceptance/foundation/truncated.wasm | grep -q '"verdict":"invalid"'
echo "foundation acceptance ok"
