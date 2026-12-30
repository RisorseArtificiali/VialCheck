#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
JARS="${JARS:?JARS required}"
RUST_SYSROOT="${RUST_SYSROOT:-}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export RUST_SYSROOT
bash "$ROOT/experiments/e3/capture.sh" "$TMP"
bash "$ROOT/experiments/e3/manifest.sh" "$TMP"
bash "$ROOT/experiments/e3/verify.sh" "$TMP"
WASM="$TMP/vialcheck_e3.wasm"
for args in "10 3 1" "10 11 0"; do
  set -- $args
  a="$1"; b="$2"; c="$3"
  out="$(wasmtime run --invoke vialcheck_budget_ok "$WASM" "$a" "$b")"
  [[ "$out" == "$c" ]]
  out="$(java -cp "$JARS/runtime-1.3.1.jar:$JARS/wasm-1.3.1.jar" "$ROOT/tests/acceptance/e3/EndiveBudget.java" "$WASM" "$a" "$b")"
  [[ "$out" == "$c" ]]
done
printf '(module)\n' > "$TMP/substitute.wat"
wasm-tools parse "$TMP/substitute.wat" -o "$WASM"
if bash "$ROOT/experiments/e3/verify.sh" "$TMP"; then
  echo "verify.sh unexpectedly passed" >&2
  exit 1
fi
echo 'PASS E3'
