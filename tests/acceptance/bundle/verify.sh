#!/usr/bin/env bash
# Public acceptance entry point for issue #49 (minimal proof bundle and
# independent replay). Takes its inputs from the clean checkout and the
# documented prerequisites, uses an isolated output directory, and returns
# zero only when every expected result, including each negative control,
# matches.
#
# Prerequisites: blood on PATH with BLOOD_STD_STORE (CLI build), Lean 4
# (LEAN, default lean — the verifier obtains it OUTSIDE the produced bundle,
# standing in for the recipient's independently obtained toolchain), python3,
# wasm-tools and wasmtime on PATH, and the paired capture toolchain
# CAPTURE_COMPILER, CAPTURE_CLANG, CAPTURE_STD_STORE, CAPTURE_COMPILER_SHA256
# (see docs/reference/capture.md) for the BIR target artifact.
#
# Evidence derivation (2.6-09): every policy observation is DERIVED —
# runtime_ok from measured evaluator/wasmtime outputs against the Lean model,
# proof states from the independent kernel replays of the two bundles,
# specification approval from `vialcheck spec check-approval` against an
# explicit fixture owner record, coverage from the checked required trust
# roots, contract tested/assumed from the graph's node statuses. The two
# target decisions are then made with the actual policy CLI, outside the
# bundle; nothing is hardcoded and no verdict is forced.
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"

LEAN=${LEAN:-lean}
wasmtime=${WASMTIME:-wasmtime}

command -v blood >/dev/null || { echo "blood not found in PATH" >&2; exit 1; }
: "${BLOOD_STD_STORE:?BLOOD_STD_STORE is required}"
command -v "$LEAN" >/dev/null || { echo "LEAN executable not found: $LEAN" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 not found in PATH" >&2; exit 1; }
command -v wasm-tools >/dev/null || { echo "wasm-tools not found in PATH" >&2; exit 1; }
command -v "$wasmtime" >/dev/null || { echo "wasmtime not found: $wasmtime" >&2; exit 1; }
for v in CAPTURE_COMPILER CAPTURE_CLANG CAPTURE_STD_STORE CAPTURE_COMPILER_SHA256; do
    if [ -z "${!v:-}" ]; then echo "bundle: $v is required for the BIR target" >&2; exit 1; fi
done
[ -x "$CAPTURE_COMPILER" ] && [ -d "$CAPTURE_STD_STORE" ] && [ -x "$CAPTURE_CLANG" ] || {
    echo "bundle: capture tools missing or not usable" >&2; exit 1; }
if ! env -i PATH="$(dirname -- "$CAPTURE_CLANG"):/usr/bin:/bin" sh -c 'command -v wasm-ld >/dev/null 2>&1'; then
    echo 'wasm-ld is not visible to the capture clean environment (PATH=<CAPTURE_CLANG dir>:/usr/bin:/bin).' >&2
    echo 'Put wasm-ld beside CAPTURE_CLANG or on /usr/bin; see docs/reference/capture.md.' >&2
    exit 10
fi
unset PYTHONOPTIMIZE

out=$(mktemp -d "${TMPDIR:-/tmp}/vialcheck-bundle-test.XXXXXX")
# VIALCHECK_KEEP_OUT=1 preserves the output directory for evidence archival.
if [ -z "${VIALCHECK_KEEP_OUT:-}" ]; then
    trap 'rm -rf "$out"' EXIT HUP INT TERM
fi

fail() { echo "bundle: FAIL $1" >&2; exit 1; }

sh "$ROOT/build.sh" "$out/bin" >"$out/build.log" 2>&1 || { cat "$out/build.log" >&2; fail "CLI build"; }
cli="$out/bin/vialcheck"

# --- the BIR target artifact (captured with the paired toolchain) -----------
exporter="$out/capture_cli"
(cd "$ROOT/frontends/blood" && blood --all-errors build --dev capture_cli.main -o "$exporter") \
    >"$out/exporter.log" 2>&1 || { cat "$out/exporter.log" >&2; fail "exporter build"; }
cap="$out/capture"
"$exporter" "$CAPTURE_COMPILER" "$CAPTURE_CLANG" "$CAPTURE_STD_STORE" \
    "$ROOT/frontends/blood/examples/budget" budget minimal "$cap" \
    "$CAPTURE_COMPILER_SHA256" "(u32,u32) to u64" >"$out/capture.log" 2>&1 \
    || { cat "$out/capture.log" >&2; fail "BIR capture"; }
python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); assert r["compiler_sha256"]==sys.argv[2], r' \
    "$cap/capture.json" "$CAPTURE_COMPILER_SHA256" || fail "capture record compiler digest"

# --- the WASM target artifact (the fixture module, compiled) -----------------
wasm-tools parse "$ROOT/tests/fixtures/trust/Rollback.wat" -o "$out/rollback.wasm"

# --- the reference project ---------------------------------------------------
# Targets follow the #33 reference procedures: the BIR target is the captured
# budget debit (statement debitOrder, symbol debit_projection); the WASM
# target is the compiled rollback dispatch (statement rollbackKeeps, symbol
# rollback_projection). Both bind the same specification and assumptions.
project="$out/project"
mkdir -p "$project"
cp "$ROOT/tests/fixtures/trust/Model.lean" "$ROOT/tests/fixtures/trust/Proof.lean" \
   "$ROOT/tests/fixtures/trust/Assumptions.txt" "$project/"
cp "$out/rollback.wasm" "$cap/consume.bir" "$cap/capture.json" "$project/"
"$LEAN" --version > "$project/lean-version.txt"

python3 - "$project" <<'PY'
import hashlib, json, sys
from pathlib import Path
project = Path(sys.argv[1])
sha = lambda name: hashlib.sha256((project / name).read_bytes()).hexdigest()
def descriptor(target, artifact, statement, source_line):
    return {
        "version": 1, "property_id": "ledger-transitions", "profile": "development",
        "target": target, "target_digest": sha(artifact),
        "specification_sha256": sha("Model.lean"), "assumptions_sha256": sha("Assumptions.txt"),
        "entrypoints": ["debit"], "functions": [{
            "id": "debit", "operations": [{
                "id": "anchor", "kind": "arithmetic",
                "source": {"path": artifact, "line": source_line, "column": 1},
                "bound": None, "callee": None, "contract": None, "premises": [], "dependencies": []}]}],
        "statement_bindings": [
            {"goal_id": "ledger-transitions/%s/debit/anchor/arithmetic" % target,
             "statement": statement}],
    }
(project / "descriptor-bir.json").write_text(json.dumps(
    descriptor("bir", "consume.bir", "debitOrder", 4)))
(project / "descriptor-wasm.json").write_text(json.dumps(
    descriptor("wasm", "rollback.wasm", "rollbackKeeps", 3)))
PY

# One receipt per target, each with its own expected theorem and symbol.
for target in bir wasm; do
    case $target in
        bir)  statement=debitOrder;     symbol=debit_projection ;;
        wasm) statement=rollbackKeeps;  symbol=rollback_projection ;;
    esac
    (cd "$project" && "$LEAN" --run "$ROOT/lean/Obligations/Generate.lean" \
        descriptor-$target.json > obligations-$target.json) || fail "obligation generation ($target)"
    "$cli" proof check --project "$project" --report obligations-$target.json \
        --goal "ledger-transitions/$target/debit/anchor/arithmetic" --statement "$statement" \
        --specification Model.lean --mode manual --assistance human --proof Proof.lean \
        --proof-symbol "$symbol" > "$project/$target-proof.json" \
        || { cat "$project/$target-proof.json" >&2; fail "proof check ($target)"; }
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
    node("bir.proof", "proof", "Kernel-checked debit projection", "proved", "bir-proof.json",
         ("specification",)),
    node("wasm.root", "artifact", "Compiled rollback dispatch", "checked", "rollback.wasm",
         ("specification", "wasm.proof", "replay.sources", "wasm.mapping", "provider", "lean.tool")),
    node("wasm.proof", "proof", "Kernel-checked rollback projection", "proved", "wasm-proof.json",
         ("specification",)),
    node("replay.sources", "check", "Kernel replay sources", "checked", "Proof.lean", ("specification",)),
    node("bir.mapping", "manual-mapping", "Manual BIR correspondence", "assumed"),
    node("wasm.mapping", "manual-mapping", "Manual module correspondence", "assumed"),
    node("bir.tool", "tool", "Paired compiler identity from the capture record", "checked", "capture.json"),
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
tools = {"tools": [{"name": "lean", "path": shutil.which("lean"),
                    "note": "recipient obtains the pinned Lean release independently"},
                   {"name": "paired-compiler", "path": os.environ["CAPTURE_COMPILER"],
                    "note": "recipient obtains the pinned paired compiler independently"}]}
(project / "bundle-tools.json").write_text(json.dumps(tools) + "\n")

# The fixture OWNER RECORD: the authority that approved this exact
# specification and assumptions pair for the property (schema approval-v1).
owner = {"version": 1, "property_id": "ledger-transitions",
         "specification_sha256": sha("Model.lean"),
         "assumptions_sha256": sha("Assumptions.txt"),
         "approved_by": "fixture-owner", "decision_ref": "issue-49 fixture owner approval"}
(project / "owner-approval.json").write_text(json.dumps(owner, indent=2, sort_keys=True) + "\n")
print("reference project assembled (bir=debitOrder, wasm=rollbackKeeps)")
PY

for target in bir wasm; do
    "$cli" trust "$project" trust.json ledger-transitions "$target" > "$out/trust-$target.json.out" \
        || { cat "$out/trust-$target.json.out" >&2; fail "assembled trust graph rejected ($target)"; }
done

# --- create + product-side check: one bundle per target ----------------------
"$cli" bundle create "$project" trust.json ledger-transitions bir "$out/bundle-bir" > "$out/create-bir.json" \
    || { cat "$out/create-bir.json" >&2; fail "bundle create (bir)"; }
"$cli" bundle check "$out/bundle-bir" > "$out/check-bir.json" \
    || { cat "$out/check-bir.json" >&2; fail "bundle check on the pristine bir bundle"; }
"$cli" bundle create "$project" trust.json ledger-transitions wasm "$out/bundle" > "$out/create.json" \
    || { cat "$out/create.json" >&2; fail "bundle create (wasm)"; }
"$cli" bundle check "$out/bundle" > "$out/check.json" \
    || { cat "$out/check.json" >&2; fail "bundle check on the pristine wasm bundle"; }

# --- measured runtime outputs against the Lean model -------------------------
# BIR: the captured debit evaluator vs the model's debit at the reference
# points. WASM: wasmtime on the compiled dispatch vs the model's dispatch.
model() { "$LEAN" --run "$project/Model.lean" "$@"; }
runtime="$out/runtime.json"
python3 - "$project" "$CAPTURE_COMPILER" "$wasmtime" "$LEAN" "$runtime" <<'PYRUNTIME'
import json, subprocess, sys
from pathlib import Path
project, evaluator, wasmtime, lean, runtime = sys.argv[1:6]
project = Path(project)
def run(cmd):
    proc = subprocess.run(cmd, capture_output=True, text=True)
    output = proc.stdout.strip()
    if proc.returncode != 0 or not output:
        raise SystemExit(f"runtime probe failed ({proc.returncode}): {proc.stderr.strip()}")
    return output
def model(*args):
    return run([lean, "--run", str(project / "Model.lean"), *args])
report = {"bir": {}, "wasm": {}}
for a, c in ((10, 3), (7, 2), (3, 10)):
    expected = model("debit", str(a), str(c))
    actual = run([evaluator, "--vialcheck-bir", str(project / "consume.bir"), "consume", str(a), str(c)])
    report["bir"]["consume %d %d" % (a, c)] = {
        "model": expected, "artifact": actual, "match": expected == actual}
for tag, available in ((7, 10), (4, 10)):
    expected = model("dispatch", str(tag), str(available))
    actual = run([wasmtime, "run", "--invoke", "dispatch", str(project / "rollback.wasm"),
                  str(tag), str(available)])
    report["wasm"]["dispatch %d %d" % (tag, available)] = {
        "model": expected, "artifact": actual, "match": expected == actual}
Path(runtime).write_text(json.dumps(report, indent=2) + "\n")
print("runtime probes:", json.dumps({t: {n: p["match"] for n, p in probes.items()}
                                     for t, probes in report.items()}))
PYRUNTIME

python3 - "$runtime" <<'PY' || fail "measured runtime mismatch"
import json, sys
runtime = json.load(open(sys.argv[1]))
for target, probes in runtime.items():
    for name, probe in probes.items():
        assert probe["match"] is True, (target, name, probe)
print("measured runtime: BIR evaluator and wasmtime agree with the Lean model at every probe")
PY

# --- the reconstructed recipient checker, per target --------------------------
# Each replay re-hashes the members, re-derives the trust bindings and
# replays the kernel on the bundled specification and proof with the target's
# own expected theorem and symbol. The outcome is written as evidence:
# {"kernel_replay": "accepted" | "rejected"}, never assumed.
replay_bundle() {  # bundle-dir target statement symbol result-json
    local dir=$1 target=$2 statement=$3 symbol=$4 result=$5
    python3 - "$dir" "$target" "$statement" "$symbol" "$result" "$LEAN" <<'PY' || fail "independent replay ($target)"
import hashlib, json, subprocess, sys, tempfile
from pathlib import Path
bundle, target, statement, symbol, result, lean = sys.argv[1:7]
bundle = Path(bundle)
sha = lambda p: hashlib.sha256(Path(p).read_bytes()).hexdigest()
manifest = json.loads((bundle / "bundle.json").read_text())
assert manifest["attestations"] == [] and manifest["policy_input"] == ""
assert manifest["target"] == target
for member in manifest["members"]:
    assert sha(bundle / member["stored"]) == member["sha256"], member
graph = json.loads(next(bundle / m["stored"] for m in manifest["members"]
                        if m["role"] == "trust-graph").read_bytes())
root, = [r for r in graph["roots"] if r["target"] == target]
assert root["artifact_sha256"] == manifest["root_artifact_sha256"]
receipt = json.loads(next(bundle / m["stored"] for m in manifest["members"]
                          if m["role"] == "proof-receipt").read_bytes())
assert receipt["status"] == "proved"
assert receipt["goal"]["target_digest"] == manifest["root_artifact_sha256"]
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
    "root_artifact_sha256": manifest["root_artifact_sha256"],
    "lean_stdout_tail": proc.stdout[-200:]}, indent=2) + "\n")
print("independent replay (%s): kernel %s" % (target, "accepted" if accepted else "rejected"))
PY
}
replay_bundle "$out/bundle-bir"  bir  debitOrder     debit_projection     "$out/replay-bir.json"
replay_bundle "$out/bundle"      wasm rollbackKeeps  rollback_projection  "$out/replay-wasm.json"

# --- owner approval, obtained from the product command -----------------------
# Approved: the fixture owner record binds this exact specification and
# assumptions pair. Missing owner: no record supplied. Bound-but-unapproved:
# a record whose digests no longer match (a drifted specification).
approval="$out/approval.json"
set +e
"$cli" spec check-approval --project "$project" --source Model.lean \
    --assumptions Assumptions.txt --property ledger-transitions \
    --approval owner-approval.json --profile release > "$approval" 2>&1
approved_rc=$?
"$cli" spec check-approval --project "$project" --source Model.lean \
    --assumptions Assumptions.txt --property ledger-transitions \
    --profile release > "$out/approval-missing.json" 2>&1
missing_owner_rc=$?
cp "$project/Model.lean" "$out/Model.lean.bak"
printf '\n-- drifted after the owner approved\n' >> "$project/Model.lean"
"$cli" spec check-approval --project "$project" --source Model.lean \
    --assumptions Assumptions.txt --property ledger-transitions \
    --approval owner-approval.json --profile release > "$out/approval-drifted.json" 2>&1
drifted_rc=$?
cp "$out/Model.lean.bak" "$project/Model.lean"
set -e
python3 - "$approval" "$out/approval-missing.json" "$out/approval-drifted.json" \
    "$approved_rc" "$missing_owner_rc" "$drifted_rc" <<'PY' || fail "owner approval derivation"
import json, sys
approved = json.loads(open(sys.argv[1]).read())
missing = json.loads(open(sys.argv[2]).read())
drifted = json.loads(open(sys.argv[3]).read())
assert int(sys.argv[4]) == 0 and approved["decision"]["status"] == "approved", approved
assert int(sys.argv[5]) == 1 and missing["decision"]["status"] == "provisional", missing
assert int(sys.argv[6]) == 1 and drifted["decision"]["status"] == "provisional", drifted
print("owner approval: approved record binds; missing owner and drifted record stay provisional")
PY

# --- mutation controls on the wasm bundle ------------------------------------
mutate_check_fails() {  # name dir expected-substring
    local name=$1 dir=$2 needle=$3
    set +e
    "$cli" bundle check "$dir" > "$out/mut-$name.json" 2>&1
    local rc=$?
    set -e
    [ "$rc" -eq 2 ] || { echo "mutation $name: rc=$rc (expected 2)" >&2; cat "$out/mut-$name.json" >&2; fail "mutation $name"; }
    grep -Fq "$needle" "$out/mut-$name.json" || { cat "$out/mut-$name.json" >&2; fail "mutation $name diagnostic"; }
    echo "mutation $name: prevented ($needle)"
}

# Control 1: substitute a DIFFERENT VALID wasm module.
rm -rf "$out/bundle-substitute"; cp -R "$out/bundle" "$out/bundle-substitute"
wasm-tools parse "$ROOT/tests/fixtures/ledger/Terminal.wat" -o "$out/terminal-ledger.wasm"
cp "$out/terminal-ledger.wasm" "$out/bundle-substitute/members/root-artifact__rollback.wasm"
mutate_check_fails substitute "$out/bundle-substitute" "digest mismatch: members/root-artifact__rollback.wasm"

# Control 2: remove a proof.
rm -rf "$out/bundle-missing"; cp -R "$out/bundle" "$out/bundle-missing"
rm "$out/bundle-missing/members/wasm.proof__wasm-proof.json"
mutate_check_fails missing "$out/bundle-missing" "missing or unreadable: members/wasm.proof__wasm-proof.json"

# Control 3: weaker theorem — the kernel replay must reject it (digests re-pinned).
rm -rf "$out/bundle-weaker"; cp -R "$out/bundle" "$out/bundle-weaker"
python3 - "$out/bundle-weaker" <<'PY'
import hashlib, json, sys
from pathlib import Path
bundle = Path(sys.argv[1])
member_path = bundle / "members" / "replay.sources__Proof.lean"
member_path.write_text("theorem rollback_projection : rollbackKeeps := by sorry\n")
manifest = json.loads((bundle / "bundle.json").read_text())
for member in manifest["members"]:
    if member["stored"] == "members/replay.sources__Proof.lean":
        member["sha256"] = hashlib.sha256(member_path.read_bytes()).hexdigest()
(bundle / "bundle.json").write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
PY
set +e
"$cli" bundle check "$out/bundle-weaker" > "$out/mut-weaker-product.json" 2>&1
weaker_product_rc=$?
set -e
replay_bundle "$out/bundle-weaker" wasm rollbackKeeps rollback_projection "$out/replay-weaker.json"
python3 - "$out/replay-weaker.json" <<'PY' || fail "weaker-theorem replay control"
import json, sys
r = json.load(open(sys.argv[1]))
assert r["kernel_replay"] == "rejected", r
print("mutation weaker-theorem: prevented by kernel replay (rejected theorem named: rollbackKeeps/rollback_projection)")
PY

# --- evidence-derived decisions (2.6-09) --------------------------------------
# All observations are derived from the artifacts above; nothing hardcoded,
# no forced verdicts. The policy CLI runs OUTSIDE the bundle.
python3 - "$out" "$cli" > "$out/decisions.log" <<'PY'
import json, subprocess, sys
from pathlib import Path
out, cli = Path(sys.argv[1]), sys.argv[2]

def load(path):
    return json.loads(Path(path).read_text())

def verified_contracts(bundle, check):
    assert check["ok"] is True
    graph_member, = [m for m in check["members"] if m["role"] == "trust-graph"]
    graph = load(bundle / graph_member["stored"])
    bound_nodes = {m["node"] for m in check["members"]}
    return [node["status"] for node in graph["nodes"]
            if node["kind"] == "contract" and node["id"] in bound_nodes]

def derive(runtime, replay_bir, replay_wasm, approval, required_roots):
    """Derive the six observations from evidence only."""
    # runtime: every runtime probe that could be measured matched the model.
    measured = [probe["match"] for target in runtime.values() for probe in target.values()]
    runtime_ok = all(measured) and len(measured) > 0
    # proof states: accepted -> proved; kernel rejected -> rejected_proof;
    # no replay evidence for a required target -> missing.
    def proof_state(replay, required):
        if not required:
            return "missing"
        if replay is None:
            return "missing"
        return "proved" if replay["kernel_replay"] == "accepted" else "rejected_proof"
    bir_proof = proof_state(replay_bir, "bir" in required_roots)
    wasm_goal = proof_state(replay_wasm, "wasm" in required_roots)
    # approval: the owner record approved this exact specification pair.
    specification_approved = approval["decision"]["status"] == "approved"
    # coverage: conservative — every required root must be bundle-checked ok.
    coverage_known = all(required_roots.values()) if required_roots else False
    # Missing or unverified contract evidence remains assumed.
    contract_assumed = not coverage_known or any(
        not contracts[target] or any(status != "checked" for status in contracts[target])
        for target in required_roots)
    return {"runtime_ok": runtime_ok, "bir_proof": bir_proof, "wasm_goal": wasm_goal,
            "specification_approved": specification_approved,
            "contract_assumed": contract_assumed, "coverage_known": coverage_known}

def decide(label, observations):
    path = out / ("obs-%s.json" % label)
    path.write_text(json.dumps(observations))
    row = {}
    for policy in ("development", "release"):
        proc = subprocess.run([cli, "policy", "decide", str(path), policy],
                              capture_output=True, text=True)
        assert proc.returncode in (0, 1), (label, policy, proc.returncode, proc.stderr)
        try:
            row[policy] = json.loads(proc.stdout)
        except ValueError:
            raise SystemExit("policy decide output not JSON for %s/%s: %r"
                             % (label, policy, proc.stdout[:200]))
        row[policy + "_exit"] = proc.returncode
    return row

runtime = load(out / "runtime.json")
replay_wasm = load(out / "replay-wasm.json")
replay_bir = load(out / "replay-bir.json")
approval = load(out / "approval.json")
checks = {"bir": load(out / "check-bir.json"), "wasm": load(out / "check.json")}
checked = {target: check["ok"] for target, check in checks.items()}
contracts = {"bir": verified_contracts(out / "bundle-bir", checks["bir"]),
             "wasm": verified_contracts(out / "bundle", checks["wasm"])}

decisions = {}

# Scenario 1 — full evidence: both replays accepted, approval approved.
decisions["full-evidence"] = {
    "observations": derive(runtime, replay_bir, replay_wasm, approval, checked),
    "decisions": decide("full", derive(runtime, replay_bir, replay_wasm, approval, checked))}

# Scenario 2 — WASM-only input: the BIR target is MISSING (no replay
# evidence and no checked root), not rejected or proved. Other inputs unchanged.
decisions["bir-missing"] = {
    "observations": derive(runtime, None, replay_wasm, approval, {"bir": False, "wasm": True}),
    "decisions": decide("bir-missing", derive(runtime, None, replay_wasm, approval, {"bir": False, "wasm": True}))}

# Scenario 3 — a real rejected target: the wasm kernel replay REJECTED the
# weaker theorem; the bir target stays proved. Only that target is rejected.
replay_rejected = load(out / "replay-weaker.json")
assert replay_rejected["kernel_replay"] == "rejected"
decisions["wasm-rejected"] = {
    "observations": derive(runtime, replay_bir, replay_rejected, approval, checked),
    "decisions": decide("wasm-rejected", derive(runtime, replay_bir, replay_rejected, approval, checked))}

# Scenario 4 — approved vs missing owner, other inputs unchanged.
missing_owner = load(out / "approval-missing.json")
decisions["owner-missing"] = {
    "observations": derive(runtime, replay_bir, replay_wasm, missing_owner, checked),
    "decisions": decide("owner-missing", derive(runtime, replay_bir, replay_wasm, missing_owner, checked))}
drifted_owner = load(out / "approval-drifted.json")
decisions["owner-bound-unapproved"] = {
    "observations": derive(runtime, replay_bir, replay_wasm, drifted_owner, checked),
    "decisions": decide("owner-drifted", derive(runtime, replay_bir, replay_wasm, drifted_owner, checked))}

(out / "decisions.json").write_text(json.dumps(decisions, indent=2) + "\n")
for name, entry in decisions.items():
    dev = entry["decisions"]["development"]
    rel = entry["decisions"]["release"]
    print("scenario %-22s dev=%s/%s(%d) rel=%s/%s(%d) causes=%s" % (
        name, dev["verdict"], dev["certification"], entry["decisions"]["development_exit"],
        rel["verdict"], rel["certification"], entry["decisions"]["release_exit"], dev["causes"]))
PY

# --- final assertions ---------------------------------------------------------
python3 - "$out" <<'PY'
import json, sys
from pathlib import Path
out = Path(sys.argv[1])
create = json.loads((out / "create.json").read_text())
assert create["interface"] == "vialcheck.bundle.v1"
assert create["attestations"] == [] and create["policy_input"] == ""
assert create["specification_sha256"] and create["assumptions_sha256"]
roles = {m["role"] for m in create["members"]}
assert {"trust-graph", "artifact", "specification", "proof-receipt", "evidence", "tool-record"} <= roles, roles
assert create["external_tools"] and create["external_tools"][0]["name"] == "lean"
check = json.loads((out / "check.json").read_text())
assert check["ok"] is True and check["proof_receipts"] == ["wasm.proof"], check
assert check["attestations_present"] is False and check["policy_input"] == ""
create_bir = json.loads((out / "create-bir.json").read_text())
assert create_bir["target"] == "bir" and create_bir["root_artifact"] == "consume.bir"
assert create_bir["specification_sha256"] == create["specification_sha256"]
check_bir = json.loads((out / "check-bir.json").read_text())
assert check_bir["ok"] is True and check_bir["proof_receipts"] == ["bir.proof"]
# Each target replays its OWN expected theorem.
for target, statement in (("bir", "debitOrder"), ("wasm", "rollbackKeeps")):
    replay = json.loads((out / ("replay-%s.json" % target)).read_text())
    assert replay["kernel_replay"] == "accepted" and replay["target"] == target
    assert replay["specification_sha256"] == create["specification_sha256"]
    obligations = json.loads((out / "project" / ("obligations-%s.json" % target)).read_text())
    bound = {g["statement"] for g in obligations["goals"] if g.get("statement")}
    assert bound == {statement}, (target, bound)
# The derived decisions, as observed:
decisions = json.loads((out / "decisions.json").read_text())
full = decisions["full-evidence"]
assert full["observations"] == {"runtime_ok": True, "bir_proof": "proved", "wasm_goal": "proved",
                                "specification_approved": True, "contract_assumed": True,
                                "coverage_known": True}, full["observations"]
assert full["decisions"]["development"]["verdict"] == "pass"
assert full["decisions"]["development"]["certification"] == "incomplete"
assert full["decisions"]["development"]["causes"] == ["contract-assumed"]
assert full["decisions"]["release"]["verdict"] == "fail"
assert full["decisions"]["release"]["certification"] == "incomplete"
bir_missing = decisions["bir-missing"]
assert bir_missing["observations"]["bir_proof"] == "missing", bir_missing["observations"]
assert bir_missing["observations"]["wasm_goal"] == "proved"
for policy in ("development", "release"):
    d = bir_missing["decisions"][policy]
    assert d["verdict"] == "fail" and d["certification"] == "blocked", (policy, d)
    assert "bir-proof:missing" in d["causes"], d
wasm_rejected = decisions["wasm-rejected"]
assert wasm_rejected["observations"]["wasm_goal"] == "rejected_proof"
assert wasm_rejected["observations"]["bir_proof"] == "proved"
for policy in ("development", "release"):
    d = wasm_rejected["decisions"][policy]
    assert d["verdict"] == "fail" and d["certification"] == "blocked", (policy, d)
    assert "wasm-goal:rejected_proof" in d["causes"], d
for name in ("owner-missing", "owner-bound-unapproved"):
    entry = decisions[name]
    assert entry["observations"]["specification_approved"] is False, entry["observations"]
    for policy in ("development", "release"):
        d = entry["decisions"][policy]
        assert d["verdict"] == "fail" and d["certification"] == "blocked", (name, policy, d)
        assert "specification-provisional" in d["causes"], (name, d)
print("bundle: both target bundles bind exact bytes with their own theorems;")
print("decisions are derived from measured runtime, replays, owner approval and")
print("checked roots — reported as observed, reserved fields untouched")
PY

if [ -n "${VIALCHECK_KEEP_OUT:-}" ]; then
    echo "bundle output preserved at: $out"
fi
echo "BUNDLE ACCEPTANCE VERIFIED"
