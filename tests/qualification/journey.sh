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
LEAN=$(command -v "$LEAN") || fail "Lean executable not found"
recipient_lean=$(command -v "${JOURNEY_RECIPIENT_LEAN:-$LEAN}") || fail "recipient Lean executable not found"
export LEAN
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
[ "$system-$arch" = Linux-x86_64 ] || fail "this journey measures Linux x86_64"
lean_version=$("$LEAN" --version 2>&1 | head -1) || lean_version="unavailable"
blood_version=$(blood --version 2>&1 | head -1) || blood_version="unavailable"

record="$out/journey-record.json"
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

lean_bin=$LEAN
lean_bin_sha=$(sha256sum "$lean_bin" | cut -d' ' -f1)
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

cache_probe="$flow/lean-cache-probe"
cp "$lean_bin" "$cache_probe"
chmod 600 "$cache_probe"
proof_check() {
    local target=$1 statement=$2 symbol=$3 tool=$4
    "$cli" proof check --project "$project" --report obligations-$target.json \
        --goal "ledger-transitions/$target/debit/anchor/arithmetic" --statement "$statement" \
        --specification Model.lean --mode manual --assistance human --proof Proof.lean \
        --proof-symbol "$symbol" --lean "$tool"
}
for target in bir wasm; do
    case $target in
        bir)  statement=debitOrder;     symbol=debit_projection ;;
        wasm) statement=rollbackKeeps;  symbol=rollback_projection ;;
    esac
    (cd "$project" && "$LEAN" --run "$ROOT/lean/Obligations/Generate.lean" \
        descriptor-$target.json > obligations-$target.json) || fail "flow: obligation generation ($target)"
    proof_check "$target" "$statement" "$symbol" "$LEAN" > "$project/$target-proof.json" \
        || { cat "$project/$target-proof.json" >&2; fail "flow: proof check ($target)"; }
    proof_check "$target" "$statement" "$symbol" "$cache_probe" > "$flow/cache-probe-$target.json" \
        || { cat "$flow/cache-probe-$target.json" >&2; fail "flow: unchanged proof cache ($target)"; }
done

# 4. The trust graph and the two distributed bundles.
python3 - "$project" "$lean_bin" <<'PY'
import hashlib, json, os, sys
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
tools = {"tools": [{"name": "lean", "path": sys.argv[2],
                    "note": "Use an installed Lean checker matching the declared digest"},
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

# 7. The missing-response control, measured on the reference model by this
#    journey's own Lean run: a five-stale-reply trace (the response never
#    arrives) keeps the outcome pending with the still-active effect
#    identified exactly, and one matching reply for that same effect
#    resumes the branch and clears it — kernel-checked, with the observed
#    trace printed by the probe itself.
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
cat > "$ref/JourneyProbe.lean" <<'PROBE'
import Progress

example : iterateStale 5 s2 = s2 ∧
    (iterateStale 5 s2).ledger.outcome = Outcome.pending ∧
    enabled (iterateStale 5 s2) := stalled_trace_exposes_premise 5

example : (deliver s2 activeReply).ledger.outcome = Outcome.positive := by decide
example : ¬ (deliver s2 activeReply).pending.any
    (fun p => decide (p.branch = activeReply.branch ∧ p.seq = activeReply.seq ∧ p.ident = activeReply.ident)) := by decide

#eval do
  let stalled := iterateStale 5 s2
  let resumed := deliver s2 activeReply
  let active (s : EffectState) := s.pending.any
    (fun p => decide (p.branch = activeReply.branch ∧ p.seq = activeReply.seq ∧ p.ident = activeReply.ident))
  IO.println s!"without-matching-response pending={decide (stalled.ledger.outcome = Outcome.pending)} active={active stalled} state-unchanged={decide (stalled = s2)} branch={activeReply.branch} sequence={activeReply.seq} identity={activeReply.ident}"
  IO.println s!"with-matching-response resumed={decide (resumed.ledger.outcome = Outcome.positive)} active={active resumed} branch={activeReply.branch} sequence={activeReply.seq} identity={activeReply.ident}"
PROBE
LEAN_PATH="$ref" "$LEAN" "$ref/JourneyProbe.lean" > "$project/evidence/missing-response-probe.txt" 2>&1 \
    || { cat "$project/evidence/missing-response-probe.txt" >&2; fail "flow: missing-response probe run"; }

# 8. The recipient replay: a separate clean installation holding only the
#    distributed bundles; every member is re-hashed, the trust bindings
#    re-derived and the kernel replayed with the recipient's own Lean.
recipient="$flow/recipient-installation"
mkdir -p "$recipient"
cp -R "$flow/bundle-bir" "$recipient/bundle-bir"
cp -R "$flow/bundle-wasm" "$recipient/bundle-wasm"
replay_bundle() {
    python3 - "$@" "$recipient_lean" <<'PYREPLAY'
import hashlib, json, subprocess, sys, tempfile
from pathlib import Path
bundle, target, statement, symbol, result, lean = sys.argv[1:7]
bundle = Path(bundle).resolve()
sha = lambda p: hashlib.sha256(Path(p).read_bytes()).hexdigest()
manifest = json.loads((bundle / "bundle.json").read_text())
assert manifest["attestations"] == [] and manifest["policy_input"] == ""
assert manifest["target"] == target
checker, = [t for t in manifest["external_tools"] if t["name"] == "lean"]
checker_digest = sha(lean)
if checker_digest != checker["digest"]:
    raise SystemExit("external Lean checker digest mismatch before replay")
for member in manifest["members"]:
    member_path = (bundle / member["stored"]).resolve()
    if not member_path.is_relative_to(bundle) or sha(member_path) != member["sha256"]:
        raise SystemExit("digest mismatch: " + member["stored"])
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
with tempfile.TemporaryDirectory(dir=Path(result).parent) as tmp:
    source = Path(tmp) / "All.lean"
    source.write_bytes(
        (bundle / spec["stored"]).read_bytes() + b"\n" + (bundle / proof["stored"]).read_bytes() + b"\n"
        + ("example : %s := %s\n" % (statement, symbol)).encode()
        + ("#print axioms %s\n" % symbol).encode())
    proc = subprocess.run([lean, str(source)], capture_output=True, text=True, timeout=300)
accepted = proc.returncode == 0 and "sorry" not in (proc.stdout + proc.stderr)
Path(result).write_text(json.dumps({
    "target": target, "kernel_replay": "accepted" if accepted else "rejected",
    "specification_sha256": spec["sha256"],
    "root_artifact_sha256": manifest["root_artifact_sha256"],
    "lean_sha256": checker_digest,
    "lean_stdout_tail": proc.stdout[-200:]}, indent=2) + "\n")
print("recipient replay (%s): kernel %s" % (target, "accepted" if accepted else "rejected"))
if not accepted:
    raise SystemExit(proc.stderr or proc.stdout or "kernel replay failed")
PYREPLAY
}
for target in bir wasm; do
    case $target in
        bir)  statement=debitOrder;     symbol=debit_projection ;;
        wasm) statement=rollbackKeeps;  symbol=rollback_projection ;;
    esac
    replay_bundle "$recipient/bundle-$target" "$target" "$statement" "$symbol" \
        "$recipient/replay-$target.json" || fail "flow: recipient replay ($target)"
done
if replay_bundle "$flow/bundle-substituted" wasm rollbackKeeps rollback_projection \
    "$recipient/replay-substituted.json" > "$recipient/substituted-replay.log" 2>&1; then
    fail "flow: recipient accepted a substituted module"
fi
grep -Fxq 'digest mismatch: members/root-artifact__rollback.wasm' \
    "$recipient/substituted-replay.log" || fail "flow: unexpected recipient rejection"

# The recipient's externally obtained Lean kernel, byte-identified against
# the producer's declared toolchain (the binary the proof checks used).
recipient_lean_sha=$(sha256sum "$recipient_lean" | cut -d' ' -f1)
[ "$recipient_lean_sha" = "$lean_bin_sha" ] \
    || fail "flow: the recipient Lean kernel is not byte-identical to the producer toolchain"

# 9. Derive the policy observations from the checked bundles and approvals.
# The silent-premise control changes only the approval fed to the decision.
python3 - "$flow" "$cli" > "$flow/policy.log" <<'POLICY' || fail "flow: policy decision"
import json, subprocess, sys
from pathlib import Path
flow, cli = Path(sys.argv[1]), sys.argv[2]


def load(relative):
    return json.loads((flow / relative).read_text())


def proof_state(replay, checked):
    if not checked:
        return "missing"
    return "proved" if replay["kernel_replay"] == "accepted" else "rejected_proof"


def decide(observations, name, record):
    path = flow / (name + ".json")
    path.write_text(json.dumps(observations))
    decisions = {"observations": observations}
    for policy in ("development", "release"):
        proc = subprocess.run([cli, "policy", "decide", str(path), policy],
                              capture_output=True, text=True, timeout=30)
        assert proc.returncode in (0, 1), (policy, proc.returncode, proc.stderr)
        decisions[policy] = json.loads(proc.stdout)
        decisions[policy + "_exit"] = proc.returncode
    (flow / record).write_text(json.dumps(decisions, indent=2) + "\n")
    return decisions


checks = {target: load(f"check-{target}.json")["ok"] for target in ("bir", "wasm")}
assert all(checks.values()), checks
runtime_probes = [probe["match"] for target in load("runtime.json").values() for probe in target.values()]
graph = load("bundle-wasm/members/trust-graph__trust.json")
assumed = any(node["status"] == "assumed" and node["kind"] in ("manual-mapping", "contract")
              for node in graph["nodes"])
observations = {
    "runtime_ok": bool(runtime_probes) and all(runtime_probes),
    "bir_proof": proof_state(load("recipient-installation/replay-bir.json"), checks["bir"]),
    "wasm_goal": proof_state(load("recipient-installation/replay-wasm.json"), checks["wasm"]),
    "specification_approved": load("user-project/evidence/approval.json")["decision"]["status"] == "approved",
    "contract_assumed": assumed,
    "coverage_known": all(checks.values()),
}
valid = decide(observations, "observations", "policy-decisions.json")
control = load("user-project/evidence/control-silent-premise.json")["decision"]
assert control["status"] == "provisional", control
changed = decide(dict(observations, specification_approved=control["status"] == "approved"),
                 "observations-silent-premise", "policy-silent-premise.json")
for policy in ("development", "release"):
    assert changed[policy]["verdict"] == "fail", changed[policy]
    assert changed[policy]["certification"] == "blocked", changed[policy]
    assert "specification-provisional" in changed[policy]["causes"], changed[policy]
print("normal and changed-assumption policy decisions verified")
POLICY

# 10. Assemble the flow record with the digest threads and the controls,
#     asserted from the real outputs produced above.
python3 - "$flow" "$project" "$git_sha" "$arch" "$system" \
    "$gate_weak_rc" "$approval_rc" "$silent_premise_rc" "$substituted_rc" \
    "$lean_bin_sha" "$recipient_lean_sha" <<'FLOWRECORD' || fail "flow: record assembly"
import hashlib, json, sys
from pathlib import Path
flow, project, revision, arch, system = sys.argv[1:6]
gate_weak_rc, approval_rc, silent_premise_rc, substituted_rc = (int(v) for v in sys.argv[6:10])
lean_producer_sha, lean_recipient_sha = sys.argv[10:12]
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

# Control 1 — the unapproved premise, at BOTH layers: the approval gate
# refuses with the changed input named, and the policy layer blocks with
# its own specification-provisional cause.
assert silent_premise_rc == 1, silent_premise_rc
assert silent["decision"]["status"] == "provisional", silent
assert silent["decision"]["release_eligible"] is False, silent
assert "assumptions_sha256" in silent["decision"]["diagnostic"], silent
policy_control = load(flow / "policy-silent-premise.json")
for profile in ("development", "release"):
    assert policy_control[profile]["verdict"] == "fail", policy_control[profile]
    assert policy_control[profile]["certification"] == "blocked", policy_control[profile]
    assert "specification-provisional" in policy_control[profile]["causes"], policy_control[profile]

# Control 2 — the substituted module: the digest mismatch names the member.
assert substituted_rc == 2, substituted_rc
assert "digest mismatch: members/root-artifact__rollback.wasm" in substituted_text, substituted_text
try:
    substituted_line = json.loads(substituted_text)["diagnostic"]
except (ValueError, KeyError):
    substituted_line = next(line.strip() for line in substituted_text.splitlines()
                            if "digest mismatch" in line)

# Control 3 — the missing response, observed on the reference model: the
# stalled trace keeps the outcome pending with the exact effect still
# active, and one matching reply for that effect resumes the branch. The
# kernel checks and the printed observations both come from this
# journey's own Lean run.
assert "stalled_trace_exposes_premise" in progress_audit, progress_audit
probe_text = (project / "evidence" / "missing-response-probe.txt").read_text()
probe_lines = [line.strip() for line in probe_text.splitlines()
               if line.startswith(("without-matching-response", "with-matching-response"))]
assert len(probe_lines) == 2, probe_text
def observations(line):
    return dict(token.split("=", 1) for token in line.split() if "=" in token)
without, with_reply = observations(probe_lines[0]), observations(probe_lines[1])
assert probe_lines[0].startswith("without-matching-response"), probe_lines
assert probe_lines[1].startswith("with-matching-response"), probe_lines
assert without["pending"] == "true" and without["active"] == "true", probe_lines
assert without["state-unchanged"] == "true", probe_lines
assert with_reply["resumed"] == "true" and with_reply["active"] == "false", probe_lines
for field in ("branch", "sequence", "identity"):
    assert without[field] == with_reply[field] and without[field], (field, probe_lines)

# The recipient's Lean kernel is byte-identical to the producer's.
assert lean_recipient_sha == lean_producer_sha, (lean_producer_sha, lean_recipient_sha)

# The receipts: kernel-checked, proved, bound to the exact artifacts.
for target, statement in (("bir", "debitOrder"), ("wasm", "rollbackKeeps")):
    receipt = receipts[target]
    assert receipt["status"] == "proved", receipt
    assert receipt["goal"]["target"] == target, receipt
    assert receipt["goal"]["target_digest"] == creates[target]["root_artifact_sha256"], receipt
    cached = load(flow / f"cache-probe-{target}.json")
    assert cached["status"] == "proved" and cached["goal"] == receipt["goal"], cached
    assert checks[target]["ok"] is True, checks[target]
    assert replays[target]["kernel_replay"] == "accepted", replays[target]
    assert replays[target]["specification_sha256"] == spec_sha, replays[target]
    assert replays[target]["root_artifact_sha256"] == creates[target]["root_artifact_sha256"], replays[target]
    assert replays[target]["lean_sha256"] == lean_recipient_sha, replays[target]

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
    "toolchain": {
        "lean_sha256_producer": lean_producer_sha,
        "lean_sha256_recipient": lean_recipient_sha,
        "recipient_lean_byte_identical": lean_recipient_sha == lean_producer_sha,
    },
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
        {"step": "unchanged incremental verification", "exit": 0,
         "checks": {target: {"receipt": f"cache-probe-{target}.json", "status": "proved"}
                    for target in ("bir", "wasm")},
         "checker": "same digest, non-executable copy"},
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
            "outcome": ("both layers refuse: the release gate rejects the silently added "
                        "premise (%s; the approved pair exits %d) and the policy decision "
                        "blocks on specification-provisional under both profiles"
                        % (silent["decision"]["diagnostic"], approval_rc)),
        },
        "substituted_module": {
            "status": "measured", "exit": substituted_rc,
            "outcome": substituted_line,
            "recipient_diagnostic": (flow / "recipient-installation/substituted-replay.log").read_text().strip(),
        },
        "missing_response": {
            "status": "measured", "exit": 0,
            "outcome": ("without a matching response the outcome stays pending with the effect "
                        "branch/sequence/identity %s/%s/%s still active and the state unchanged; "
                        "one matching reply for that effect resumes the branch and clears it — "
                        "kernel-checked (stalled_trace_exposes_premise 5 and the matching-reply "
                        "resume), the fairness premise is the exposed liveness premise"
                        % (without["branch"], without["sequence"], without["identity"])),
            "observed": probe_lines,
            "source_binding": {
                name: hashlib.sha256((flow / "reference-lean" / (name + ".lean")).read_bytes()).hexdigest()
                for name in ("Ledger", "Effects", "Resume", "Progress")},
            "evidence": "flow/user-project/evidence/missing-response-probe.txt",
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

stage_exit() { # stage_name verifier_path
    local name=$1 path=$2 log="$out/stage-$1.log" rc=0
    set +e
    bash "$path" "$out/stage-$1" >"$log" 2>&1
    rc=$?
    set -e
    printf 'journey stage %s: exit %d\n' "$name" "$rc" >&2
    if [ "$rc" -ne 0 ]; then
        cat "$log" >&2
        return "$rc"
    fi
    local digest
    digest=$(sha256sum "$log" | cut -d' ' -f1)
    printf '{"stage":"%s","verifier":"%s","exit":%d,"log":"stage-%s.log","log_sha256":"%s"}\n' \
        "$name" "${path#"$ROOT"/}" "$rc" "$name" "$digest"
}

{
echo "["
first=1
for stage in import skills bundle invalidate watch progress baseline performance e14 dogfood onboarding release; do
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
        dogfood)    stage_exit "$stage" "$ROOT/tests/dogfood/verify.sh" ;;
        onboarding) stage_exit "$stage" "$ROOT/tests/acceptance/onboarding/verify.sh" ;;
        release)    stage_exit "$stage" "$ROOT/tests/acceptance/release/verify.sh" ;;
    esac
done
echo "]"
} > "$out/stages.jsonl"

python3 - "$record" "$out/stages.jsonl" "$git_sha" "$arch" "$system" "$lean_version" "$blood_version" "$flow/flow-record.json" <<'PY'
import hashlib, json, sys
from pathlib import Path

record_path, stages_path, git_sha, arch, system, lean_version, blood_version, flow_path = sys.argv[1:9]
stages = json.loads(Path(stages_path).read_text())
by_name = {s["stage"]: s for s in stages}
ready = ["import", "skills", "bundle", "invalidate", "watch", "progress",
         "baseline", "performance", "e14", "dogfood", "onboarding", "release"]
for stage in ready:
    assert by_name[stage]["exit"] == 0, (stage, by_name[stage])

out = Path(record_path).parent
rehearsal, = (out / "stage-release").glob("measured.*")
rehearsal = rehearsal.resolve()


def load(path):
    return json.loads(path.read_text())


def sha256(path):
    with path.open("rb") as handle:
        return hashlib.file_digest(handle, "sha256").hexdigest()


def evidence_file(base, relative):
    path = (base / relative).resolve()
    assert path.is_relative_to(base) and path.is_file(), (base, relative)
    return path


inventory_path = rehearsal / "inventory.json"
checks_path = rehearsal / "deep-checks/report.json"
decision_path = rehearsal / "decision.json"
inventory, checks, decision = (load(p) for p in (inventory_path, checks_path, decision_path))
version = inventory["version"]
for evidence in (inventory, checks, decision):
    assert evidence["revision"] == git_sha and evidence["version"] == version, evidence

runnable = {"policy", "native", "oci", "generate", "tools", "portable", "baseline",
            "watch", "performance", "agent-protocol", "differential"}
deferred = {"reference-performance", "blind-agent-trials", "native-arm64"}
results = {c["gate"]: c for c in checks["checks"]}
assert len(results) == len(checks["checks"]) and set(results) == runnable | deferred, results
for gate in runnable:
    check = results[gate]
    assert check["status"] == "pass" and check["exit"] == 0, check
    log = evidence_file(checks_path.parent, check["receipt"])
    assert sha256(log) == check["receipt_sha256"], check
for gate in deferred:
    check = results[gate]
    assert check["status"] == "unavailable" and check.get("exit") is None and check["reason"], check
assert decision["status"] == "blocked" and decision["causes"] == ["approval:absent"], decision
assert decision["publish"] is False and decision["qualification_complete"] is False, decision
assert set(decision["outstanding"]) == deferred, decision

artifacts = {}
for entry in inventory["artifacts"]:
    kind = entry["kind"]
    assert kind not in artifacts and entry["status"] == "present", entry
    artifact = evidence_file(rehearsal, entry["path"])
    assert artifact.stat().st_size == entry["bytes"] and sha256(artifact) == entry["sha256"], entry
    artifacts[kind] = {"bytes": entry["bytes"], "sha256": entry["sha256"]}
    if kind == "native-inventory":
        native = load(artifact)
        assert native["version"] == version and native["platform"] == "linux-x86_64", native
        assert native["components"] and native["externals"], native
assert set(artifacts) == {"notes", "native-linux", "native-inventory", "oci", "portable"}, artifacts

distribution = {
    "revision": git_sha,
    "version": version,
    "inventory_sha256": sha256(inventory_path),
    "native_inventory_sha256": artifacts["native-inventory"]["sha256"],
    "deep_checks_sha256": sha256(checks_path),
    "decision_sha256": sha256(decision_path),
    "artifacts": artifacts,
    "native_components": native["components"],
    "native_externals": native["externals"],
    "checked_gates": sorted(runnable),
    "deferred_checks": {name: results[name]["reason"] for name in sorted(deferred)},
    "oversight": decision,
}
dogfood = out / "stage-dogfood"
certification = load(dogfood / "binding.json")
assert certification["grid_decisions_compared"] == 768 and certification["mismatches"] == 0, certification
certification["baseline_identity_sha256"] = sha256(dogfood / "baseline-identity.json")
onboarding = out / "stage-onboarding/environment.txt"
environment = onboarding.read_text().splitlines()
assert f"revision {git_sha}" in environment and "platform Linux-x86_64" in environment, environment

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
    "distribution": distribution,
    "certification": certification,
    "onboarding_environment_sha256": sha256(onboarding),
    "controls": {
        "unapproved_assumption": {
            "status": "measured",
            "carried_by": ["skills", "baseline", "journey_flow"],
            "outcome": "refused at both layers: the release gate names the changed input and the policy decision blocks on specification-provisional",
        },
        "substituted_module": {
            "status": "measured",
            "carried_by": ["bundle", "dogfood", "journey_flow"],
            "outcome": "digest mismatch names the substituted member at the bundle floor and the kernel replay identity control",
        },
        "missing_response": {
            "status": "measured",
            "carried_by": ["progress", "journey_flow"],
            "outcome": "the missing premise is exactly the fairness premise, observed on the reference model with the effect identity recorded",
        },
    },
    "missing_inputs": {},
    "pending_evidence": {
        "issue-109": "quiet reference-host performance measurements (deferred by the owner)",
        "issue-110": "blind cloud and local Thinkingless agent executions (deferred by the owner)",
        "issue-113": "Apple Silicon source onboarding receipts (deferred by the owner)",
        "issue-70": "the native arm64 release leg, carried as outstanding by the release decision (outside the Phase 2 milestone by owner scope)",
    },
    "qualification": {
        "verdict": "UNQUALIFIED",
        "reason": ("the complete Linux journey is measured end to end at this "
                   "revision with every implementation dependency merged; the "
                   "remaining gaps are the owner-deferred evidence — Apple "
                   "Silicon receipts (#113 source onboarding, with the native "
                   "arm64 release leg outstanding as #70), quiet "
                   "reference-host performance measurements (#109) and blind "
                   "agent trials (#110) — and publication is a separate "
                   "authorization"),
    },
}
Path(record_path).write_text(json.dumps(record, indent=2) + "\n")
print("journey: %d ready stages recorded; verdict %s" % (len(ready), record["qualification"]["verdict"]))
PY

echo "journey record: $record"
