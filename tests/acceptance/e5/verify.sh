#!/bin/bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
cd "$root"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
out="$(lean --version 2>&1)" || { echo "check: Lean version"; echo "actual: $out"; exit 1; }
if [[ "$out" != *"Lean (version 4.36.0"* || "$out" != *"commit 611c117bfaf7b7ae1cfcf246ce6fba31e8f509e9"* ]]; then
  echo "check: Lean version"
  echo "actual: $out"
  exit 1
fi
echo "$out"
python3 benchmarks/calibration/measure.py --output "$tmp/live.json"
cat > "$tmp/controls.json" <<'JSON'
{"version":1,"workloads":[{"name":"failed","command":"exit 42","repetitions":2},{"name":"zero","command":"true","repetitions":0},{"name":"boolean","command":"true","repetitions":true},{"name":"missing","command":"true"}]}
JSON
python3 benchmarks/calibration/measure.py --workloads "$tmp/controls.json" --output "$tmp/controls-output.json"
python3 -I - "$tmp/live.json" "$tmp/controls-output.json" benchmarks/calibration/baseline.json <<'PY_CONTROL'
import json
import math
import sys
from pathlib import Path

live_path, control_path, baseline_path = sys.argv[1], sys.argv[2], sys.argv[3]
live = json.loads(Path(live_path).read_text())
control = json.loads(Path(control_path).read_text())
baseline = json.loads(Path(baseline_path).read_text())

assert isinstance(live, dict) and isinstance(control, dict) and isinstance(baseline, dict)
assert isinstance(live.get("results"), list) and isinstance(control.get("results"), list)
assert isinstance(baseline.get("measurements"), list)

import hashlib
from pathlib import Path
fixture_sha = baseline.get("fixture_sha256")
assert isinstance(fixture_sha, dict), "fixture_sha256 must be a dict"
assert set(fixture_sha) == {"Workloads.lean", "workloads.json"}, f"fixture_sha256 keys mismatch: {set(fixture_sha)}"
for name, stored in fixture_sha.items():
    assert isinstance(stored, str) and len(stored) == 64
    bytes.fromhex(stored)
    actual = hashlib.sha256(Path("benchmarks/calibration", name).read_bytes()).hexdigest()
    assert actual == stored, f"fixture_sha256 mismatch for {name}: expected {stored}, got {actual}"

def find_result(results, name):
    for r in results:
        if isinstance(r, dict) and r.get("name") == name:
            return r
    return None

def nearest_rank_p95(samples):
    s = sorted(samples)
    n = len(s)
    if n == 0:
        return None
    k = math.ceil(0.95 * n)
    if k < 1:
        k = 1
    return s[k - 1]

ref = find_result(live["results"], "reference_kernel")
assert ref is not None, "live missing reference_kernel"
assert ref.get("status") == "ok", f"reference_kernel status not ok: {ref.get('status')}"
samples = ref.get("samples_seconds")
assert isinstance(samples, list) and len(samples) == 5, f"expected 5 samples, got {samples}"
assert all(isinstance(x, (int, float)) for x in samples)
assert ref.get("n") == 5
assert ref.get("repetitions") == 5
p95 = nearest_rank_p95(samples)
assert ref.get("p95_seconds") is not None
assert abs(ref["p95_seconds"] - p95) < 1e-9, f"p95 mismatch: {ref.get('p95_seconds')} vs {p95}"

e2e = find_result(live["results"], "end_to_end")
assert e2e is not None, "live missing end_to_end"
assert e2e.get("p95_seconds") is None, f"end_to_end p95 should be null, got {e2e.get('p95_seconds')}"

for ctrl_name, expected_status in (("failed","failed"),("zero","invalid"),("boolean","invalid"),("missing","invalid")):
    c = find_result(control["results"], ctrl_name)
    assert c is not None, f"control missing {ctrl_name}"
    assert c.get("status") == expected_status, f"{ctrl_name} status should be {expected_status}, got {c.get('status')}"
    assert c.get("n") == 0, f"{ctrl_name} should have n==0, got {c.get('n')}"
    assert c.get("samples_seconds") == [], f"{ctrl_name} should have no samples, got {c.get('samples_seconds')}"
    assert c.get("p95_seconds") is None, f"{ctrl_name} should have no percentile, got {c.get('p95_seconds')}"
    if ctrl_name == "failed":
        assert any("exit 42" in str(e) for e in c.get("errors", [])), f"failed control should contain exit 42 in errors, got {c.get('errors')}"

import runpy
check_p95 = runpy.run_path("benchmarks/calibration/measure.py")["nearest_rank_p95"]
ordered = list(range(1, 20)) + [1000]
assert check_p95(ordered) == 19 and check_p95(list(reversed(ordered))) == 19

def require_measured(row):
    assert row["status"] == "ok" and row["n"] == row["repetitions"] == 5, row
    samples = row["samples_seconds"]
    assert len(samples) == 5 and all(type(value) in (float, int) and math.isfinite(value) and value > 0 for value in samples), row
    assert row["errors"] == [], row
    assert row["p95_seconds"] == nearest_rank_p95(samples), f'{row["name"]} p95 mismatch'

def require_unavailable(row):
    assert row["status"] == "unavailable" and row["n"] == 0, row
    assert row["p95_seconds"] is None and row["samples_seconds"] == [], row

measurements = baseline["measurements"]
candidate_end_to_end_seconds = baseline["candidate_end_to_end_seconds"]
assert {m["runner"] for m in measurements} == {"reference-workstation", "ubuntu-24.04"}
assert len(measurements) == 2
for measure in measurements:
    rows = {r["name"]: r for r in measure["results"]}
    assert len({r["name"] for r in measure["results"]}) == len(measure["results"]), "duplicate or missing calibration result"
    assert len(measure["results"]) == 2, "duplicate or missing calibration result"
    assert set(rows) == {"reference_kernel", "end_to_end"}
    require_measured(rows["reference_kernel"])
    require_unavailable(rows["end_to_end"])
for key in ["reference_workstation", "reference_workstation_single_cpu_affinity"]:
    rows = {r["name"]: r for r in baseline["prior_proof_substeps"][key]}
    assert len({r["name"] for r in baseline["prior_proof_substeps"][key]}) == len(baseline["prior_proof_substeps"][key]), "duplicate or missing calibration result"
    assert len(baseline["prior_proof_substeps"][key]) == 2, "duplicate or missing calibration result"
    assert set(rows) == {"proof_bir", "proof_wasm"}
    require_measured(rows["proof_bir"])
    require_measured(rows["proof_wasm"])
require_measured(ref)
require_unavailable(e2e)
assert candidate_end_to_end_seconds == {"assess":2,"unchanged":1,"quick":3,"development":10,"cold_bir":60,"ci":300,"release":900}
assert baseline["candidate_status"] is not None and str(baseline["candidate_status"]).strip() != ""
assert baseline["prior_proof_substeps"]["memory_limit_trials"]["status"] == "failed"
assert baseline["prior_proof_substeps"]["memory_limit_trials"]["usable_samples"] == 0
assert len(candidate_end_to_end_seconds) == 7

print("evidence: live reference_kernel ok, 5 samples, p95=%.6f; end_to_end p95 null; controls invalid with no samples/percentile; fixture_sha256=%s; baseline rows recomputed" % (ref["p95_seconds"], fixture_sha))
PY_CONTROL
echo 'PASS E5'
