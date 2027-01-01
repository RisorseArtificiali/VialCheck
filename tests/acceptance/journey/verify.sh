#!/usr/bin/env bash
# Public acceptance entry point for the issue 57 journey-harness checkpoint.
# Assembles the independently ready clean user stages with real public
# commands, runs ONE actual clean Linux user journey that carries the real
# artifact, specification, assumptions, approval and receipt digests from
# import through the controls to the recipient replay, records the exact
# missing final inputs, and keeps the integrated journey UNQUALIFIED.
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
ready = ("import", "skills", "bundle", "invalidate", "watch", "progress",
         "baseline", "performance", "e14")
assert len(record["stages"]) == len(ready), record["stages"]
for stage in record["stages"]:
    assert stage["exit"] == 0, (stage["stage"], stage)
    assert stage["verifier"].startswith("tests/acceptance/"), stage

# The one actual user journey ran end to end on this revision and host.
flow = record["journey_flow"]
assert flow["journey"] == "issue-57-flow", flow
assert flow["revision"] == record["revision"], flow
assert flow["host"] == record["host"], flow
steps = {step["step"]: step for step in flow["steps"]}

# The journey walked the shipped commands on one clean project: the
# public tests were imported, the weak proposal was exposed and refused,
# the corrected specification was approved, both target receipts were
# kernel-checked, the bundles were created and checked, the runtime was
# measured, the recipient replayed both kernels and the policy decision
# was derived from that evidence.
assert steps["import"]["scenarios"] == ["blood-import-supported-001"], steps["import"]
assert steps["import"]["exclusions"] == ["recorded fixture unavailable"], steps["import"]
assert steps["weak review"]["status"] == "review_checked", steps["weak review"]
assert steps["weak review"]["origin"] == "agent", steps["weak review"]
assert steps["weak review"]["examples"] and steps["weak review"]["vacuity_notes"], steps["weak review"]
assert steps["weak gate"]["exit"] == 1 and steps["weak gate"]["status"] == "provisional", steps["weak gate"]
assert steps["corrected review"]["status"] == "review_checked", steps["corrected review"]
assert steps["corrected review"]["added_assumptions"], steps["corrected review"]
assert steps["corrected review"]["removed_assumptions"], steps["corrected review"]
assert steps["owner approval"]["exit"] == 0, steps["owner approval"]
assert steps["owner approval"]["status"] == "approved", steps["owner approval"]
assert steps["owner approval"]["release_eligible"] is True, steps["owner approval"]
for target, statement in (("bir", "debitOrder"), ("wasm", "rollbackKeeps")):
    receipt = steps["proof receipts"]["receipts"][target]
    assert receipt["status"] == "proved" and receipt["statement"] == statement, receipt
    bundle = steps["bundles"]["bundles"][target]
    assert bundle["checked"] is True, bundle
assert all(steps["runtime probes"]["matches"].values()), steps["runtime probes"]
assert steps["recipient replay"]["kernel_replay"] == {"bir": "accepted", "wasm": "accepted"}, \
    steps["recipient replay"]
policy = steps["policy decision"]
assert policy["development"]["verdict"] == "pass", policy
assert policy["release"]["verdict"] == "fail", policy

# The identity threads were measured and hold across every step: the
# owner-approved specification and assumptions digests are the project
# inputs, the bundle digests and the recipient-replayed digests; each
# artifact digest is its receipt's target digest, its bundle's root
# artifact and the recipient's re-hash.
threads = flow["identity_threads"]
assert flow["identity_asserted"] is True, flow
for name in ("specification", "assumptions"):
    thread = threads[name]
    assert thread["owner_record"] == thread["project_input"], thread
    assert set(thread["bundles"].values()) == {thread["project_input"]}, thread
    if "recipient_replay" in thread:
        assert set(thread["recipient_replay"].values()) == {thread["project_input"]}, thread
for target in ("bir", "wasm"):
    thread = threads["artifacts"][target]
    values = {thread["project_input"], thread["receipt_target_digest"],
              thread["bundle_root_artifact"], thread["recipient_rehash"]}
    assert len(values) == 1, (target, thread)

# The three controls are re-measured on the journey's own real outputs,
# with their distinct outcomes, in addition to the stage verifiers.
controls = record["controls"]
assert controls["unapproved_assumption"]["status"] == "measured"
assert controls["unapproved_assumption"]["carried_by"] == ["skills", "baseline", "journey_flow"]
assert controls["substituted_module"]["carried_by"] == ["bundle", "journey_flow"]
assert controls["missing_response"]["carried_by"] == ["progress", "journey_flow"]
assert "digest mismatch" in controls["substituted_module"]["outcome"]
assert "fairness premise" in controls["missing_response"]["outcome"]
flow_controls = flow["controls"]
assert flow_controls["unapproved_assumption"]["exit"] == 1, flow_controls
assert "assumptions_sha256" in flow_controls["unapproved_assumption"]["outcome"], flow_controls
assert flow_controls["substituted_module"]["exit"] == 2, flow_controls
assert "digest mismatch: members/root-artifact__rollback.wasm" in flow_controls["substituted_module"]["outcome"]
assert flow_controls["missing_response"]["exit"] == 0, flow_controls
assert "stalled_trace_exposes_premise" in flow_controls["missing_response"]["outcome"], flow_controls

# The exact missing final inputs are recorded, not simulated.
missing = record["missing_inputs"]
for issue in ("issue-53", "issue-55", "issue-56"):
    assert missing[issue].strip(), missing
assert "issue-48" not in json.dumps(missing), "the baseline stage is ready since #115 merged"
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
