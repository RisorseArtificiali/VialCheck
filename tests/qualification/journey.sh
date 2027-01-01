#!/usr/bin/env bash
# The issue 57 journey harness: assemble the independently ready clean
# user stages with real public commands and inputs, run ONE actual clean
# Linux user journey that carries the real artifact, specification,
# assumptions, approval and receipt digests from import through the
# controls to the recipient replay, record the exact missing final
# inputs, and keep the integrated journey UNQUALIFIED.
#
# Each stage invokes an existing public acceptance verifier unchanged —
# the journey adds no simulation and no shortcuts. The single-journey
# flow then walks one clean user project through the shipped commands
# itself: no stage exit stands in for another step's identity, every
# digest equality in the record is measured on that project's own
# outputs. The record document carries the exact stage commands, their
# exit codes, the digest threads, the controls' real outcomes and the
# pending links.
#
# Usage: journey.sh OUT_DIR
# Prerequisites are the union of the stage verifiers' documented
# prerequisites: blood with BLOOD_STD_STORE, wasm-tools, Lean 4 (LEAN),
# python3, wasmtime, the paired capture toolchain (CAPTURE_COMPILER,
# CAPTURE_CLANG, CAPTURE_STD_STORE, CAPTURE_COMPILER_SHA256) and
# ENDIVE_JARS. See docs/qualification/journey.md.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

LEAN=${LEAN:-lean}
WASMTIME_BIN=${WASMTIME:-wasmtime}
out=$1
mkdir -p "$out"
out=$(cd "$out" && pwd)

fail() { echo "journey: FAIL $1" >&2; exit 1; }

command -v blood >/dev/null || fail "blood not found in PATH"
: "${BLOOD_STD_STORE:?BLOOD_STD_STORE is required}"
command -v wasm-tools >/dev/null || fail "wasm-tools not found in PATH"
command -v python3 >/dev/null || fail "python3 not found in PATH"
command -v "$LEAN" >/dev/null || fail "LEAN executable not found: $LEAN"
: "${CAPTURE_COMPILER:?CAPTURE_COMPILER is required}"
: "${CAPTURE_STD_STORE:?CAPTURE_STD_STORE is required}"
: "${CAPTURE_CLANG:?CAPTURE_CLANG is required}"
: "${CAPTURE_COMPILER_SHA256:?CAPTURE_COMPILER_SHA256 is required}"
command -v "$WASMTIME_BIN" >/dev/null || fail "WASMTIME executable not found: $WASMTIME_BIN"
# The capture build runs under "env -i PATH=<CAPTURE_CLANG dir>:/usr/bin:/bin";
# wasm-ld must resolve there or the inner build fails silently with exit 10.
if ! env -i PATH="$(dirname -- "$CAPTURE_CLANG"):/usr/bin:/bin" sh -c 'command -v wasm-ld >/dev/null 2>&1'; then
    fail "wasm-ld is not visible to the capture clean environment (see docs/reference/capture.md)"
fi
unset PYTHONOPTIMIZE

# Stage identification: the exact revision and host this journey runs on.
git_sha=$(git -C "$ROOT" rev-parse HEAD)
arch=$(uname -m)
system=$(uname -s)
lean_version=$("$LEAN" --version 2>&1 | head -1) || lean_version="unavailable"
blood_version=$(blood --version 2>&1 | head -1) || blood_version="unavailable"

record="$out/journey-record.json"
stage_exit() { # stage_name verifier_path
    local name=$1 path=$2 log="$out/stage-$1.log" rc=0
    set +e
    bash "$path" "$out/stage-$1" >"$log" 2>&1
    rc=$?
    set -e
    printf '{"stage":"%s","verifier":"%s","exit":%d,"log":"stage-%s.log"}\n' \
        "$name" "${path#"$ROOT"/}" "$rc" "$name"
}

{
echo "["
first=1
for stage in import skills bundle invalidate watch progress baseline performance e14; do
    [ "$first" -eq 1 ] || echo ","
    first=0
    case $stage in
        import)     stage_exit "$stage" "$ROOT/tests/acceptance/import/verify.sh" ;;
        skills)     stage_exit "$stage" "$ROOT/tests/acceptance/skills/verify.sh" ;;
        bundle)     stage_exit "$stage" "$ROOT/tests/acceptance/bundle/verify.sh" ;;
        invalidate) stage_exit "$stage" "$ROOT/tests/acceptance/invalidate/verify.sh" ;;
        watch)      stage_exit "$stage" "$ROOT/tests/acceptance/watch/verify.sh" ;;
        progress)   stage_exit "$stage" "$ROOT/tests/acceptance/progress/verify.sh" ;;
        baseline)   stage_exit "$stage" "$ROOT/tests/acceptance/baseline/verify.sh" ;;
        performance) stage_exit "$stage" "$ROOT/tests/acceptance/performance/verify.sh" ;;
        e14)        stage_exit "$stage" "$ROOT/tests/acceptance/e14/verify.sh" ;;
    esac
done
echo "]"
} > "$out/stages.jsonl"

# --- The one actual clean Linux user journey --------------------------------
# A single clean user project built from public checkout inputs walks the
# shipped commands end to end: import, weak-proposal review and refusal,
# corrected review and owner approval, kernel-checked proof obligations
# for both targets, the trust graph, the two distributed bundles, measured
# runtime probes, the three affected-failure controls and a recipient
# replay on a separate clean installation. The real digests observed at
# each step are threaded and asserted equal; see flow-record.json.

flow="$out/flow"
mkdir -p "$flow"

# The user toolchain and the two target artifacts, from the documented
# public procedures (the same ones the stage verifiers exercise).
sh "$ROOT/build.sh" "$flow/bin" >"$flow/build.log" 2>&1 || { cat "$flow/build.log" >&2; fail "flow: CLI build"; }
cli="$flow/bin/vialcheck"
exporter="$flow/capture_cli"
(cd "$ROOT/frontends/blood" && blood --all-errors build --dev capture_cli.main -o "$exporter") \
    >"$flow/exporter.log" 2>&1 || { cat "$flow/exporter.log" >&2; fail "flow: exporter build"; }
cap="$flow/capture"
"$exporter" "$CAPTURE_COMPILER" "$CAPTURE_CLANG" "$CAPTURE_STD_STORE" \
    "$ROOT/frontends/blood/examples/budget" budget minimal "$cap" \
    "$CAPTURE_COMPILER_SHA256" "(u32,u32) to u64" >"$flow/capture.log" 2>&1 \
    || { cat "$flow/capture.log" >&2; fail "flow: BIR capture"; }
wasm-tools parse "$ROOT/tests/fixtures/trust/Rollback.wat" -o "$flow/rollback.wasm"

# The clean user project: public inputs only, nothing from this run.
project="$flow/user-project"
mkdir -p "$project/proposals" "$project/evidence" "$project/tests"
cp "$ROOT/tests/fixtures/trust/Model.lean" "$ROOT/tests/fixtures/trust/Proof.lean" \
   "$ROOT/tests/fixtures/trust/Assumptions.txt" "$project/"
cp "$cap/consume.bir" "$cap/capture.json" "$project/"
cp "$flow/rollback.wasm" "$project/"
"$LEAN" --version > "$project/lean-version.txt"
cp "$ROOT/tests/import/cases.blood" "$project/tests/cases.blood"

spec_sha=$(sha256sum "$project/Model.lean" | cut -d' ' -f1)
assumptions_sha=$(sha256sum "$project/Assumptions.txt" | cut -d' ' -f1)
bir_sha=$(sha256sum "$project/consume.bir" | cut -d' ' -f1)
wasm_sha=$(sha256sum "$project/rollback.wasm" | cut -d' ' -f1)

# 1. Import the public Blood tests into the user project (real command,
#    real report; the scenario ids and the exclusion are recorded).
"$cli" import tests --project "$project" --source tests/cases.blood \
    > "$project/evidence/import.json" || fail "flow: import tests"

# 2. The weak proposal: a silently weakened premise pair. The review
#    exposes it through its presentation; the owner gate refuses it.
sed 's/uses tag 7 and preserves the available amount/uses tag 7 and may lose one unit of the available amount/' \
    "$project/Assumptions.txt" > "$project/proposals/weak-assumptions.txt"
cp "$project/Model.lean" "$project/proposals/weak-statement.lean"
printf '\n-- weak proposal: the rollback handler may return less than the available amount\n' \
    >> "$project/proposals/weak-statement.lean"
{
    echo '-- Example: dispatch 7 10 returns 10 and dispatch 4 10 returns 11 under both proposals'
    echo '-- Vacuity: under the weak premise the rollback handler may lose one unit, so rollbackKeeps no longer bounds the result'
    echo '-- Edge case: an unknown tag returns 0 in the model and -1 in the artifact under the weak premise'
    cat "$ROOT/tests/fixtures/trust/Proof.lean"
} > "$project/evidence/weak-review.lean"
{
    echo '-- Example: debit 10 3 and dispatch 7 10 reproduce the model values on both artifacts'
    echo '-- Edge case: a cost equal to the available amount keeps the result at the base'
    cat "$ROOT/tests/fixtures/trust/Proof.lean"
} > "$project/evidence/corrected-review.lean"

lean_bin=$(command -v "$LEAN")
"$cli" spec review --lean "$lean_bin" --project "$project" --source proposals/weak-statement.lean \
    --assumptions proposals/weak-assumptions.txt --evidence evidence/weak-review.lean \
    --property ledger-transitions --origin agent > "$project/evidence/weak-review.json" \
    || fail "flow: weak proposal review"
"$cli" spec review --lean "$lean_bin" --project "$project" --source Model.lean \
    --assumptions Assumptions.txt --prior-assumptions proposals/weak-assumptions.txt \
    --evidence evidence/corrected-review.lean --property ledger-transitions \
    > "$project/evidence/corrected-review.json" || fail "flow: corrected review"

# The owner record binds this exact specification and assumptions pair
# (approval-v1, the documented schema the product itself enforces).
python3 - "$project" "$spec_sha" "$assumptions_sha" "$git_sha" <<'PY'
import json, sys
from pathlib import Path
project = Path(sys.argv[1])
spec_sha, assumptions_sha, revision = sys.argv[2:5]
owner = {"version": 1, "property_id": "ledger-transitions",
         "specification_sha256": spec_sha, "assumptions_sha256": assumptions_sha,
         "approved_by": "journey-owner",
         "decision_ref": "issue-57 journey owner approval at candidate %s" % revision}
(project / "owner-approval.json").write_text(json.dumps(owner, indent=2, sort_keys=True) + "\n")
PY

set +e
"$cli" spec check-approval --project "$project" --source proposals/weak-statement.lean \
    --assumptions proposals/weak-assumptions.txt --property ledger-transitions \
    --approval owner-approval.json --profile release > "$project/evidence/gate-weak.json"
gate_weak_rc=$?
"$cli" spec check-approval --project "$project" --source Model.lean \
    --assumptions Assumptions.txt --property ledger-transitions \
    --approval owner-approval.json --profile release > "$project/evidence/approval.json"
approval_rc=$?
# Control: a silently added premise must not pass the release gate.
cp "$project/Assumptions.txt" "$project/proposals/silent-premises.txt"
printf '%s\n' 'The environment is deterministic.' >> "$project/proposals/silent-premises.txt"
"$cli" spec check-approval --project "$project" --source Model.lean \
    --assumptions proposals/silent-premises.txt --property ledger-transitions \
    --approval owner-approval.json --profile release > "$project/evidence/control-silent-premise.json"
silent_premise_rc=$?
set -e

# 3. Kernel-checked proof obligations for both targets, bound to the
#    exact artifact digests (the #33 reference procedures).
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

for target in bir wasm; do
    case $target in
        bir)  statement=debitOrder;     symbol=debit_projection ;;
        wasm) statement=rollbackKeeps;  symbol=rollback_projection ;;
    esac
    (cd "$project" && "$LEAN" --run "$ROOT/lean/Obligations/Generate.lean" \
        descriptor-$target.json > obligations-$target.json) || fail "flow: obligation generation ($target)"
    "$cli" proof check --project "$project" --report obligations-$target.json \
        --goal "ledger-transitions/$target/debit/anchor/arithmetic" --statement "$statement" \
        --specification Model.lean --mode manual --assistance human --proof Proof.lean \
        --proof-symbol "$symbol" > "$project/$target-proof.json" \
        || { cat "$project/$target-proof.json" >&2; fail "flow: proof check ($target)"; }
done

# 4. The trust graph and the two distributed bundles.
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
PY

for target in bir wasm; do
    "$cli" trust "$project" trust.json ledger-transitions "$target" > "$flow/trust-$target.json" \
        || { cat "$flow/trust-$target.json" >&2; fail "flow: trust graph ($target)"; }
done
"$cli" bundle create "$project" trust.json ledger-transitions bir "$flow/bundle-bir" > "$flow/create-bir.json" \
    || { cat "$flow/create-bir.json" >&2; fail "flow: bundle create (bir)"; }
"$cli" bundle check "$flow/bundle-bir" > "$flow/check-bir.json" \
    || { cat "$flow/check-bir.json" >&2; fail "flow: bundle check (bir)"; }
"$cli" bundle create "$project" trust.json ledger-transitions wasm "$flow/bundle-wasm" > "$flow/create-wasm.json" \
    || { cat "$flow/create-wasm.json" >&2; fail "flow: bundle create (wasm)"; }
"$cli" bundle check "$flow/bundle-wasm" > "$flow/check-wasm.json" \
    || { cat "$flow/check-wasm.json" >&2; fail "flow: bundle check (wasm)"; }

# 5. Measured runtime outputs against the Lean model on this project's
#    own artifacts.
python3 - "$project" "$CAPTURE_COMPILER" "$WASMTIME_BIN" "$LEAN" "$flow/runtime.json" <<'PYRUNTIME'
import json, subprocess, sys
from pathlib import Path
project, evaluator, wasmtime, lean, runtime = sys.argv[1:6]
project = Path(project)
def run(cmd):
    proc = subprocess.run(cmd, capture_output=True, text=True)
    output = proc.stdout.strip()
    if proc.returncode != 0 or not output:
        raise SystemExit("runtime probe failed (%d): %s" % (proc.returncode, proc.stderr.strip()))
    return output
def model(*args):
    return run([lean, "--run", str(project / "Model.lean"), *args])
report = {"bir": {}, "wasm": {}}
for a, c in ((10, 3), (7, 2)):
    expected = model("debit", str(a), str(c))
    actual = run([evaluator, "--vialcheck-bir", str(project / "consume.bir"), "consume", str(a), str(c)])
    report["bir"]["consume %d %d" % (a, c)] = {"model": expected, "artifact": actual, "match": expected == actual}
for tag, available in ((7, 10), (4, 10)):
    expected = model("dispatch", str(tag), str(available))
    actual = run([wasmtime, "run", "--invoke", "dispatch", str(project / "rollback.wasm"),
                  str(tag), str(available)])
    report["wasm"]["dispatch %d %d" % (tag, available)] = {"model": expected, "artifact": actual, "match": expected == actual}
Path(runtime).write_text(json.dumps(report, indent=2) + "\n")
PYRUNTIME

# 6. The substituted-module control on this journey's own wasm bundle.
rm -rf "$flow/bundle-substituted"
cp -R "$flow/bundle-wasm" "$flow/bundle-substituted"
wasm-tools parse "$ROOT/tests/fixtures/ledger/Terminal.wat" -o "$flow/terminal-ledger.wasm"
cp "$flow/terminal-ledger.wasm" "$flow/bundle-substituted/members/root-artifact__rollback.wasm"
set +e
"$cli" bundle check "$flow/bundle-substituted" > "$project/evidence/control-substituted.json" 2>&1
substituted_rc=$?
set -e

# 7. The missing-response control: the reference progress audit that a
#    stalled trace (a pending effect that never receives its reply or
#    timeout) keeps the outcome pending and exposes exactly the fairness
#    premise, compiled and proved by this journey's own Lean run.
ref="$flow/reference-lean"
mkdir -p "$ref"
for module in Ledger Effects Resume Progress; do
    cp "$ROOT/lean/Reference/$module.lean" "$ref/"
done
(cd "$ref" && "$LEAN" -o Ledger.olean Ledger.lean) > "$flow/reference-Ledger.log" 2>&1 \
    || { cat "$flow/reference-Ledger.log" >&2; fail "flow: reference Ledger compile"; }
(cd "$ref" && LEAN_PATH="$ref" "$LEAN" -o Effects.olean Effects.lean) > "$flow/reference-Effects.log" 2>&1 \
    || { cat "$flow/reference-Effects.log" >&2; fail "flow: reference Effects compile"; }
(cd "$ref" && LEAN_PATH="$ref" "$LEAN" -o Resume.olean Resume.lean) > "$flow/reference-Resume.log" 2>&1 \
    || { cat "$flow/reference-Resume.log" >&2; fail "flow: reference Resume compile"; }
(cd "$ref" && LEAN_PATH="$ref" "$LEAN" -o Progress.olean Progress.lean) > "$flow/reference-Progress.log" 2>&1 \
    || { cat "$flow/reference-Progress.log" >&2; fail "flow: reference Progress compile"; }
LEAN_PATH="$ref" "$LEAN" "$ref/Progress.lean" > "$project/evidence/progress-audit.txt" 2>&1 \
    || { cat "$project/evidence/progress-audit.txt" >&2; fail "flow: progress audit run"; }

# 8. The recipient replay: a separate clean installation holding only the
#    distributed bundles; every member is re-hashed, the trust bindings
#    re-derived and the kernel replayed with the recipient's own Lean.
recipient="$flow/recipient-installation"
mkdir -p "$recipient"
cp -R "$flow/bundle-bir" "$recipient/bundle-bir"
cp -R "$flow/bundle-wasm" "$recipient/bundle-wasm"
for target in bir wasm; do
    case $target in
        bir)  statement=debitOrder;     symbol=debit_projection ;;
        wasm) statement=rollbackKeeps;  symbol=rollback_projection ;;
    esac
    python3 - "$recipient/bundle-$target" "$target" "$statement" "$symbol" \
        "$recipient/replay-$target.json" "$LEAN" <<'PYREPLAY' || fail "flow: recipient replay ($target)"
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
print("recipient replay (%s): kernel %s" % (target, "accepted" if accepted else "rejected"))
PYREPLAY
done

# 9. The release decision, derived only from this journey's measured
#    evidence and made with the policy CLI outside the bundle.
python3 - "$flow" "$cli" > "$flow/policy.log" <<'POLICY' || fail "flow: policy decision"
import json, subprocess, sys
from pathlib import Path
flow, cli = Path(sys.argv[1]), sys.argv[2]
def load(path):
    return json.loads(Path(path).read_text())
runtime = load(flow / "runtime.json")
replay_bir = load(flow / "recipient-installation" / "replay-bir.json")
replay_wasm = load(flow / "recipient-installation" / "replay-wasm.json")
approval = load(flow / "user-project" / "evidence" / "approval.json")
checks = {"bir": load(flow / "check-bir.json"), "wasm": load(flow / "check-wasm.json")}
checked = {target: check["ok"] for target, check in checks.items()}
measured = [probe["match"] for target in runtime.values() for probe in target.values()]
def proof_state(replay, required):
    if not required:
        return "missing"
    if replay is None:
        return "missing"
    return "proved" if replay["kernel_replay"] == "accepted" else "rejected_proof"
observations = {
    "runtime_ok": all(measured) and len(measured) > 0,
    "bir_proof": proof_state(replay_bir, checked.get("bir", False)),
    "wasm_goal": proof_state(replay_wasm, checked.get("wasm", False)),
    "specification_approved": approval["decision"]["status"] == "approved",
    "contract_assumed": True,  # the manual-mapping nodes stay assumed in the graph
    "coverage_known": all(checked.values()),
}
obs_path = flow / "observations.json"
obs_path.write_text(json.dumps(observations))
row = {"observations": observations}
for policy in ("development", "release"):
    proc = subprocess.run([cli, "policy", "decide", str(obs_path), policy],
                          capture_output=True, text=True)
    assert proc.returncode in (0, 1), (policy, proc.returncode, proc.stderr)
    row[policy] = json.loads(proc.stdout)
    row[policy + "_exit"] = proc.returncode
(flow / "policy-decisions.json").write_text(json.dumps(row, indent=2) + "\n")
print("policy: development=%s(%d) release=%s(%d)" % (
    row["development"]["verdict"], row["development_exit"],
    row["release"]["verdict"], row["release_exit"]))
POLICY

# 10. Assemble the flow record with the digest threads and the controls,
#     asserted from the real outputs produced above.
python3 - "$flow" "$project" "$git_sha" "$arch" "$system" \
    "$gate_weak_rc" "$approval_rc" "$silent_premise_rc" "$substituted_rc" <<'FLOWRECORD' || fail "flow: record assembly"
import hashlib, json, sys
from pathlib import Path
flow, project, revision, arch, system = sys.argv[1:6]
gate_weak_rc, approval_rc, silent_premise_rc, substituted_rc = (int(v) for v in sys.argv[6:10])
flow, project = Path(flow), Path(project)
def load(path):
    return json.loads(Path(path).read_text())

# Every step below failed the journey above unless it exited as expected;
# here the real outputs are read back and the digest threads asserted.
imp = load(project / "evidence" / "import.json")
weak_review = load(project / "evidence" / "weak-review.json")
corrected_review = load(project / "evidence" / "corrected-review.json")
gate_weak = load(project / "evidence" / "gate-weak.json")
approval = load(project / "evidence" / "approval.json")
silent = load(project / "evidence" / "control-silent-premise.json")
substituted_text = (project / "evidence" / "control-substituted.json").read_text()
runtime = load(flow / "runtime.json")
policy = load(flow / "policy-decisions.json")
receipts = {t: load(project / ("%s-proof.json" % t)) for t in ("bir", "wasm")}
creates = {t: load(flow / ("create-%s.json" % t)) for t in ("bir", "wasm")}
checks = {t: load(flow / ("check-%s.json" % t)) for t in ("bir", "wasm")}
replays = {t: load(flow / "recipient-installation" / ("replay-%s.json" % t)) for t in ("bir", "wasm")}
progress_audit = (project / "evidence" / "progress-audit.txt").read_text()
capture = load(project / "capture.json")

spec_sha = creates["bir"]["specification_sha256"]
assumptions_sha = creates["bir"]["assumptions_sha256"]

# The weak proposal was exposed by the review and refused by the gate.
assert weak_review["ok"] and weak_review["status"] == "review_checked", weak_review
assert weak_review["origin"] == "agent", weak_review
assert weak_review["presentation"]["examples"] and weak_review["presentation"]["vacuity_notes"], weak_review
assert gate_weak_rc == 1 and gate_weak["decision"]["status"] == "provisional", gate_weak
assert gate_weak["decision"]["release_eligible"] is False, gate_weak
# The corrected specification was reviewed and approved for release.
assert corrected_review["ok"] and corrected_review["status"] == "review_checked", corrected_review
assert corrected_review["presentation"]["added_assumptions"], corrected_review
assert corrected_review["presentation"]["removed_assumptions"], corrected_review
assert approval_rc == 0 and approval["decision"]["status"] == "approved", approval
assert approval["decision"]["release_eligible"] is True, approval
assert approval["decision"]["specification_sha256"] == spec_sha, approval
assert approval["decision"]["assumptions_sha256"] == assumptions_sha, approval

# Control 1 — the unapproved premise: distinct exit and outcome from the
# approval above, with the changed input named.
assert silent_premise_rc == 1, silent_premise_rc
assert silent["decision"]["status"] == "provisional", silent
assert silent["decision"]["release_eligible"] is False, silent
assert "assumptions_sha256" in silent["decision"]["diagnostic"], silent

# Control 2 — the substituted module: the digest mismatch names the member.
assert substituted_rc == 2, substituted_rc
assert "digest mismatch: members/root-artifact__rollback.wasm" in substituted_text, substituted_text
try:
    substituted_line = json.loads(substituted_text)["diagnostic"]
except (ValueError, KeyError):
    substituted_line = next(line.strip() for line in substituted_text.splitlines()
                            if "digest mismatch" in line)

# Control 3 — the missing response: the journey's own Lean run proved the
# stalled counter-trace theorem that exposes the fairness premise.
assert "stalled_trace_exposes_premise" in progress_audit, progress_audit

# The receipts: kernel-checked, proved, bound to the exact artifacts.
for target, statement in (("bir", "debitOrder"), ("wasm", "rollbackKeeps")):
    receipt = receipts[target]
    assert receipt["status"] == "proved", receipt
    assert receipt["goal"]["target"] == target, receipt
    assert receipt["goal"]["target_digest"] == creates[target]["root_artifact_sha256"], receipt
    assert checks[target]["ok"] is True, checks[target]
    assert replays[target]["kernel_replay"] == "accepted", replays[target]
    assert replays[target]["specification_sha256"] == spec_sha, replays[target]
    assert replays[target]["root_artifact_sha256"] == creates[target]["root_artifact_sha256"], replays[target]

# The runtime probes all matched the model.
for target, probes in runtime.items():
    for name, probe in probes.items():
        assert probe["match"] is True, (target, name, probe)

# The digest threads, measured across every step of this one journey.
sha = lambda p: hashlib.sha256(Path(p).read_bytes()).hexdigest()
artifact = {"bir": project / "consume.bir", "wasm": project / "rollback.wasm"}
threads = {
    "specification": {
        "owner_record": approval["decision"]["specification_sha256"],
        "project_input": sha(project / "Model.lean"),
        "bundles": {t: creates[t]["specification_sha256"] for t in ("bir", "wasm")},
        "recipient_replay": {t: replays[t]["specification_sha256"] for t in ("bir", "wasm")},
    },
    "assumptions": {
        "owner_record": approval["decision"]["assumptions_sha256"],
        "project_input": sha(project / "Assumptions.txt"),
        "bundles": {t: creates[t]["assumptions_sha256"] for t in ("bir", "wasm")},
    },
    "artifacts": {
        t: {
            "project_input": sha(artifact[t]),
            "receipt_target_digest": receipts[t]["goal"]["target_digest"],
            "bundle_root_artifact": creates[t]["root_artifact_sha256"],
            "recipient_rehash": replays[t]["root_artifact_sha256"],
        } for t in ("bir", "wasm")},
}
def flatten(value):
    if isinstance(value, dict):
        out = []
        for item in value.values():
            out.extend(flatten(item))
        return out
    return [value]

def leaf_threads():
    for name, thread in threads.items():
        if name == "artifacts":
            for target, sub in thread.items():
                yield "artifacts.%s" % target, sub
        else:
            yield name, thread

for name, thread in leaf_threads():
    values = flatten(thread)
    assert len(values) > 1 and len(set(values)) == 1, (name, thread)

record = {
    "schema_version": 1,
    "journey": "issue-57-flow",
    "revision": revision,
    "host": {"architecture": arch, "system": system},
    "property": "ledger-transitions",
    "paired_compiler_sha256": capture["compiler_sha256"],
    "digests": {
        "specification_sha256": spec_sha,
        "assumptions_sha256": assumptions_sha,
        "artifacts": {t: creates[t]["root_artifact_sha256"] for t in ("bir", "wasm")},
    },
    "steps": [
        {"step": "import", "command": "vialcheck import tests --source tests/cases.blood",
         "exit": 0, "scenarios": [s["id"] for s in imp["scenarios"]],
         "exclusions": [e["reason"] for e in imp["exclusions"]]},
        {"step": "weak review", "origin": "agent", "exit": 0,
         "status": weak_review["status"],
         "examples": weak_review["presentation"]["examples"],
         "vacuity_notes": weak_review["presentation"]["vacuity_notes"]},
        {"step": "weak gate", "exit": gate_weak_rc,
         "status": gate_weak["decision"]["status"]},
        {"step": "corrected review", "exit": 0, "status": corrected_review["status"],
         "added_assumptions": corrected_review["presentation"]["added_assumptions"],
         "removed_assumptions": corrected_review["presentation"]["removed_assumptions"]},
        {"step": "owner approval", "exit": approval_rc,
         "status": approval["decision"]["status"],
         "release_eligible": approval["decision"]["release_eligible"],
         "approved_by": approval["decision"]["approved_by"]},
        {"step": "proof receipts", "exit": 0, "receipts": {
            t: {"status": receipts[t]["status"],
                "statement": statement,
                "target_digest": receipts[t]["goal"]["target_digest"]}
            for t, statement in (("bir", "debitOrder"), ("wasm", "rollbackKeeps"))}},
        {"step": "bundles", "exit": 0, "bundles": {
            t: {"checked": checks[t]["ok"],
                "root_artifact_sha256": creates[t]["root_artifact_sha256"],
                "specification_sha256": creates[t]["specification_sha256"]}
            for t in ("bir", "wasm")}},
        {"step": "runtime probes", "exit": 0, "matches": {
            "%s %s" % (t, n): p["match"] for t, probes in runtime.items()
            for n, p in probes.items()}},
        {"step": "recipient replay", "exit": 0, "kernel_replay": {
            t: replays[t]["kernel_replay"] for t in ("bir", "wasm")}},
        {"step": "policy decision", "exit": 0,
         "development": {"verdict": policy["development"]["verdict"],
                         "exit": policy["development_exit"]},
         "release": {"verdict": policy["release"]["verdict"],
                     "exit": policy["release_exit"]}},
    ],
    "controls": {
        "unapproved_assumption": {
            "status": "measured", "exit": silent_premise_rc,
            "outcome": "the release gate rejects the silently added premise (%s); the approved pair exits %d"
                       % (silent["decision"]["diagnostic"], approval_rc),
        },
        "substituted_module": {
            "status": "measured", "exit": substituted_rc,
            "outcome": substituted_line,
        },
        "missing_response": {
            "status": "measured", "exit": 0,
            "outcome": "the journey's Lean run proves stalled_trace_exposes_premise: the stalled trace keeps the outcome pending and exposes exactly the fairness premise",
            "evidence": "flow/user-project/evidence/progress-audit.txt",
        },
    },
    "identity_threads": threads,
    "identity_asserted": True,
}
(flow / "flow-record.json").write_text(json.dumps(record, indent=2) + "\n")
leaf_count = sum(2 if name == "artifacts" else 1 for name in threads)
print("journey flow: %d steps; %d digest threads asserted equal"
      % (len(record["steps"]), leaf_count))
FLOWRECORD

echo "journey flow record: $flow/flow-record.json"

python3 - "$record" "$out/stages.jsonl" "$git_sha" "$arch" "$system" "$lean_version" "$blood_version" "$flow/flow-record.json" <<'PY'
import json, sys
from pathlib import Path

record_path, stages_path, git_sha, arch, system, lean_version, blood_version, flow_path = sys.argv[1:9]
stages = json.loads(Path(stages_path).read_text())
by_name = {s["stage"]: s for s in stages}
ready = ["import", "skills", "bundle", "invalidate", "watch", "progress",
         "baseline", "performance", "e14"]
for stage in ready:
    assert by_name[stage]["exit"] == 0, (stage, by_name[stage])

# The one actual user journey with its measured digest threads.
flow = json.loads(Path(flow_path).read_text())

# The controls the journey asserts, with their distinct outcomes, are
# carried by the stage verifiers themselves (each run unchanged) and
# re-measured on the single journey's own outputs:
# - unapproved assumption: skills + baseline reject it at the release gate;
# - substituted module: the bundle stage's digest-mismatch control;
# - missing response: the progress stage exposes the fairness premise.

record = {
    "schema_version": 1,
    "journey": "issue-57",
    "revision": git_sha,
    "host": {"architecture": arch, "system": system},
    "tools": {"lean": lean_version, "blood": blood_version},
    "stages": stages,
    "journey_flow": flow,
    "controls": {
        "unapproved_assumption": {
            "status": "measured",
            "carried_by": ["skills", "baseline", "journey_flow"],
            "outcome": "the release-profile gate rejects; distinct exit from approval",
        },
        "substituted_module": {
            "status": "measured",
            "carried_by": ["bundle", "journey_flow"],
            "outcome": "digest mismatch names the substituted member",
        },
        "missing_response": {
            "status": "measured",
            "carried_by": ["progress", "journey_flow"],
            "outcome": "the missing premise is exactly the fairness premise",
        },
    },
    "missing_inputs": {
        "issue-53": "the version-matched release inventory and the repeatable deep-check report (no tag rehearsal exists at this revision)",
        "issue-55": "the certification kernel that decides full certification against invalid cache entries, provisional specifications, refutations and changed artifacts",
        "issue-56": "the README-only onboarding receipts on Linux x86_64 and Apple Silicon",
    },
    "pending_evidence": {
        "issue-109": "quiet reference-host performance measurements (deferred by the owner)",
        "issue-110": "blind cloud and local Thinkingless agent executions (deferred by the owner)",
        "issue-113": "onboarding evidence (deferred by the owner)",
    },
    "qualification": {
        "verdict": "UNQUALIFIED",
        "reason": ("the final integrated journey awaits the issue 53, 55 and 56 "
                   "inputs; the deferred issue 109, 110 and 113 evidence is "
                   "linked, not simulated; publication is a separate "
                   "authorization"),
    },
}
Path(record_path).write_text(json.dumps(record, indent=2) + "\n")
print("journey: %d ready stages recorded; verdict %s" % (len(ready), record["qualification"]["verdict"]))
PY

echo "journey record: $record"
