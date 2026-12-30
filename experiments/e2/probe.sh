#!/bin/bash
# E2 probe: stock vs instrumented Blood capability matrix for both build profiles.
# Prerequisites: blood and blood-instrumented on PATH; INSTRUMENTED_STD_STORE set
# (or default /instrumented-store); fixture in experiments/e2/fixture.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
FIXTURE="${FIXTURE_DIR:-$ROOT/experiments/e2/fixture}"
INSTRUMENTED_STD_STORE="${INSTRUMENTED_STD_STORE:-/instrumented-store}"
WORK="$(mktemp -d /tmp/e2-probe.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/budget"
cp "$FIXTURE/budget.blood" "$FIXTURE/package.blood" "$WORK/budget/"

echo "== toolchain =="
blood --version 2>&1 | head -n 1
blood-instrumented --version 2>&1 | head -n 1

run() {
  local name="$1"; shift
  local home="$WORK/home-$name"
  mkdir -p "$home"
  ( cd "$WORK/budget" && HOME="$home" "$@" )
}

echo "== stock minimal =="
run stock-minimal blood build budget --target wasm32-unknown-unknown --emit cdylib --dev --opt 0 -o "$WORK/minimal-stock.wasm"
echo "== stock production =="
run stock-production blood build budget --target wasm32-unknown-unknown --emit cdylib --release --opt 3 -o "$WORK/production-stock.wasm"

echo "== instrumented minimal (capture) =="
run inst-minimal env BLOOD_CAPTURE_BIR="$WORK/minimal-inst.bir" BLOOD_STD_STORE="$INSTRUMENTED_STD_STORE" blood-instrumented build budget --target wasm32-unknown-unknown --emit cdylib --dev --opt 0 -o "$WORK/minimal-inst.wasm"
echo "== instrumented production (capture) =="
run inst-production env BLOOD_CAPTURE_BIR="$WORK/production-inst.bir" BLOOD_STD_STORE="$INSTRUMENTED_STD_STORE" blood-instrumented build budget --target wasm32-unknown-unknown --emit cdylib --release --opt 3 -o "$WORK/production-inst.wasm"

echo "== WASM byte hashes =="
sha256sum "$WORK"/*.wasm

echo "== BIR presence =="
ls -l "$WORK"/*.bir 2>&1 || true

echo "== metadata (stock) =="
run meta-stock blood metadata --help 2>&1 | head -n 5 || true
echo "== metadata (instrumented) =="
run meta-inst blood-instrumented metadata --help 2>&1 | head -n 5 || true

echo "== done =="
