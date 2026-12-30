#!/bin/bash
set -euo pipefail

PAIRS_DIR="${PAIRS_DIR:-/pairs}"
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
MAP_LEAN="$ROOT/experiments/e1/map.lean"
BIR_EVAL="${BIR_EVAL:-bir-eval}"

command -v lean >/dev/null || { echo "lean not found"; exit 1; }
command -v wasmtime >/dev/null || { echo "wasmtime not found"; exit 1; }
command -v "$BIR_EVAL" >/dev/null || { echo "bir-eval not found"; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Lean exact lines 7,10,false
lean "$MAP_LEAN" 2>&1 | tee "$TMP/lean.out"
grep -q '^7$' "$TMP/lean.out" || { echo "expected line 7"; exit 1; }
grep -q '^10$' "$TMP/lean.out" || { echo "expected line 10"; exit 1; }
grep -q '^false$' "$TMP/lean.out" || { echo "expected false"; exit 1; }

for pair in minimal production; do
  FILE="$PAIRS_DIR/$pair/consume.wasm"
  BIR="$PAIRS_DIR/$pair/consume.bir"
  [ -f "$FILE" ] || { echo "missing $FILE"; exit 1; }
  [ -f "$BIR" ] || { echo "missing $BIR"; exit 1; }
  out="$("$BIR_EVAL" --hemokaizen-bir "$BIR" consume 10 3)"
  [ "$out" = "700" ] || { echo "$pair bir-eval consume 10 3: got $out"; exit 1; }
  out="$("$BIR_EVAL" --hemokaizen-bir "$BIR" consume 3 10)"
  [ "$out" = "300" ] || { echo "$pair bir-eval consume 3 10: got $out"; exit 1; }
  out="$(wasmtime run --invoke consume "$FILE" 10 3)"
  [ "$out" = "700" ] || { echo "$pair wasmtime consume 10 3: got $out"; exit 1; }
  out="$(wasmtime run --invoke consume "$FILE" 3 10)"
  [ "$out" = "300" ] || { echo "$pair wasmtime consume 3 10: got $out"; exit 1; }
done

REF="$PAIRS_DIR/reference/linked.bir"
REF_WASM="$PAIRS_DIR/reference/linked.wasm"
[ -f "$REF" ] || { echo "missing $REF"; exit 1; }
[ -f "$REF_WASM" ] || { echo "missing $REF_WASM"; exit 1; }
for args in "10 3" "10 4"; do
  out="$("$BIR_EVAL" --hemokaizen-bir "$REF" consume $args)"
  [ "$out" = "8589934600" ] || { echo "reference bir-eval consume $args: got $out"; exit 1; }
  out="$(wasmtime run --invoke consume "$REF_WASM" $args)"
  [ "$out" = "8589934600" ] || { echo "reference wasmtime consume $args: got $out"; exit 1; }
done
# packed remaining8 spent2 = (2 << 32) + 8 = 8589934600; do not equate with synthetic Lean 7/10 sketch

echo "verify.sh OK"
