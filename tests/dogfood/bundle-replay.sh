#!/usr/bin/env bash
# Dogfood leg: exercise the REAL merged #49 bundle and independent checker
# replay against the #55 decision path. Produces one real bundle per target
# (captured BIR debit + compiled WASM rollback), replays both through the
# reconstructed recipient checker, derives the observations FROM the evidence
# (measured runtime, replay outcomes, owner approval, checked roots), and
# feeds them to the normal compiled `vialcheck policy decide`. Also runs the
# evidence-to-decision controls: a changed artifact identity caught through
# the real bundle input path, and invalid cache evidence (a failed re-check)
# reaching a non-proved decision. NOTHING here certifies; the observations
# are recorded as compiled facts and stay distinct from the Lean theorems.
# Usage: bundle-replay.sh OUTPUT_DIR   (env: blood+store, LEAN, CAPTURE_*, cli path arg 2)
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
output=${1:?usage: bundle-replay.sh OUTPUT_DIRECTORY CLI}
cli=${2:?usage: bundle-replay.sh OUTPUT_DIRECTORY CLI}
lean=${LEAN:-lean}
wasmtime=${WASMTIME:-wasmtime}
output=$(cd -- "$output" && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

exporter="$work/capture_cli"
(cd "$root/frontends/blood" && blood --all-errors build --dev capture_cli.main -o "$exporter") >/dev/null 2>&1 \
    || { echo "bundle-replay: exporter build failed" >&2; exit 1; }
cap="$work/capture"
"$exporter" "$CAPTURE_COMPILER" "$CAPTURE_CLANG" "$CAPTURE_STD_STORE" \
    "$root/frontends/blood/examples/budget" budget minimal "$cap" \
    "$CAPTURE_COMPILER_SHA256" "(u32,u32) to u64" >/dev/null 2>&1 \
    || { echo "bundle-replay: capture failed" >&2; exit 1; }
wasm-tools parse "$root/tests/fixtures/trust/Rollback.wat" -o "$work/rollback.wasm"

project="$work/project"; mkdir -p "$project"
cp "$root/tests/fixtures/trust/Model.lean" "$root/tests/fixtures/trust/Proof.lean" \
   "$root/tests/fixtures/trust/Assumptions.txt" "$project/"
cp "$work/rollback.wasm" "$cap/consume.bir" "$cap/capture.json" "$project/"
"$lean" --version > "$project/lean-version.txt"

python3 - "$project" <<'PY'
import hashlib, json, sys
from pathlib import Path
project = Path(sys.argv[1])
sha = lambda name: hashlib.sha256((project / name).read_bytes()).hexdigest()
def descriptor(target, artifact, statement, line):
    return {"version": 1, "property_id": "ledger-transitions", "profile": "development",
        "target": target, "target_digest": sha(artifact),
        "specification_sha256": sha("Model.lean"), "assumptions_sha256": sha("Assumptions.txt"),
        "entrypoints": ["debit"], "functions": [{"id": "debit", "operations": [{
            "id": "anchor", "kind": "arithmetic",
            "source": {"path": artifact, "line": line, "column": 1},
            "bound": None, "callee": None, "contract": None, "premises": [], "dependencies": []}]}],
        "statement_bindings": [
            {"goal_id": "ledger-transitions/%s/debit/anchor/arithmetic" % target, "statement": statement}]}
(project / "descriptor-bir.json").write_text(json.dumps(descriptor("bir", "consume.bir", "debitOrder", 4)))
(project / "descriptor-wasm.json").write_text(json.dumps(descriptor("wasm", "rollback.wasm", "rollbackKeeps", 3)))
PY
for target in bir wasm; do
    case $target in bir) st=debitOrder; sym=debit_projection ;; wasm) st=rollbackKeeps; sym=rollback_projection ;; esac
    (cd "$project" && "$lean" --run "$root/lean/Obligations/Generate.lean" \
        descriptor-$target.json > obligations-$target.json)
    "$cli" proof check --project "$project" --report obligations-$target.json \
        --goal "ledger-transitions/$target/debit/anchor/arithmetic" --statement "$st" \
        --specification Model.lean --mode manual --assistance human --proof Proof.lean \
        --proof-symbol "$sym" > "$project/$target-proof.json"
done
python3 - "$project" <<'PY'
import hashlib, json, os, shutil, sys
from pathlib import Path
project = Path(sys.argv[1])
sha = lambda name: hashlib.sha256((project / name).read_bytes()).hexdigest()
def node(id, kind, label, status, evidence="", deps=()):
    return {"id": id, "kind": kind, "label": label, "status": status,
            "evidence": evidence, "evidence_sha256": sha(evidence) if evidence else "",
            "depends_on": list(deps)}
nodes = [
    node("specification", "specification", "Bound specification", "checked", "Model.lean"),
    node("bir.root", "artifact", "Captured budget consume.bir", "checked", "consume.bir",
         ("specification", "bir.proof", "replay.sources", "bir.mapping", "provider", "bir.tool", "lean.tool")),
    node("bir.proof", "proof", "Kernel-checked debit projection", "proved", "bir-proof.json", ("specification",)),
    node("wasm.root", "artifact", "Compiled rollback dispatch", "checked", "rollback.wasm",
         ("specification", "wasm.proof", "replay.sources", "wasm.mapping", "provider", "lean.tool")),
    node("wasm.proof", "proof", "Kernel-checked rollback projection", "proved", "wasm-proof.json", ("specification",)),
    node("replay.sources", "check", "Kernel replay sources", "checked", "Proof.lean", ("specification",)),
    node("bir.mapping", "manual-mapping", "Manual BIR correspondence", "assumed"),
    node("wasm.mapping", "manual-mapping", "Manual module correspondence", "assumed"),
    node("bir.tool", "tool", "Paired compiler identity", "checked", "capture.json"),
    node("provider", "contract", "Declared environment contract", "assumed", "Assumptions.txt"),
    node("lean.tool", "tool", "Lean verifier version", "checked", "lean-version.txt"),
]
graph = {"version": 1, "roots": [
    {"property_id": "ledger-transitions", "target": "bir", "artifact": "consume.bir",
     "artifact_sha256": sha("consume.bir"), "node": "bir.root"},
    {"property_id": "ledger-transitions", "target": "wasm", "artifact": "rollback.wasm",
     "artifact_sha256": sha("rollback.wasm"), "node": "wasm.root"},
], "nodes": nodes}
(project / "trust.json").write_text(json.dumps(graph, indent=2, sort_keys=True) + "\n")
tools = {"tools": [{"name": "lean", "path": shutil.which("lean"), "note": "independently obtained"},
                   {"name": "paired-compiler", "path": os.environ["CAPTURE_COMPILER"], "note": "independently obtained"}]}
(project / "bundle-tools.json").write_text(json.dumps(tools) + "\n")
owner = {"version": 1, "property_id": "ledger-transitions",
         "specification_sha256": sha("Model.lean"), "assumptions_sha256": sha("Assumptions.txt"),
         "approved_by": "fixture-owner", "decision_ref": "issue-55 dogfood owner approval"}
(project / "owner-approval.json").write_text(json.dumps(owner, indent=2, sort_keys=True) + "\n")
PY

"$cli" bundle create "$project" trust.json ledger-transitions bir "$output/bundle-bir" >/dev/null
"$cli" bundle check "$output/bundle-bir" > "$output/check-bir.json"
"$cli" bundle create "$project" trust.json ledger-transitions wasm "$output/bundle-wasm" >/dev/null
"$cli" bundle check "$output/bundle-wasm" > "$output/check-wasm.json"
set +e
"$cli" spec check-approval --project "$project" --source Model.lean \
    --assumptions Assumptions.txt --property ledger-transitions \
    --approval owner-approval.json --profile release > "$output/approval.json" 2>&1
approval_rc=$?
set -e
[ "$approval_rc" -eq 0 ] || { cat "$output/approval.json" >&2; echo "bundle-replay: approval failed" >&2; exit 1; }

# Independent checker replay of both bundles (reconstructed recipient side).
for target in bir wasm; do
    case $target in bir) st=debitOrder; sym=debit_projection ;; wasm) st=rollbackKeeps; sym=rollback_projection ;; esac
    python3 - "$output/bundle-$target" "$target" "$st" "$sym" "$lean" "$output/replay-$target.json" <<'PY'
import hashlib, json, subprocess, sys, tempfile
from pathlib import Path
bundle, target, statement, symbol, lean, result = sys.argv[1:7]
bundle = Path(bundle)
sha = lambda p: hashlib.sha256(Path(p).read_bytes()).hexdigest()
manifest = json.loads((bundle / "bundle.json").read_text())
assert manifest["attestations"] == [] and manifest["policy_input"] == ""
for member in manifest["members"]:
    assert sha(bundle / member["stored"]) == member["sha256"], member
spec = next(m for m in manifest["members"] if m["role"] == "specification")
proof = next(m for m in manifest["members"] if m["node"] == "replay.sources")
work = Path(tempfile.mkdtemp())
(work / "All.lean").write_bytes(
    (bundle / spec["stored"]).read_bytes() + b"\n" + (bundle / proof["stored"]).read_bytes() + b"\n"
    + ("example : %s := %s\n" % (statement, symbol)).encode()
    + ("#print axioms %s\n" % symbol).encode())
proc = subprocess.run([lean, str(work / "All.lean")], capture_output=True, text=True, timeout=300)
accepted = proc.returncode == 0 and "sorry" not in proc.stdout
Path(result).write_text(json.dumps({
    "target": target, "kernel_replay": "accepted" if accepted else "rejected",
    "specification_sha256": spec["sha256"],
    "root_artifact_sha256": manifest["root_artifact_sha256"]}, indent=2) + "\n")
print("checker replay (%s): kernel %s" % (target, "accepted" if accepted else "rejected"))
PY
done

# Measured runtime outputs (compiled facts, not Lean claims).
python3 - "$project" "$CAPTURE_COMPILER" "$wasmtime" "$lean" "$output/runtime.json" <<'PY'
import json, subprocess, sys
from pathlib import Path
project, evaluator, wasmtime, lean, runtime = sys.argv[1:6]
project = Path(project)
def run(cmd):
    return subprocess.run(cmd, capture_output=True, text=True).stdout.strip()
def model(*a):
    return run([lean, "--run", str(project / "Model.lean"), *a])
report = {"bir": {}, "wasm": {}}
for a, c in ((10, 3), (7, 2), (3, 10)):
    e = model("debit", str(a), str(c))
    v = run([evaluator, "--vialcheck-bir", str(project / "consume.bir"), "consume", str(a), str(c)])
    report["bir"]["consume %d %d" % (a, c)] = {"model": e, "artifact": v, "match": e == v}
for tag, available in ((7, 10), (4, 10)):
    e = model("dispatch", str(tag), str(available))
    v = run([wasmtime, "run", "--invoke", "dispatch", str(project / "rollback.wasm"), str(tag), str(available)])
    report["wasm"]["dispatch %d %d" % (tag, available)] = {"model": e, "artifact": v, "match": e == v}
Path(runtime).write_text(json.dumps(report, indent=2) + "\n")
assert all(p["match"] for t in report.values() for p in t.values())
print("measured runtime: all probes agree with the model")
PY

# Changed artifact identity through the REAL input path: substitute a valid
# different module in a copy of the bundle and let bundle check catch it.
rm -rf "$output/bundle-identity"; cp -R "$output/bundle-wasm" "$output/bundle-identity"
wasm-tools parse "$root/tests/fixtures/ledger/Terminal.wat" -o "$work/other.wasm"
cp "$work/other.wasm" "$output/bundle-identity/members/root-artifact__rollback.wasm"
set +e
"$cli" bundle check "$output/bundle-identity" > "$output/identity-control.json" 2>&1
identity_rc=$?
set -e
[ "$identity_rc" -eq 2 ] || { echo "bundle-replay: identity control rc=$identity_rc" >&2; exit 1; }
grep -Fq "digest mismatch: members/root-artifact__rollback.wasm" "$output/identity-control.json" \
    || { cat "$output/identity-control.json" >&2; echo "bundle-replay: identity diagnostic wrong" >&2; exit 1; }
echo "identity control: a changed artifact is rejected through the real bundle input path"

# Invalid cache evidence reaching a non-proved decision: corrupt the cached
# obligations, make the re-check fail (unexecutable lean), ASSERT the real
# infrastructure-error receipt, DERIVE every observation from compared
# evidence (runtime probes, graph statuses, receipt outcomes) and decide
# through the real compiled CLI.
cached="$project/.vialcheck/cache"
entries=$(find "$cached/entries" -mindepth 1 -maxdepth 1 -type d)
[ -n "$entries" ] || { echo "bundle-replay: no cache entry" >&2; exit 1; }
# Corrupt EVERY cached obligation so the targeted re-check cannot hit a
# sibling entry (both targets cached receipts earlier in this flow).
for entry in $entries; do echo 'corrupted' > "$entry/payload.json"; done
readonly_lean="$work/lean-readonly"; cp "$lean" "$readonly_lean"; chmod 644 "$readonly_lean"
set +e
"$cli" proof check --project "$project" --report obligations-bir.json \
    --goal ledger-transitions/bir/debit/anchor/arithmetic --statement debitOrder \
    --specification Model.lean --mode manual --assistance human --proof Proof.lean \
    --proof-symbol debit_projection --lean "$readonly_lean" > "$output/cache-failed.json" 2>&1
cache_rc=$?
set -e
[ "$cache_rc" -eq 2 ] || { echo "bundle-replay: corrupted cache rc=$cache_rc (expected 2)" >&2; exit 1; }
grep -Fq '"status":"infrastructure_error"' "$output/cache-failed.json" \
    || { cat "$output/cache-failed.json" >&2; echo "bundle-replay: expected the real infrastructure-error receipt" >&2; exit 1; }

python3 - "$output" "$cli" <<'PY'
import hashlib, json, subprocess, sys
from pathlib import Path
out, cli = Path(sys.argv[1]), sys.argv[2]

def derive(identity_ok, bir_proof, wasm_goal, coverage_known):
    """Derive the six observations from compared evidence only. identity_ok
    comes from the bundle check OF THE ARTIFACT UNDER DECISION (pristine
    checks for the cache scenario, the recorded refusal for the mutation).
    The proof states and coverage are per-control: each control takes them
    from ITS OWN evidence, never from the other's."""
    runtime = json.loads((out / "runtime.json").read_text())
    probes = [p for t in runtime.values() for p in t.values()]
    runtime_ok = all(p["match"] for p in probes) and identity_ok
    approval = json.loads((out / "approval.json").read_text())
    specification_approved = approval["decision"]["status"] == "approved"
    # contract_assumed from the actual graph: the manual correspondence nodes.
    bir_manifest = json.loads((out / "bundle-bir" / "bundle.json").read_text())
    graph_member = next(m["stored"] for m in bir_manifest["members"] if m["role"] == "trust-graph")
    graph = json.loads((out / "bundle-bir" / graph_member).read_bytes())
    kinds = {n["kind"]: n["status"] for n in graph["nodes"]}
    contract_assumed = kinds.get("manual-mapping") == "assumed" or kinds.get("contract") == "assumed"
    return {"runtime_ok": runtime_ok, "bir_proof": bir_proof, "wasm_goal": wasm_goal,
            "specification_approved": specification_approved,
            "contract_assumed": contract_assumed, "coverage_known": coverage_known}

def decide(label, obs):
    path = out / ("obs-%s.json" % label)
    path.write_text(json.dumps(obs))
    proc = subprocess.run([cli, "policy", "decide", str(path), "release"],
                          capture_output=True, text=True)
    return proc

# Invalid cache evidence -> non-proved decision. The bundles under decision
# are the pristine ones (both checks ok): the identity observation holds, and
# the bir proof state comes from the FAILED receipt (the re-check cannot
# start): evidence unavailable, not disproved — the honest state is missing.
failed = json.loads((out / "cache-failed.json").read_text())
assert failed["status"] == "infrastructure_error", failed
replay_wasm = json.loads((out / "replay-wasm.json").read_text())
pristine = (json.loads((out / "check-bir.json").read_text())["ok"] and
            json.loads((out / "check-wasm.json").read_text())["ok"])
obs = derive(pristine, "missing",
             "proved" if replay_wasm["kernel_replay"] == "accepted" else "rejected_proof",
             pristine)
assert obs["runtime_ok"] is True, obs
proc = decide("cache-invalid", obs)
assert proc.returncode == 1, proc
d = json.loads(proc.stdout)
assert d["verdict"] == "fail" and d["certification"] == "blocked", d
assert "bir-proof:missing" in d["causes"], d
assert obs["contract_assumed"] is True, obs
(out / "decision-cache-invalid.json").write_text(json.dumps(d, indent=2) + "\n")
print("invalid-cache evidence (receipt decoded) -> bir_proof=missing -> release fail/blocked")

# Changed artifact identity: the refusal feeds the REAL policy path, derived
# from DIFFERENT evidence than the cache control — the ISOLATION is asserted.
replay_bir = json.loads((out / "replay-bir.json").read_text())
assert replay_bir["kernel_replay"] == "accepted", replay_bir
# bir: the INDEPENDENT kernel replay of the pristine BIR bundle — not the
# corrupted cache, whose failed receipt belongs to the cache control only.
bir_proof = "proved"
identity = json.loads((out / "identity-control.json").read_text())
assert identity["ok"] is False, identity
substituted = hashlib.sha256(
    (out / "bundle-identity" / "members" / "root-artifact__rollback.wasm").read_bytes()).hexdigest()
assert substituted != replay_wasm["root_artifact_sha256"], (substituted, replay_wasm)
# wasm: the replay proved DIFFERENT bytes; for the substituted module no
# proof evidence exists — the old proved result is NOT reused for new bytes.
wasm_goal = "missing"
# coverage: the changed root's check IS the refusal — not established.
coverage_known = (json.loads((out / "check-bir.json").read_text())["ok"] and identity["ok"])
refused_obs = derive(False, bir_proof, wasm_goal, coverage_known)
assert refused_obs["runtime_ok"] is False, refused_obs
assert refused_obs["bir_proof"] == "proved" and refused_obs["wasm_goal"] == "missing", refused_obs
assert refused_obs["coverage_known"] is False, refused_obs
proc = decide("artifact-refused", refused_obs)
assert proc.returncode == 1, proc
d = json.loads(proc.stdout)
assert d["verdict"] == "fail" and d["certification"] == "blocked", d
# Exact cause vector: blocked by the artifact side only — the corrupted
# cache's missing-bir cause is absent, so the control cannot pass because of
# the cache failure.
assert d["causes"] == ["runtime-mismatch", "wasm-goal:missing", "contract-assumed",
                       "coverage-unavailable"], d
(out / "decision-artifact-refused.json").write_text(json.dumps(d, indent=2) + "\n")
print("changed artifact: independent BIR replay + refused WASM bytes -> release "
      "fail/blocked on runtime-mismatch/wasm-goal:missing/coverage-unavailable "
      "(no bir-proof:missing: artifact evidence isolated from the corrupted cache)")
PY

echo 'DOGFOOD BUNDLE REPLAY VERIFIED'
