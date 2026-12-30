#!/bin/bash
set -euo pipefail

CAND="${CAND:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() { echo "FAIL: $*" >&2; exit 1; }

[ -d "$CAND" ] || fail "candidate checkout missing: $CAND"
cd "$CAND"

# 1. Clean checkout builds and installs
make setup >/dev/null
make build >/dev/null
make test >/dev/null

DEST="$WORK/dest"
make install DESTDIR="$DEST" >/dev/null
BIN="$DEST/usr/local/bin/vialcheck"
[ -x "$BIN" ] || fail "installed binary missing: $BIN"

# 2. Positive: valid 8-byte empty module
OUT="$("$BIN" validate wasm "$CAND/tests/acceptance/foundation/empty.wasm")"
RC=$?
[ "$RC" -eq 0 ] || fail "valid module exit=$RC: $OUT"
echo "$OUT" | grep -q '"ok":true' || fail "valid module not ok: $OUT"

# 3. Negative: truncated module
OUT="$("$BIN" validate wasm "$CAND/tests/acceptance/foundation/truncated.wasm")" && RC=0 || RC=$?
[ "$RC" -ne 0 ] || fail "truncated module unexpectedly passed: $OUT"
echo "$OUT" | grep -qE '"ok":false|"verdict":"invalid' || fail "truncated module missing diagnostic: $OUT"

# 4. No research paths in installed launcher
strings "$BIN" > "$WORK/strings.txt"
if grep -qE "phase0|phase1|/input|research" "$WORK/strings.txt"; then
  fail "installed binary references research paths"
fi

# 5. Validator-unavailable path (PATH without wasmtime/wasm-tools)
OUT="$(PATH=/usr/bin:/bin "$BIN" validate wasm "$CAND/tests/acceptance/foundation/empty.wasm")" && RC=0 || RC=$?
[ "$RC" -eq 2 ] || fail "validator-unavailable exit=$RC: $OUT"
echo "$OUT" | grep -q '"verdict":"validator_unavailable"' || fail "validator-unavailable verdict wrong: $OUT"

echo "PASS: all checks green"
