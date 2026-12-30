#!/bin/sh
# README-example check: verifies the README's documented command actually works.
# Fails (nonzero) when the README example is broken.
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

# Read the selected example from the checked-out README or a disposable test input.
BLOCK="$(python3 "$ROOT/tools/ci/readme-example.py" "${VIALCHECK_README:-$ROOT/README.md}")" || {
  echo "check-readme: extraction failed" >&2
  exit 1
}

if [ -z "$BLOCK" ]; then
  echo "check-readme: no runnable sh block found in README" >&2
  exit 1
fi

echo "check-readme: running README block:"
echo "$BLOCK"

BIN="$ROOT/build/vialcheck"
[ -x "$BIN" ] || { echo "check-readme: build/vialcheck missing; run make build first" >&2; exit 1; }

# Allow harmless quotes around fixture path; run the whole block as one argument.
PATH="$ROOT/build:$PATH" sh -e -c "$BLOCK"

echo "check-readme: README example succeeded"
