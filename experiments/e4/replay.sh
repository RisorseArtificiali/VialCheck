#!/bin/bash
# VialCheck issue #5: pinned external Talos replay + seeded Generated.olean negative control.
# Usage: replay.sh TALOS_ROOT WASM VERIFIER [OUT_DIR]
set -euo pipefail

TALOS="${1:?usage: replay.sh TALOS_ROOT WASM VERIFIER [OUT_DIR]}"
WASM="${2:?usage: replay.sh TALOS_ROOT WASM VERIFIER [OUT_DIR]}"
VERIFIER="${3:?usage: replay.sh TALOS_ROOT WASM VERIFIER [OUT_DIR]}"
OUT="${4:-$(mktemp -d)}"
mkdir -p "$OUT"

echo "[e4] pinned Talos: $(git -C "$TALOS" rev-parse HEAD 2>/dev/null || echo unknown)"
echo "[e4] Lean toolchain: $(cat "$TALOS/lean-toolchain" 2>/dev/null || echo unknown)"
echo "[e4] WASM: $WASM (sha256 $(sha256sum "$WASM" | cut -d' ' -f1))"

# Real replay: run the pinned verifier, capture exit code
set +e
bash "$VERIFIER" "$WASM" "$TALOS" > "$OUT/talos.log" 2>&1
REPLAY_EXIT=$?
set -e
echo "[e4] verify-talos.sh exit=$REPLAY_EXIT"
echo "$REPLAY_EXIT" > "$OUT/replay-exit.txt"

# Inventory: copied source/compiled files under Talos interpreter build
find "$TALOS" -name '*.lean' -not -path '*/.git/*' | sort > "$OUT/inventory.txt"
find "$TALOS" -name '*.olean' -not -path '*/.git/*' | sort > "$OUT/olean-inventory.txt"

# Negative control 1: seed a dummy Generated.olean in a disposable staging tree and audit
SEED_DIR="$OUT/seed"
rm -rf "$SEED_DIR"
mkdir -p "$SEED_DIR"
printf 'dummy-olean-bytes' > "$SEED_DIR/Generated.olean"
set +e
AUDIT_OUT=$(bash "$(dirname "$0")/audit.sh" "$SEED_DIR" 2>&1)
AUDIT_EXIT=$?
set -e
if [ "$AUDIT_EXIT" -eq 1 ]; then
  echo "[e4] negative control 1: seeded Generated.olean detected (expected rejection)"
  echo "detected" > "$OUT/negative-control.txt"
  echo "REJECT" > "$OUT/negative.result"
elif [ "$AUDIT_EXIT" -eq 2 ]; then
  echo "[e4] negative control 1 FAILED: audit failure (exit 2): $AUDIT_OUT" >&2
  exit 1
else
  echo "[e4] negative control 1 FAILED: seeded Generated.olean not rejected (exit $AUDIT_EXIT)" >&2
  exit 1
fi

# Negative control 2: nested Interpreter/Unexpected.olean must also be rejected
SEED2_DIR="$OUT/seed-nested"
rm -rf "$SEED2_DIR"
mkdir -p "$SEED2_DIR/Interpreter"
printf 'dummy-olean-bytes' > "$SEED2_DIR/Interpreter/Unexpected.olean"
set +e
AUDIT2_OUT=$(bash "$(dirname "$0")/audit.sh" "$SEED2_DIR" 2>&1)
AUDIT2_EXIT=$?
set -e
if [ "$AUDIT2_EXIT" -eq 1 ]; then
  echo "[e4] negative control 2: nested Interpreter/Unexpected.olean detected (expected rejection)"
  echo "detected" > "$OUT/negative-control-nested.txt"
elif [ "$AUDIT2_EXIT" -eq 2 ]; then
  echo "[e4] negative control 2 FAILED: audit failure (exit 2): $AUDIT2_OUT" >&2
  exit 1
else
  echo "[e4] negative control 2 FAILED: nested Interpreter/Unexpected.olean not rejected (exit $AUDIT2_EXIT)" >&2
  exit 1
fi

echo "[e4] done"
