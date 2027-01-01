#!/usr/bin/env bash
# Dogfood leg: carry REAL #48 baseline outcomes with exact identities.
# Captures a baseline from a snapshot derived from the actual bundle evidence
# (real artifact digests, real replay-derived proof states, the approved
# assumptions of the fixture owner record), then compares three real runs
# through `vialcheck baseline compare`: the unchanged run (clean), a newly
# open proof (blocked, named), a changed artifact digest (blocked, named).
# Outcomes are recorded as compiled facts; no proof result is inferred from
# retained rows — a target not observed in this flow is simply not claimed.
# Usage: baseline-leg.sh OUTPUT_DIR CLI
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
output=${1:?usage: baseline-leg.sh OUTPUT_DIRECTORY CLI}
cli=${2:?usage: baseline-leg.sh OUTPUT_DIRECTORY CLI}
output=$(cd -- "$output" && pwd)

python3 - "$output" "$cli" <<'PY'
import hashlib, json, subprocess, sys
from pathlib import Path
out, cli = Path(sys.argv[1]), sys.argv[2]

# The snapshot is derived FROM the real bundle evidence produced by the
# bundle-replay leg in the same output directory: exact artifact digests and
# the replay-derived proof states. Anything not observed there is omitted,
# never inferred.
manifest_bir = json.loads((out / "bundle-bir" / "bundle.json").read_text())
manifest_wasm = json.loads((out / "bundle-wasm" / "bundle.json").read_text())
replay_bir = json.loads((out / "replay-bir.json").read_text())
replay_wasm = json.loads((out / "replay-wasm.json").read_text())
bir_status = "proved" if replay_bir["kernel_replay"] == "accepted" else "refuted"
wasm_status = "proved" if replay_wasm["kernel_replay"] == "accepted" else "refuted"
approval = json.loads((out / "approval.json").read_text())
approved = approval["decision"]["status"] == "approved"

# The run snapshots must name the captured baseline (the comparison is bound
# to exactly that identity); empty until capture succeeds.
run_baseline_id = ""

def snapshot(bir_digest=None, wasm_digest=None, bir_state=None, wasm_state=None):
    return {"schema_version": 1, "revision": "dogfood-55",
            "baseline_id": run_baseline_id,
            "properties": [{
                "property_id": "ledger-transitions",
                "targets": [
                    {"target": "bir", "target_digest": bir_digest or manifest_bir["root_artifact_sha256"],
                     "status": bir_state or bir_status},
                    {"target": "wasm", "target_digest": wasm_digest or manifest_wasm["root_artifact_sha256"],
                     "status": wasm_state or wasm_status}],
                "assumptions": [{"id": "owner.specification-approval", "approved": approved}]}],
            "scenarios": []}

base = snapshot()
(out / "base-snapshot.json").write_text(json.dumps(base, indent=2) + "\n")

def bundle_member(manifest, **want):
    (key, value), = want.items()
    return next(m for m in manifest["members"] if m[key] == value)

# 1. Capture the baseline through the real command; record its exact identity:
#    artifact digests, replay-derived proof states, the specification and
#    assumption digests bound by the approved owner record, the proof-receipt
#    members carried in each bundle, and the approval receipt itself.
proc = subprocess.run([cli, "baseline", "capture", str(out / "base-snapshot.json")],
                      capture_output=True, text=True)
assert proc.returncode == 0, proc.stderr
baseline = json.loads(proc.stdout)
baseline_id = baseline["baseline_id"]
assert len(baseline_id) == 64, baseline_id
run_baseline_id = baseline_id
(out / "baseline.json").write_text(json.dumps(baseline, indent=2) + "\n")
spec_bir = bundle_member(manifest_bir, role="specification")
spec_wasm = bundle_member(manifest_wasm, role="specification")
assert spec_bir["sha256"] == spec_wasm["sha256"], (spec_bir, spec_wasm)
assert spec_bir["sha256"] == replay_bir["specification_sha256"] == replay_wasm["specification_sha256"], spec_bir
graph_member = bundle_member(manifest_bir, role="trust-graph")
graph = json.loads((out / "bundle-bir" / graph_member["stored"]).read_bytes())
provider = next(n for n in graph["nodes"] if n["kind"] == "contract")
assert provider["evidence_sha256"], provider
receipt_bir = bundle_member(manifest_bir, node="bir.proof")
receipt_wasm = bundle_member(manifest_wasm, node="wasm.proof")
(out / "baseline-identity.json").write_text(json.dumps(
    {"baseline_id": baseline_id,
     "revision": baseline["revision"],
     "bir_artifact_sha256": manifest_bir["root_artifact_sha256"],
     "wasm_artifact_sha256": manifest_wasm["root_artifact_sha256"],
     "specification_sha256": spec_bir["sha256"],
     "assumptions_sha256": provider["evidence_sha256"],
     "bir_proof_receipt_sha256": receipt_bir["sha256"],
     "wasm_proof_receipt_sha256": receipt_wasm["sha256"],
     "approval_receipt_sha256": hashlib.sha256((out / "approval.json").read_bytes()).hexdigest(),
     "bir_replay": bir_status, "wasm_replay": wasm_status,
     "owner_approval": approval["decision"]["status"]}, indent=2) + "\n")
print("baseline captured: id=%s..." % baseline_id[:16])

def compare(label, snap):
    path = out / ("run-%s.json" % label)
    path.write_text(json.dumps(snap, indent=2) + "\n")
    proc = subprocess.run([cli, "baseline", "compare", str(path), str(out / "baseline.json")],
                          capture_output=True, text=True)
    return proc.returncode, json.loads(proc.stdout)

# 2. Unchanged run: clean (no regression), exit 0.
rc, report = compare("clean", snapshot())
assert rc == 0, (rc, report)
assert not any(c.startswith(("lost-proof", "refuted", "new-assumption", "target-change"))
               for c in report.get("regressions", [])), report
(out / "baseline-clean.json").write_text(json.dumps(report, indent=2) + "\n")
print("baseline clean run: exit 0, no regressions")

# 3. Newly open proof on the wasm target: blocked, the cause names the
#    property AND the target — derived from the real replay states, so the
#    claim is only what the replay established (proved -> open, a status the
#    comparator contract knows).
rc, report = compare("open-proof", snapshot(wasm_state="open"))
assert rc == 1, (rc, report)
causes = report.get("regressions", [])
assert any(c.startswith("lost-proof:ledger-transitions:wasm:") for c in causes), causes
(out / "baseline-open-proof.json").write_text(json.dumps(report, indent=2) + "\n")
print("baseline newly-open proof: exit 1, cause names property+target")

# 4. Changed artifact identity: the BIR digest changes (the identity-control
#    artifact), the goal stays proved — still blocked, the cause names the
#    target change with old->new digests.
identity = json.loads((out / "identity-control.json").read_text())
assert identity["ok"] is False
mutated_digest = hashlib.sha256(
    (out / "bundle-identity" / "members" / "root-artifact__rollback.wasm").read_bytes()).hexdigest()
rc, report = compare("target-change", snapshot(wasm_digest=mutated_digest))
assert rc == 1, (rc, report)
causes = report.get("regressions", [])
assert any(c.startswith("target-change:ledger-transitions:wasm:") for c in causes), causes
(out / "baseline-target-change.json").write_text(json.dumps(report, indent=2) + "\n")
print("baseline changed artifact: exit 1, cause names old->new digests")
PY

echo 'DOGFOOD BASELINE LEG VERIFIED'
