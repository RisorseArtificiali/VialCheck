#!/usr/bin/env bash
# Public acceptance entry point for the exact Linux user journey.
# Supply an empty output directory to retain the candidate artifacts and receipts.
#
# Prerequisites are the union of the composed stage verifiers'
# prerequisites: blood with BLOOD_STD_STORE, wasm-tools, Lean 4 (LEAN),
# python3, wasmtime, the paired capture toolchain (CAPTURE_COMPILER,
# CAPTURE_CLANG, CAPTURE_STD_STORE, CAPTURE_COMPILER_SHA256) and
# ENDIVE_JARS.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"

fail() { echo "journey: FAIL $1" >&2; exit 1; }
if [ "$#" -gt 1 ]; then
    fail "usage: $0 [EMPTY_OUTPUT_DIRECTORY]"
fi
if [ "$#" -eq 1 ]; then
    mkdir -p "$1"
    out=$(cd "$1" && pwd)
    [ -z "$(find "$out" -mindepth 1 -maxdepth 1 -print -quit)" ] \
        || fail "the output directory must be empty"
else
    out=$(mktemp -d "${TMPDIR:-/tmp}/vialcheck-journey-test.XXXXXX")
    trap 'rm -rf "$out"' EXIT HUP INT TERM
fi
unset PYTHONOPTIMIZE

bash "$ROOT/tests/qualification/journey.sh" "$out" >"$out/journey.log" 2>&1 \
    || { cat "$out/journey.log" >&2; fail "the journey harness failed"; }

python3 - "$out/journey-record.json" <<'PY'
import hashlib, json, sys
from pathlib import Path

record_path = Path(sys.argv[1])
record = json.loads(record_path.read_text())
assert record["schema_version"] == 1 and record["journey"] == "issue-57"
assert record["revision"], record

# Every ready stage ran through its real public verifier, including the
# merged release (#53), dogfood certification (#55) and onboarding (#56)
# capabilities.
ready = ("import", "skills", "bundle", "invalidate", "watch", "progress",
         "baseline", "performance", "e14", "dogfood", "onboarding", "release")
assert len(record["stages"]) == len(ready), record["stages"]
for stage in record["stages"]:
    assert stage["exit"] == 0, (stage["stage"], stage)
    assert stage["verifier"].startswith("tests/acceptance/") or (
        stage["stage"] == "dogfood" and stage["verifier"] == "tests/dogfood/verify.sh"
    ), stage
    log = record_path.parent / stage["log"]
    with log.open("rb") as handle:
        assert hashlib.file_digest(handle, "sha256").hexdigest() == stage["log_sha256"], stage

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
    cached = steps["unchanged incremental verification"]["checks"][target]
    assert cached["status"] == "proved", cached
assert all(steps["runtime probes"]["matches"].values()), steps["runtime probes"]
assert steps["recipient replay"]["kernel_replay"] == {"bir": "accepted", "wasm": "accepted"}, \
    steps["recipient replay"]
policy = steps["policy decision"]
assert policy["development"]["verdict"] == "pass", policy
assert policy["release"]["verdict"] == "fail", policy

# The recipient's externally obtained Lean kernel is byte-identical to the
# producer's declared toolchain.
toolchain = flow["toolchain"]
assert toolchain["recipient_lean_byte_identical"] is True, toolchain
assert toolchain["lean_sha256_producer"] == toolchain["lean_sha256_recipient"], toolchain
assert len(toolchain["lean_sha256_recipient"]) == 64, toolchain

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
assert controls["substituted_module"]["carried_by"] == ["bundle", "dogfood", "journey_flow"]
assert controls["missing_response"]["carried_by"] == ["progress", "journey_flow"]
assert "digest mismatch" in controls["substituted_module"]["outcome"]
assert "fairness premise" in controls["missing_response"]["outcome"]
flow_controls = flow["controls"]
assert flow_controls["unapproved_assumption"]["exit"] == 1, flow_controls
assert "assumptions_sha256" in flow_controls["unapproved_assumption"]["outcome"], flow_controls
assert "specification-provisional" in flow_controls["unapproved_assumption"]["outcome"], flow_controls
assert flow_controls["substituted_module"]["exit"] == 2, flow_controls
assert "digest mismatch: members/root-artifact__rollback.wasm" in flow_controls["substituted_module"]["outcome"]
assert "digest mismatch: members/root-artifact__rollback.wasm" in flow_controls["substituted_module"]["recipient_diagnostic"]
assert flow_controls["missing_response"]["exit"] == 0, flow_controls
missing_response = flow_controls["missing_response"]
assert "stalled_trace_exposes_premise" in missing_response["outcome"], flow_controls
observed = missing_response["observed"]
assert len(observed) == 2, observed
assert observed[0].startswith("without-matching-response"), observed
assert observed[1].startswith("with-matching-response"), observed
for token in ("pending=true", "active=true", "state-unchanged=true"):
    assert token in observed[0], observed
for token in ("resumed=true", "active=false"):
    assert token in observed[1], observed
# The probe is source-bound: the reference modules it compiled are
# digested in the record.
binding = missing_response["source_binding"]
assert set(binding) == {"Ledger", "Effects", "Resume", "Progress"}, binding
assert all(len(sha) == 64 for sha in binding.values()), binding

# No implementation input is missing anymore: #53/#55/#56 are merged and
# their stages ran. The remaining gaps are the owner-deferred follow-ups.
assert record["missing_inputs"] == {}, record["missing_inputs"]
distribution = record["distribution"]
assert distribution["revision"] == record["revision"] and distribution["version"], distribution
assert distribution["oversight"]["publish"] is False, distribution
assert distribution["oversight"]["causes"] == ["approval:absent"], distribution
assert set(distribution["artifacts"]) == {"notes", "native-linux", "native-inventory", "oci", "portable"}
assert all(a["bytes"] > 0 and len(a["sha256"]) == 64 for a in distribution["artifacts"].values())
assert len(distribution["inventory_sha256"]) == 64, distribution
assert distribution["native_inventory_sha256"] == distribution["artifacts"]["native-inventory"]["sha256"]
assert set(distribution["deferred_checks"]) == {"reference-performance", "blind-agent-trials", "native-arm64"}
assert record["certification"]["grid_decisions_compared"] == 768
assert record["certification"]["mismatches"] == 0

# The deferred evidence is linked, not simulated; the native arm64 leg is
# carried as outstanding by the release decision, not silently skipped.
pending = record["pending_evidence"]
for issue in ("issue-109", "issue-110", "issue-113"):
    assert "deferred" in pending[issue], pending
assert "outstanding" in pending["issue-70"], pending

# The journey is UNQUALIFIED and says why: only the owner-deferred
# evidence remains, linked rather than simulated.
assert record["qualification"]["verdict"] == "UNQUALIFIED", record["qualification"]
reason = record["qualification"]["reason"]
for issue in ("#113", "#109", "#110", "#70"):
    assert issue in reason, reason
assert "owner-deferred" in reason, reason
PY

echo "JOURNEY HARNESS VERIFIED (Linux evidence complete; full qualification remains pending #70/#109/#110/#113)"
