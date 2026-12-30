#!/bin/bash
set -euo pipefail
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
cd "$root"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
python3 benchmarks/calibration/measure.py --output "$tmp/live.json"
cat > "$tmp/controls.json" <<'JSON'
{"version":1,"workloads":[{"name":"failed","command":"exit 42","repetitions":2},{"name":"zero","command":"true","repetitions":0},{"name":"boolean","command":"true","repetitions":true}]}
JSON
python3 benchmarks/calibration/measure.py --workloads "$tmp/controls.json" --output "$tmp/controls-output.json"
python3 - "$tmp/live.json" "$tmp/controls-output.json" benchmarks/calibration/baseline.json <<'PY_CONTROL'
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

for ctrl_name, expected_status in (("failed","failed"),("zero","invalid"),("boolean","invalid")):
    c = find_result(control["results"], ctrl_name)
    assert c is not None, f"control missing {ctrl_name}"
    assert c.get("status") == expected_status, f"{ctrl_name} status should be {expected_status}, got {c.get('status')}"
    assert c.get("n") == 0, f"{ctrl_name} should have n==0, got {c.get('n')}"
    assert c.get("samples_seconds") == [], f"{ctrl_name} should have no samples, got {c.get('samples_seconds')}"
    assert c.get("p95_seconds") is None, f"{ctrl_name} should have no percentile, got {c.get('p95_seconds')}"
    if ctrl_name == "failed":
        assert any("exit 42" in str(e) for e in c.get("errors", [])), f"failed control should contain exit 42 in errors, got {c.get('errors')}"

for m in baseline["measurements"]:
    assert isinstance(m, dict)
    results = m.get("results")
    assert isinstance(results, list)
    for r in results:
        if not isinstance(r, dict):
            continue
        if r.get("status") != "ok":
            continue
        s = r.get("samples_seconds")
        if not isinstance(s, list) or len(s) == 0:
            continue
        expected = nearest_rank_p95(s)
        assert r.get("p95_seconds") is not None
        assert abs(r["p95_seconds"] - expected) < 1e-9, f"baseline row {r.get('name')} p95 mismatch: {r.get('p95_seconds')} vs {expected}"

print("evidence: live reference_kernel ok, 5 samples, p95=%.6f; end_to_end p95 null; controls invalid with no samples/percentile; fixture_sha256=%s; baseline rows recomputed" % (ref["p95_seconds"], fixture_sha))
PY_CONTROL
echo 'PASS E5'
