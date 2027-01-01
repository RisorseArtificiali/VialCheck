#!/usr/bin/env bash
# Public acceptance entry point for the issue 57 journey-harness checkpoint.
# Assembles the independently ready clean user stages with real public
# commands, records the exact missing final inputs, and keeps the
# integrated journey UNQUALIFIED.
#
# Prerequisites are the union of the composed stage verifiers'
# prerequisites: blood with BLOOD_STD_STORE, wasm-tools, Lean 4 (LEAN),
# python3, wasmtime, the paired capture toolchain (CAPTURE_COMPILER,
# CAPTURE_CLANG, CAPTURE_STD_STORE, CAPTURE_COMPILER_SHA256) and
# ENDIVE_JARS.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"

out=$(mktemp -d "${TMPDIR:-/tmp}/vialcheck-journey-test.XXXXXX")
trap 'rm -rf "$out"' EXIT HUP INT TERM

fail() { echo "journey: FAIL $1" >&2; exit 1; }

bash "$ROOT/tests/qualification/journey.sh" "$out" >"$out/journey.log" 2>&1 \
    || { cat "$out/journey.log" >&2; fail "the journey harness failed"; }

python3 - "$out/journey-record.json" <<'PY'
import json, sys
from pathlib import Path

record = json.loads(Path(sys.argv[1]).read_text())
assert record["schema_version"] == 1 and record["journey"] == "issue-57"
assert record["revision"], record

# Every independently ready stage ran through its real public verifier.
ready = ("import", "skills", "bundle", "invalidate", "watch", "progress")
assert len(record["stages"]) == len(ready), record["stages"]
for stage in record["stages"]:
    assert stage["exit"] == 0, (stage["stage"], stage)
    assert stage["verifier"].startswith("tests/acceptance/"), stage

# The three controls with their distinct outcomes are carried by named
# stages.
controls = record["controls"]
assert controls["unapproved_assumption"]["status"] == "measured"
assert controls["unapproved_assumption"]["carried_by"] == ["skills"]
assert controls["substituted_module"]["carried_by"] == ["bundle"]
assert controls["missing_response"]["carried_by"] == ["progress"]
assert "digest mismatch" in controls["substituted_module"]["outcome"]
assert "fairness premise" in controls["missing_response"]["outcome"]

# The exact missing final inputs are recorded, not simulated.
missing = record["missing_inputs"]
for issue in ("issue-53", "issue-55", "issue-56", "issue-48-draft-115"):
    assert missing[issue].strip(), missing
assert "release inventory" in missing["issue-53"]
assert "certification kernel" in missing["issue-55"]
assert "onboarding receipts" in missing["issue-56"]

# The deferred evidence is linked, not simulated.
pending = record["pending_evidence"]
for issue in ("issue-109", "issue-110", "issue-113"):
    assert "deferred" in pending[issue], pending

# The journey is UNQUALIFIED and says why.
assert record["qualification"]["verdict"] == "UNQUALIFIED", record["qualification"]
assert "issue 53, 55 and 56" in record["qualification"]["reason"]
PY

echo "JOURNEY HARNESS VERIFIED (verdict: UNQUALIFIED pending #53/#55/#56)"
