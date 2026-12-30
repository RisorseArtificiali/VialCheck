#!/bin/sh
# README-example check: verifies the README's documented command actually works.
# Fails (nonzero) when the README example is broken.
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

# Extract the single fenced sh block containing "vialcheck validate wasm".
BLOCK="$(python3 - "$ROOT/README.md" <<'PY'
import re, sys
text = open(sys.argv[1], encoding='utf-8').read()
m = re.search(r'^## Example\s*$(.*?)(?=^## |\Z)', text, re.MULTILINE | re.DOTALL)
body = m.group(1) if m else ''
blocks = re.findall(r'```sh\n(.*?)```', body, re.DOTALL)
matches = [b for b in blocks if 'vialcheck validate wasm' in b]
if len(matches) != 1:
    if not matches:
        print('check-readme: no fenced sh block containing "vialcheck validate wasm" found in README.md', file=sys.stderr)
    else:
        print('check-readme: ambiguous: %d fenced sh blocks contain "vialcheck validate wasm"' % len(matches), file=sys.stderr)
    sys.exit(2)
sys.stdout.write(matches[0])
PY
)" || {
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
