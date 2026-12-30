#!/bin/sh
# README-example check: verifies the README's documented command actually works.
# Fails (nonzero) when the README example is broken.
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
# Extract the fenced sh block containing "vialcheck validate wasm".
BLOCK="$(sed -n '/^```sh$/,/^```$/p' README.md | sed '1d;$d' | grep -B1 -A1 'vialcheck validate wasm' | grep -v '^```' | grep -v '^--$' | grep -v '^$' | tail -n 1)"
if [ -z "$BLOCK" ]; then
  echo "check-readme: no runnable sh block found in README" >&2
  exit 1
fi
echo "check-readme: running README block:"
echo "$BLOCK"
BIN="$ROOT/build/vialcheck"
[ -x "$BIN" ] || { echo "check-readme: build/vialcheck missing; run make build first" >&2; exit 1; }
PATH="$ROOT/build:$PATH" sh -c "$BLOCK"
echo "check-readme: README example succeeded"
