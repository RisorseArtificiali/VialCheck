#!/bin/bash
# E2 acceptance: stock vs instrumented capability matrix, both build profiles.
# Prerequisites: blood and blood-instrumented on PATH; INSTRUMENTED_STD_STORE
# (or default /instrumented-store); fixture in experiments/e2/fixture.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
FIXTURE="${FIXTURE_DIR:-$ROOT/experiments/e2/fixture}"
INSTRUMENTED_STD_STORE="${INSTRUMENTED_STD_STORE:-/instrumented-store}"
WORK="$(mktemp -d /tmp/e2-verify.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/budget"
cp "$FIXTURE/budget.blood" "$FIXTURE/package.blood" "$WORK/budget/"

run() {
  local name="$1"; shift
  local home="$WORK/home-$name"
  mkdir -p "$home"
  ( cd "$WORK/budget" && HOME="$home" "$@" )
}

run stock-minimal blood build budget --target wasm32-unknown-unknown --emit cdylib --dev --opt 0 -o "$WORK/minimal-stock.wasm"
run stock-production blood build budget --target wasm32-unknown-unknown --emit cdylib --release --opt 3 -o "$WORK/production-stock.wasm"

run inst-minimal env BLOOD_CAPTURE_BIR="$WORK/minimal-inst.bir" BLOOD_STD_STORE="$INSTRUMENTED_STD_STORE" blood-instrumented build budget --target wasm32-unknown-unknown --emit cdylib --dev --opt 0 -o "$WORK/minimal-inst.wasm"
run inst-production env BLOOD_CAPTURE_BIR="$WORK/production-inst.bir" BLOOD_STD_STORE="$INSTRUMENTED_STD_STORE" blood-instrumented build budget --target wasm32-unknown-unknown --emit cdylib --release --opt 3 -o "$WORK/production-inst.wasm"

# Byte equivalence: stock vs instrumented within each profile
cmp "$WORK/minimal-stock.wasm" "$WORK/minimal-inst.wasm"
cmp "$WORK/production-stock.wasm" "$WORK/production-inst.wasm"

# Stock does NOT produce BIR for a capture request
run stock-capture env BLOOD_CAPTURE_BIR="$WORK/stock-minimal.bir" blood build budget --target wasm32-unknown-unknown --emit cdylib --dev --opt 0 -o "$WORK/stock-minimal-capture.wasm"
if [ -f "$WORK/stock-minimal.bir" ]; then
  echo "FAIL: stock produced BIR" >&2
  exit 1
fi

# Instrumented DOES produce BIR
if [ ! -f "$WORK/minimal-inst.bir" ]; then
  echo "FAIL: instrumented did not produce minimal BIR" >&2
  exit 1
fi
if [ ! -f "$WORK/production-inst.bir" ]; then
  echo "FAIL: instrumented did not produce production BIR" >&2
  exit 1
fi

echo "PASS: E2 acceptance verified"
