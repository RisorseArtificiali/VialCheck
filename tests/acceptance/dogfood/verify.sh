#!/usr/bin/env bash
# Public acceptance entry point for issue #55 (dogfood policy and
# certification safety). Runs the dogfood harness in an isolated output
# directory and asserts the output contract. Zero only when every expected
# result, including each negative control, matches.
#
# Prerequisites: blood on PATH with BLOOD_STD_STORE, Lean 4 (LEAN, default
# lean), python3. See docs/reference/dogfood.md.
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"
command -v blood >/dev/null || { echo "blood not found in PATH" >&2; exit 1; }
: "${BLOOD_STD_STORE:?BLOOD_STD_STORE is required}"
command -v "${LEAN:-lean}" >/dev/null || { echo "LEAN not found" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 not found in PATH" >&2; exit 1; }
command -v wasm-tools >/dev/null || { echo "wasm-tools not found in PATH" >&2; exit 1; }
for v in CAPTURE_COMPILER CAPTURE_CLANG CAPTURE_STD_STORE CAPTURE_COMPILER_SHA256; do
    if [ -z "${!v:-}" ]; then echo "dogfood: $v is required for the bundle replay leg" >&2; exit 1; fi
done
unset PYTHONOPTIMIZE

out=$(mktemp -d "${TMPDIR:-/tmp}/vialcheck-dogfood-test.XXXXXX")
trap 'rm -rf "$out"' EXIT HUP INT TERM

bash "$ROOT/tests/dogfood/verify.sh" "$out" > "$out/harness.log" 2>&1 || {
    cat "$out/harness.log" >&2; echo "dogfood: harness failed" >&2; exit 1; }
grep -Fq 'DOGFOOD POLICY SAFETY VERIFIED' "$out/harness.log" || {
    cat "$out/harness.log" >&2; echo "dogfood: harness did not verify" >&2; exit 1; }

python3 - "$out" <<'PY'
import json, sys
from pathlib import Path
out = Path(sys.argv[1])

binding = json.loads((out / "binding.json").read_text())
assert binding["mismatches"] == 0 and binding["grid_decisions_compared"] >= 700, binding
assert len(binding["engine_source_sha256"]) == 64 and len(binding["runner_sha256"]) == 64

audit = (out / "audit.txt").read_text()
for needle in ("residual trust", "grid agreement is evidence not proof",
               "observation derivers", "baseline snapshot honesty"):
    assert needle in audit, needle
assert "baseline_id" in audit and "approval_receipt_sha256" in audit, audit
assert "sorry" not in (out / "model-policy.log").read_text()
assert "sorry" not in (out / "model-certification.log").read_text()

replay_log = (out / "bundle-replay.log").read_text()
for needle in ("checker replay (bir): kernel accepted", "checker replay (wasm): kernel accepted",
               "identity control", "invalid-cache evidence", "DOGFOOD BUNDLE REPLAY VERIFIED"):
    assert needle in replay_log, needle
binding = json.loads((out / "binding.json").read_text())
for field in ("cli_sha256", "architecture", "lean_version", "trusted_bridge"):
    assert binding.get(field), field
cache_decision = json.loads((out / "decision-cache-invalid.json").read_text())
assert cache_decision["certification"] == "blocked" and "bir-proof:missing" in cache_decision["causes"]
obs_cached = json.loads((out / "obs-cache-invalid.json").read_text())
assert obs_cached["bir_proof"] == "missing" and obs_cached["contract_assumed"] is True
assert obs_cached["runtime_ok"] is True, obs_cached
artifact_decision = json.loads((out / "decision-artifact-refused.json").read_text())
assert artifact_decision["certification"] == "blocked" and "runtime-mismatch" in artifact_decision["causes"]
# The artifact control is isolated from the corrupted cache: blocked by the
# artifact side only, with bir from the independent replay — never the
# cache's missing-bir cause.
assert "bir-proof:missing" not in artifact_decision["causes"], artifact_decision
assert "wasm-goal:missing" in artifact_decision["causes"], artifact_decision
assert "coverage-unavailable" in artifact_decision["causes"], artifact_decision
obs_refused = json.loads((out / "obs-artifact-refused.json").read_text())
assert obs_refused["runtime_ok"] is False, obs_refused
assert obs_refused["bir_proof"] == "proved" and obs_refused["wasm_goal"] == "missing", obs_refused
assert obs_refused["coverage_known"] is False, obs_refused
receipt = json.loads((out / "cache-failed.json").read_text())
assert receipt["status"] == "infrastructure_error", receipt
# The real #48 baseline leg: outcomes with exact identities, nothing inferred.
baseline_log = (out / "baseline-leg.log").read_text()
for needle in ("baseline captured", "baseline clean run", "newly-open proof",
               "changed artifact", "DOGFOOD BASELINE LEG VERIFIED"):
    assert needle in baseline_log, needle
identity = json.loads((out / "baseline-identity.json").read_text())
assert identity["bir_replay"] == "proved" and identity["wasm_replay"] == "proved", identity
assert identity["owner_approval"] == "approved", identity
assert len(identity["baseline_id"]) == 64, identity
for field in ("bir_artifact_sha256", "wasm_artifact_sha256", "specification_sha256",
              "assumptions_sha256", "bir_proof_receipt_sha256",
              "wasm_proof_receipt_sha256", "approval_receipt_sha256"):
    assert len(identity[field]) == 64 and identity[field] != identity["baseline_id"], (field, identity)
for name, blocked_cause in (("baseline-open-proof.json", "lost-proof:ledger-transitions:wasm:"),
                            ("baseline-target-change.json", "target-change:ledger-transitions:wasm:")):
    report = json.loads((out / name).read_text())
    causes = report.get("regressions", [])
    assert any(c.startswith(blocked_cause) for c in causes), (name, causes)
binding = json.loads((out / "binding.json").read_text())
for field in ("model_source_sha256", "checker_source_sha256", "checker_executable_sha256", "comparison"):
    assert binding.get(field), field
controls = json.loads((out / "controls.json").read_text())
dev = controls["unresolved-goal-development"]
assert dev["verdict"] == "pass" and dev["certification"] == "incomplete", dev
assert "wasm-goal:unresolved" in dev["causes"], dev
rel = controls["unresolved-goal-release"]
assert rel["verdict"] == "fail" and rel["certification"] == "incomplete", rel
for name, cause in (("provisional-specification", "specification-provisional"),
                    ("rejected-proof", "bir-proof:rejected_proof")):
    d = controls[name]
    assert d["verdict"] == "fail" and d["certification"] == "blocked", (name, d)
    assert cause in d["causes"], (name, d)
ident = controls["artifact-identity"]
assert "runtime-mismatch" in ident["causes"], ident
print("dogfood acceptance: engine bound by grid agreement, theorems kernel-checked,")
print("cache/decision controls held, residual trust named")
PY

echo "DOGFOOD ACCEPTANCE VERIFIED"
