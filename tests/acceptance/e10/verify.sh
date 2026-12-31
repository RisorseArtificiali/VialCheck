#!/usr/bin/env bash
# Public acceptance entry point for issue #34 (E10 per-artifact translation
# certificates). Takes its inputs from the clean checkout and the documented
# prerequisites. Uses an isolated output directory. Returns zero only when
# every expected result, including each negative control, matches.
#
# Prerequisites: blood (with BLOOD_STD_STORE) to build the capture exporter,
# the paired capture tools CAPTURE_COMPILER, CAPTURE_CLANG, CAPTURE_STD_STORE
# and CAPTURE_COMPILER_SHA256 (see docs/reference/capture.md), Lean 4 (LEAN,
# default lean), wasm-tools and python3.
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"

LEAN=${LEAN:-lean}

command -v blood >/dev/null || { echo "blood not found in PATH" >&2; exit 1; }
: "${BLOOD_STD_STORE:?BLOOD_STD_STORE is required (see docs/reference/capture.md)}"
command -v "$LEAN" >/dev/null || { echo "LEAN executable not found: $LEAN" >&2; exit 1; }
command -v wasm-tools >/dev/null || { echo "wasm-tools not found in PATH" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 not found in PATH" >&2; exit 1; }
for v in CAPTURE_COMPILER CAPTURE_CLANG CAPTURE_STD_STORE; do
    if [ -z "${!v:-}" ]; then echo "e10: $v is required" >&2; exit 1; fi
done
[ -x "$CAPTURE_COMPILER" ] && [ -d "$CAPTURE_STD_STORE" ] && [ -x "$CAPTURE_CLANG" ] || {
    echo "e10: capture tools missing or not usable" >&2; exit 1; }
unset PYTHONOPTIMIZE

out=$(mktemp -d "${TMPDIR:-/tmp}/vialcheck-e10-test.XXXXXX")
trap 'rm -rf "$out"' EXIT HUP INT TERM

# The study check emits and verifies the certificate, runs all controls and
# writes its report; a non-zero exit is a failure of the study.
bash "$ROOT/experiments/e10/check.sh" "$out" > "$out/check.log" 2>&1 || {
    cat "$out/check.log" >&2; echo "e10: study check failed" >&2; exit 1; }
grep -Fq 'E10 CERTIFICATE CHECKED' "$out/check.log" || { cat "$out/check.log" >&2; exit 1; }

# The Lean side compiles and its separation theorems hold (no sorry: every
# proof is by decide or simp; the substituted models are refuted, not assumed).
# The model and the audit module are staged flat, mirroring the reference
# verifiers, so the audit can import the compiled model.
mkdir -p "$out/lean-src"
cp "$ROOT/experiments/e10/Certificate.lean" "$ROOT/experiments/e10/Audit.lean" "$out/lean-src/"
(cd "$out/lean-src" && "$LEAN" -o Certificate.olean Certificate.lean) > "$out/audit-certificate.txt" 2>&1 || {
    cat "$out/audit-certificate.txt" >&2; echo "e10: Certificate.lean rejected by Lean" >&2; exit 1; }
(cd "$out/lean-src" && LEAN_PATH=. "$LEAN" Audit.lean) >> "$out/audit-certificate.txt" 2>&1 || {
    cat "$out/audit-certificate.txt" >&2; echo "e10: Audit.lean rejected by Lean" >&2; exit 1; }

# Assertions on the emitted certificate and the study report.
python3 - "$out" <<'PY'
import json, sys
from pathlib import Path

out = Path(sys.argv[1])
cert = json.loads((out / "certificate.json").read_text())

# 2.3-19: the certificate reports what is established and what stays trusted.
assert cert["version"] == 1 and cert["interface"] == "vialcheck.e10.translation-certificate", cert
assert cert["operation"]["left_slot"] == 0 and cert["operation"]["right_slot"] == 1, cert
assert cert["operation"]["binding"].startswith("left slot = available"), cert
assert len(cert["model"]["samples"]) == 5, cert
assert cert["established"] and cert["trusted"], cert

# 2.3-20: both substitutions are recorded as caught.
assert "caught" in cert["controls"]["operand_reversal"], cert
assert "caught" in cert["controls"]["substituted_model"], cert

# 2.3-21: the WASM feasibility assessment names the residual proof obligation.
wasm = cert["wasm_assessment"]
assert wasm["status"].startswith("assessed, not mechanized"), wasm
assert wasm["probe_results"]["probes"], wasm
assert "verified WASM decoder" in wasm["additional_proof_required"], wasm
assert "total_sub_instructions" in wasm["probe_results"], wasm

# The observed artifacts back the certificate: digest bindings hold.
import hashlib
assert cert["artifact"]["sha256"] == hashlib.sha256((out / "bir/consume.bir").read_bytes()).hexdigest()
record = json.loads((out / "bir/capture.json").read_text())
assert cert["artifact"]["compiler_sha256"] == record["compiler_sha256"]

# Controls fired: the reversed capture trapped and the inspector saw (1, 0).
operands = json.loads((out / "reversed-operands.json").read_text())
assert operands["left_slot"] == 1 and operands["right_slot"] == 0, operands
assert "trap:" in (out / "reversed-error.txt").read_text()

# The Lean audit records the separation theorems as proved statements.
audit = (out / "audit-certificate.txt").read_text()
for name in ("swapped_detected", "guard_swapped_detected", "samples_separate",
             "direction_matches_model"):
    assert name in audit, name
assert "sorry" not in audit, "the certificate Lean file must not use sorry"

print("e10: certificate binds artifact, operand order and model; controls caught;")
print("     WASM assessment names the residual proof obligation")
PY

echo "E10 STUDY VERIFIED"
