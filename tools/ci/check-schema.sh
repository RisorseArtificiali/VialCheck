#!/bin/sh
# Schema check: validates the JSON envelope shape from a real run.
# Fails (nonzero) when the envelope is malformed.
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
BIN="$ROOT/build/vialcheck"
[ -x "$BIN" ] || { echo "check-schema: build/vialcheck missing; run make build first" >&2; exit 1; }
OUT="$("$BIN" validate wasm tests/acceptance/foundation/empty.wasm)"
echo "$OUT"
for key in schema_version input_kind ok verdict available_checks bir_available details; do
  echo "$OUT" | grep -q "\"$key\"" || { echo "check-schema: missing key $key" >&2; exit 1; }
done
echo "$OUT" | grep -q '"ok":true' || { echo "check-schema: ok not true" >&2; exit 1; }
echo "$OUT" | grep -q '"verdict":"valid"' || { echo "check-schema: verdict not valid" >&2; exit 1; }
echo "check-schema: envelope keys present"
