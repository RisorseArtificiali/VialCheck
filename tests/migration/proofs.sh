#!/usr/bin/env bash
set -euo pipefail

for var in LEAN_BIR LEAN_WASM BIR_VERIFIER WASM_VERIFIER REFERENCE_LEAN REFERENCE_WASM TALOS_ROOT; do
  if [ -z "${!var:-}" ]; then
    echo "missing required environment variable: $var" >&2
    exit 1
  fi
done

for path in "$LEAN_BIR" "$LEAN_WASM" "$BIR_VERIFIER" "$WASM_VERIFIER" "$REFERENCE_LEAN" "$REFERENCE_WASM" "$TALOS_ROOT"; do
  if [ ! -e "$path" ]; then
    echo "missing required input path: $path" >&2
    exit 1
  fi
done

for path in "$LEAN_BIR" "$LEAN_WASM" "$BIR_VERIFIER" "$WASM_VERIFIER" "$REFERENCE_LEAN" "$REFERENCE_WASM"; do
  if [ ! -f "$path" ]; then
    echo "required input is not a file: $path" >&2
    exit 1
  fi
done

if [ ! -d "$TALOS_ROOT" ]; then
  echo "TALOS_ROOT is not a directory: $TALOS_ROOT" >&2
  exit 1
fi

TMPDIR_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMPDIR_ROOT"' EXIT

BIR_COPY="$TMPDIR_ROOT/bir-verifier"
WASM_COPY="$TMPDIR_ROOT/wasm-verifier"

cp -R "$(dirname "$BIR_VERIFIER")" "$BIR_COPY"
cp -R "$(dirname "$WASM_VERIFIER")" "$WASM_COPY"

BIR_COPY_VERIFIER="$BIR_COPY/$(basename "$BIR_VERIFIER")"
WASM_COPY_VERIFIER="$WASM_COPY/$(basename "$WASM_VERIFIER")"

# Baseline: external verifiers must pass with original inputs.
bash "$BIR_VERIFIER" "$LEAN_BIR" "$REFERENCE_LEAN"
PATH="$(dirname "$LEAN_WASM"):$PATH" bash "$WASM_VERIFIER" "$REFERENCE_WASM" "$TALOS_ROOT" "$REFERENCE_LEAN"

# Mutate copied BIR verifier source: same named property to True.
python3 -I -B - "$BIR_COPY/HistorySafety.lean" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
start = s.index("theorem reachable_step_satisfies_approved_safety")
end = s.index("#print axioms HistorySafety.charged_history_eq", start)
s = s[:start] + "theorem reachable_step_satisfies_approved_safety : True := True.intro\n\n" + s[end:]
open(p, "w").write(s)
PY

set +e
bash "$BIR_COPY_VERIFIER" "$LEAN_BIR" "$REFERENCE_LEAN" > "$TMPDIR_ROOT/bir-rejected.log" 2>&1
bir_status=$?
set -e

if [ "$bir_status" -eq 0 ]; then
  echo "BIR copied verifier unexpectedly passed" >&2
  exit 1
fi
if ! grep -q "ProofContract" "$TMPDIR_ROOT/bir-rejected.log"; then
  echo "missing ProofContract failure log for BIR copied verifier" >&2
  exit 1
fi

# Mutate copied WASM verifier source: same named property to True.
python3 -I -B - "$WASM_COPY/DecodedProtocolSafety.lean" <<'PY'
import sys
p = sys.argv[1]
s = open(p).read()
start = s.index("theorem rollback_cannot_refund")
end = s.index("#print axioms", start)
s = s[:start] + "theorem rollback_cannot_refund : True := True.intro\n\n" + s[end:]
open(p, "w").write(s)
PY

set +e
PATH="$(dirname "$LEAN_WASM"):$PATH" bash "$WASM_COPY_VERIFIER" "$REFERENCE_WASM" "$TALOS_ROOT" "$REFERENCE_LEAN" > "$TMPDIR_ROOT/wasm-rejected.log" 2>&1
wasm_status=$?
set -e

if [ "$wasm_status" -eq 0 ]; then
  echo "WASM copied verifier unexpectedly passed" >&2
  exit 1
fi
if ! grep -q "ProofContract" "$TMPDIR_ROOT/wasm-rejected.log"; then
  echo "missing ProofContract failure log for WASM copied verifier" >&2
  exit 1
fi

echo "PASS ROLLBACK PROOF CONTROLS"
