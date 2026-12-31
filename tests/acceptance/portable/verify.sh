#!/usr/bin/env bash
set -euo pipefail

# Extended #50 integration: a REAL #49 reference bundle, the portable layer,
# and the same recipient kernel replay outside the producer checkout, with
# the declared external checker obtained separately and verified against its
# recorded digest. Structural validation (bundle check / portable check) and
# the kernel replay are kept distinct: two separate evidence records.
#
# The producer-side assembly below adapts tests/acceptance/bundle/verify.sh
# (the documented #49 producer flow). Local draft; nothing is published.

root=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
output=${1:-$(mktemp -d)}
unset PYTHONOPTIMIZE
mkdir -p "$output"
output=$(cd -- "$output" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

LEAN=${LEAN:-lean}
wasmtime=${WASMTIME:-wasmtime}

command -v blood >/dev/null || { echo "blood not found in PATH" >&2; exit 1; }
: "${BLOOD_STD_STORE:?BLOOD_STD_STORE is required}"
lean_source=$(command -v "$LEAN") || { echo "LEAN executable not found: $LEAN" >&2; exit 1; }
lean_source="$(cd -- "$(dirname -- "$lean_source")" && pwd)/$(basename -- "$lean_source")"
command -v python3 >/dev/null || { echo "python3 not found in PATH" >&2; exit 1; }
command -v wasm-tools >/dev/null || { echo "wasm-tools not found in PATH" >&2; exit 1; }
command -v "$wasmtime" >/dev/null || { echo "wasmtime not found: $wasmtime" >&2; exit 1; }
for v in CAPTURE_COMPILER CAPTURE_CLANG CAPTURE_STD_STORE CAPTURE_COMPILER_SHA256; do
    if [ -z "${!v:-}" ]; then echo "portable: $v is required for the BIR capture" >&2; exit 1; fi
done
[ -x "$CAPTURE_COMPILER" ] && [ -d "$CAPTURE_STD_STORE" ] && [ -x "$CAPTURE_CLANG" ] || {
    echo "portable: capture tools missing or not usable" >&2; exit 1; }
if ! env -i PATH="$(dirname -- "$CAPTURE_CLANG"):/usr/bin:/bin" sh -c 'command -v wasm-ld >/dev/null 2>&1'; then
    echo 'wasm-ld is not visible to the capture clean environment (PATH=<CAPTURE_CLANG dir>:/usr/bin:/bin).' >&2
    echo 'Put wasm-ld beside CAPTURE_CLANG or on /usr/bin; see docs/reference/capture.md.' >&2
    exit 10
fi

fail() { echo "portable: FAIL $1" >&2; exit 1; }
revision=$(cd "$root" && git rev-parse HEAD)

sh "$root/build.sh" "$work/bin" >"$work/build.log" 2>&1 || { cat "$work/build.log" >&2; fail "CLI build"; }
cli="$work/bin/vialcheck"
CLI="$cli" bash "$root/tests/bundle/portable.sh" "$work/focused" > "$output/focused-regression.log" 2>&1 \
    || { cat "$output/focused-regression.log" >&2; fail "focused portable regression"; }

# --- the BIR target artifact (captured with the paired toolchain) -----------
exporter="$work/capture_cli"
(cd "$root/frontends/blood" && blood --all-errors build --dev capture_cli.main -o "$exporter") \
    >"$work/exporter.log" 2>&1 || { cat "$work/exporter.log" >&2; fail "exporter build"; }
cap="$work/capture"
"$exporter" "$CAPTURE_COMPILER" "$CAPTURE_CLANG" "$CAPTURE_STD_STORE" \
    "$root/frontends/blood/examples/budget" budget minimal "$cap" \
    "$CAPTURE_COMPILER_SHA256" "(u32,u32) to u64" >"$work/capture.log" 2>&1 \
    || { cat "$work/capture.log" >&2; fail "BIR capture"; }
python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); assert r["compiler_sha256"]==sys.argv[2], r' \
    "$cap/capture.json" "$CAPTURE_COMPILER_SHA256" || fail "capture record compiler digest"

wasm-tools parse "$root/tests/fixtures/trust/Rollback.wat" -o "$work/rollback.wasm"

# --- the reference project (real receipts, both targets) ---------------------
project="$work/project"
mkdir -p "$project"
cp "$root/tests/fixtures/trust/Model.lean" "$root/tests/fixtures/trust/Proof.lean" \
   "$root/tests/fixtures/trust/Assumptions.txt" "$project/"
cp "$work/rollback.wasm" "$cap/consume.bir" "$cap/capture.json" "$project/"
"$lean_source" --version > "$project/lean-version.txt"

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
                "bound": None, "callee": None, "contract": None, "premises": [],
                "dependencies": []}]}],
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
    (cd "$project" && "$lean_source" --run "$root/lean/Obligations/Generate.lean" \
        descriptor-$target.json > obligations-$target.json) || fail "obligation generation ($target)"
    "$cli" proof check --project "$project" --report obligations-$target.json \
        --goal "ledger-transitions/$target/debit/anchor/arithmetic" --statement "$statement" \
        --specification Model.lean --mode manual --assistance human --proof Proof.lean \
        --proof-symbol "$symbol" > "$project/$target-proof.json" \
        || { cat "$project/$target-proof.json" >&2; fail "proof check ($target)"; }
done

python3 - "$project" "$lean_source" "$CAPTURE_COMPILER" <<'PY'
import hashlib, json, sys
from pathlib import Path
project = Path(sys.argv[1])
sha = lambda name: hashlib.sha256((project / name).read_bytes()).hexdigest()
def node(id, kind, label, status, evidence="", deps=()):
    return {"id": id, "kind": kind, "label": label, "status": status,
            "evidence": evidence, "evidence_sha256": sha(evidence) if evidence else "",
            "depends_on": list(deps)}
nodes = [
    node("specification", "specification", "Bound specification", "checked", "Model.lean"),
    node("wasm.root", "artifact", "Compiled rollback dispatch", "checked", "rollback.wasm",
         ("specification", "wasm.proof", "replay.sources", "provider", "lean.tool")),
    node("wasm.proof", "proof", "Kernel-checked rollback projection", "proved", "wasm-proof.json",
         ("specification",)),
    node("replay.sources", "check", "Kernel replay sources", "checked", "Proof.lean", ("specification",)),
    node("provider", "contract", "Assumed provider contract", "assumed", "Assumptions.txt"),
    node("lean.tool", "tool", "Lean version record", "checked", "lean-version.txt"),
]
graph = {
    "version": 1,
    "roots": [{"property_id": "ledger-transitions", "target": "wasm",
               "artifact": "rollback.wasm", "artifact_sha256": sha("rollback.wasm"),
               "node": "wasm.root"}],
    "nodes": nodes,
}
(project / "trust.json").write_text(json.dumps(graph, indent=2, sort_keys=True) + "\n")

owner = {"version": 1, "property_id": "ledger-transitions",
         "specification_sha256": sha("Model.lean"),
         "assumptions_sha256": sha("Assumptions.txt"),
         "approved_by": "fixture-owner", "decision_ref": "issue-50 fixture owner approval"}
(project / "owner-approval.json").write_text(json.dumps(owner, indent=2, sort_keys=True) + "\n")

tools = {"tools": [
    {"name": "lean (external checker)", "path": sys.argv[2],
     "note": "the recipient obtains the pinned Lean independently and verifies this digest"},
    {"name": "paired blood compiler (capture record identity)", "path": sys.argv[3],
     "note": "recipient obtains the pinned paired compiler independently"}]}
(project / "bundle-tools.json").write_text(json.dumps(tools, indent=2) + "\n")
print("reference project assembled (wasm=rollbackKeeps, real kernel receipts)")
PY
"$cli" trust "$project" trust.json ledger-transitions wasm > "$work/trust-wasm.out" \
    || { cat "$work/trust-wasm.out" >&2; fail "assembled trust graph rejected"; }

# --- the real #49 reference bundle + the source structural verdict -----------
"$cli" bundle create "$project" trust.json ledger-transitions wasm "$work/bundle" \
    > "$work/create.json" || { cat "$work/create.json" >&2; fail "bundle create"; }
"$cli" bundle check "$work/bundle" > "$output/verdict-source.json" \
    || { cat "$output/verdict-source.json" >&2; fail "bundle check on the source bundle"; }

# --- the portable layer (structural; excluded snapshot and safe paths) -------
mkdir -p "$work/bundle/restricted"
cp "$root/tests/fixtures/trust/Proof.lean" "$work/bundle/restricted/snapshot.secret"
python3 - "$work/bundle/bundle-excludes.json" <<'PY'
import json
import sys
json.dump({"excludes": [{"path": "restricted/snapshot.secret",
                         "reason": "restricted producer snapshot"}]},
          open(sys.argv[1], "w"), indent=2)
PY
"$cli" bundle portable pack "$work/bundle" "$work/bundle/bundle-excludes.json" \
    "$work/portable" "$revision" > "$work/pack.json" \
    || { cat "$work/pack.json" >&2; fail "portable pack"; }
"$cli" bundle portable check "$work/portable" > "$output/portable-check.json" \
    || { cat "$output/portable-check.json" >&2; fail "portable check"; }
if [ -e "$work/portable/restricted" ]; then
    fail "the restricted snapshot entered the portable archive"
fi

# --- the recipient replay outside the producer checkout -----------------------
recipient="$work/recipient"
mkdir -p "$recipient"
cp -R "$work/portable" "$recipient/bundle"

# The ONE recipient checker procedure, used unchanged for the positive case
# and both negative cases: it resolves the checker command (a bare name is
# resolved from PATH, retaining the installed runtime layout), verifies the
# resolved executable against the recorded external_inputs digest, and only
# then runs the kernel replay. Separate valid portable manifests carry the
# negative variants; the positive artifact is never mutated.
"$cli" bundle check "$recipient/bundle" > "$output/verdict-recipient.json" \
    || { cat "$output/verdict-recipient.json" >&2; fail "bundle check on the recipient copy"; }

checker_procedure() {  # portable-json lean-command work-dir result-json ; prints diagnostic
    python3 - "$1" "$2" "$3" "$4" <<'PY'
import hashlib
import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

manifest_path, lean_command, work_dir, result = sys.argv[1:5]
manifest = json.loads(Path(manifest_path).read_text(encoding="utf-8"))

def refuse(diagnostic):
    print(diagnostic)
    raise SystemExit(3)

if "/" in lean_command:
    resolved = lean_command
    if not Path(resolved).is_file():
        refuse(f"external checker not found at the supplied path: {lean_command}")
else:
    resolved = shutil.which(lean_command)
    if not resolved:
        refuse(f"external checker missing: {lean_command} is not on PATH")

declared = manifest.get("external_inputs", manifest.get("external_tools", []))
declared = [e for e in declared if "lean" in e["name"].lower()]
if not declared:
    refuse("external input missing: no Lean checker declared in the inventory")
digest = hashlib.sha256(Path(resolved).read_bytes()).hexdigest()
if not any(e["digest"] == digest for e in declared):
    refuse("external input digest mismatch: the resolved checker does not match the declared digest")

bundle = Path(manifest_path).parent
sha = lambda p: hashlib.sha256(Path(p).read_bytes()).hexdigest()
record = json.loads((bundle / "bundle.json").read_text(encoding="utf-8"))
assert record["attestations"] == [] and record["policy_input"] == ""
for member in record["members"]:
    assert sha(bundle / member["stored"]) == member["sha256"], member
graph = json.loads(next(bundle / m["stored"] for m in record["members"]
                        if m["role"] == "trust-graph").read_bytes())
root, = [r for r in graph["roots"]]
assert root["artifact_sha256"] == record["root_artifact_sha256"]
receipt = json.loads(next(bundle / m["stored"] for m in record["members"]
                          if m["role"] == "proof-receipt").read_bytes())
assert receipt["status"] == "proved"
assert receipt["goal"]["target_digest"] == record["root_artifact_sha256"]
spec = next(m for m in record["members"] if m["role"] == "specification")
proof = next(m for m in record["members"] if m["node"] == "replay.sources")
symbol = "rollback_projection"
work = Path(tempfile.mkdtemp(dir=work_dir))
(work / "All.lean").write_bytes(
    (bundle / spec["stored"]).read_bytes() + b"\n" + (bundle / proof["stored"]).read_bytes() + b"\n"
    + ("example : %s := %s\n" % (receipt["statement"], symbol)).encode()
    + ("#print axioms %s\n" % symbol).encode())
proc = subprocess.run([resolved, str(work / "All.lean")], capture_output=True, text=True, timeout=300)
accepted = proc.returncode == 0 and "sorry" not in (proc.stdout + proc.stderr)
Path(result).write_text(json.dumps({
    "kernel_replay": "accepted" if accepted else "rejected",
    "checker_resolved": resolved,
    "specification_sha256": spec["sha256"],
    "root_artifact_sha256": record["root_artifact_sha256"],
    "lean_stdout_tail": proc.stdout[-200:], "lean_stderr_tail": proc.stderr[-200:]}, indent=2) + "\n")
print("kernel replay accepted" if accepted else "kernel replay rejected")
if not accepted:
    raise SystemExit(1)
PY
}

# Positive: the matching checker on the recipient bundle.
checker_diagnostic=$(checker_procedure "$recipient/bundle/portable.json" "$LEAN" "$work" "$output/kernel-recipient.json") \
    || fail "the positive checker run refused: $checker_diagnostic"
grep -q 'kernel replay accepted' <<< "$checker_diagnostic" || fail "the positive checker run did not accept"

# The minimal replay: the same procedure on the SOURCE bundle (whose
# manifest declares the externals as external_tools).
checker_diagnostic=$(checker_procedure "$work/bundle/bundle.json" "$LEAN" "$work" "$output/kernel-source.json") \
    || fail "the minimal replay refused: $checker_diagnostic"
grep -q 'kernel replay accepted' <<< "$checker_diagnostic" || fail "the minimal replay did not accept"

# --- compare: portable recipient outcome == the minimal replay ----------------
python3 - "$output/verdict-source.json" "$output/verdict-recipient.json" \
    "$recipient/bundle/bundle.json" "$work/bundle/bundle.json" \
    "$output/kernel-recipient.json" "$output/kernel-source.json" <<'PYTHON' || fail "replay comparison"
import json
import sys
source_verdict = json.loads(open(sys.argv[1], encoding="utf-8").read())
recipient_verdict = json.loads(open(sys.argv[2], encoding="utf-8").read())
recipient_bundle = json.loads(open(sys.argv[3], encoding="utf-8").read())
source_bundle = json.loads(open(sys.argv[4], encoding="utf-8").read())
kernel_recipient = json.loads(open(sys.argv[5], encoding="utf-8").read())
kernel_source = json.loads(open(sys.argv[6], encoding="utf-8").read())
assert source_verdict["ok"] is True and recipient_verdict["ok"] is True, (source_verdict, recipient_verdict)
for verdict_field in ("property_id", "target", "specification_sha256",
                      "assumptions_sha256", "root_artifact_sha256",
                      "proof_receipts", "members"):
    assert source_verdict[verdict_field] == recipient_verdict[verdict_field], verdict_field
for manifest_field in ("property_id", "target", "root_artifact_sha256",
                       "specification_sha256", "assumptions_sha256"):
    assert recipient_bundle[manifest_field] == source_bundle[manifest_field], manifest_field
assert kernel_recipient["kernel_replay"] == "accepted", kernel_recipient
assert kernel_source["kernel_replay"] == "accepted", kernel_source
assert kernel_recipient["specification_sha256"] == kernel_source["specification_sha256"]
assert kernel_recipient["root_artifact_sha256"] == kernel_source["root_artifact_sha256"]
print("portable recipient outcome matches the minimal replay (structural and kernel records distinct)")
PYTHON

# --- controls: missing and mismatched required external input -----------------
# Each negative case runs on its OWN valid portable copy (the positive
# artifact is never mutated) through the SAME checker procedure, asserting
# the exact exit code and diagnostic.

# Control 1: the Lean declaration removed from a separate portable copy.
mkdir -p "$work/missing-declaration"
cp -R "$recipient/bundle" "$work/missing-declaration/portable"
python3 - "$work/missing-declaration/portable/portable.json" <<'PY'
import json
import sys
p = json.load(open(sys.argv[1], encoding="utf-8"))
p["external_inputs"] = [e for e in p["external_inputs"] if "lean" not in e["name"].lower()]
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    json.dump(p, handle, indent=2)
PY
status=0
diagnostic=$(checker_procedure "$work/missing-declaration/portable/portable.json" "$LEAN" "$work" "$work/missing-result.json") || status=$?
test "$status" -eq 3 || { echo "control missing-declaration: exit $status (expected 3)" >&2; exit 1; }
test "${diagnostic#*external input missing: no Lean checker declared in the inventory}" != "$diagnostic" \
    || { echo "control missing-declaration: wrong diagnostic: $diagnostic" >&2; exit 1; }

# Control 2: the declared Lean digest altered in another separate copy.
mkdir -p "$work/changed-digest"
cp -R "$recipient/bundle" "$work/changed-digest/portable"
python3 - "$work/changed-digest/portable/portable.json" <<'PY'
import json
import sys
p = json.load(open(sys.argv[1], encoding="utf-8"))
for e in p["external_inputs"]:
    if "lean" in e["name"].lower():
        e["digest"] = "f" * 64
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    json.dump(p, handle, indent=2)
PY
status=0
diagnostic=$(checker_procedure "$work/changed-digest/portable/portable.json" "$LEAN" "$work" "$work/changed-result.json") || status=$?
test "$status" -eq 3 || { echo "control changed-digest: exit $status (expected 3)" >&2; exit 1; }
test "${diagnostic#*external input digest mismatch: the resolved checker does not match the declared digest}" != "$diagnostic" \
    || { echo "control changed-digest: wrong diagnostic: $diagnostic" >&2; exit 1; }

# The portable layer itself refuses a removed or altered external
# declaration against the source bundle records (exact diagnostics, exit 2).
mkdir -p "$work/check-removed" "$work/check-changed"
cp -R "$recipient/bundle" "$work/check-removed/portable"
cp -R "$recipient/bundle" "$work/check-changed/portable"
python3 - "$work/check-removed/portable/portable.json" "$work/check-changed/portable/portable.json" <<'PY'
import json
import sys
removed = json.load(open(sys.argv[1], encoding="utf-8"))
removed["external_inputs"] = [e for e in removed["external_inputs"] if "lean" not in e["name"].lower()]
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    json.dump(removed, handle, indent=2)
changed = json.load(open(sys.argv[2], encoding="utf-8"))
for e in changed["external_inputs"]:
    if "lean" in e["name"].lower():
        e["digest"] = "f" * 64
with open(sys.argv[2], "w", encoding="utf-8") as handle:
    json.dump(changed, handle, indent=2)
PY
status=0
"$cli" bundle portable check "$work/check-removed/portable" > "$output/check-removed.log" 2>&1 || status=$?
test "$status" -eq 2 || { echo "check-removed: exit $status (expected 2)" >&2; exit 1; }
grep -Fq 'the portable external inputs do not cover the source bundle declarations' "$output/check-removed.log" \
    || { echo "check-removed: wrong diagnostic" >&2; exit 1; }
status=0
"$cli" bundle portable check "$work/check-changed/portable" > "$output/check-changed.log" 2>&1 || status=$?
test "$status" -eq 2 || { echo "check-changed: exit $status (expected 2)" >&2; exit 1; }
grep -Fq 'external input does not match the source bundle declaration' "$output/check-changed.log" \
    || { echo "check-changed: wrong diagnostic" >&2; exit 1; }

# Replace one declaration with a duplicate of another while keeping the count.
mkdir -p "$work/check-duplicate"
cp -R "$recipient/bundle" "$work/check-duplicate/portable"
python3 - "$work/check-duplicate/portable/portable.json" <<'PYTHON'
import json
import sys
from pathlib import Path

path = Path(sys.argv[1])
manifest = json.loads(path.read_text(encoding="utf-8"))
tools = manifest["external_inputs"]
assert len(tools) >= 2 and tools[0] != tools[1], tools
tools[0] = tools[1]
path.write_text(json.dumps(manifest), encoding="utf-8")
PYTHON
status=0
"$cli" bundle portable check "$work/check-duplicate/portable" > "$output/check-duplicate.log" 2>&1 || status=$?
test "$status" -eq 2 || fail "check-duplicate: exit $status (expected 2)"
grep -Fq 'external input does not match the source bundle declaration' "$output/check-duplicate.log" \
    || fail "check-duplicate: wrong diagnostic"

# A different executable on an intact bundle must be refused before replay.
status=0
diagnostic=$(checker_procedure "$recipient/bundle/portable.json" /bin/false "$work" "$work/wrong-checker-result.json") || status=$?
test "$status" -eq 3 || fail "wrong-checker: exit $status (expected 3)"
test "$diagnostic" = "external input digest mismatch: the resolved checker does not match the declared digest" \
    || fail "wrong-checker: wrong diagnostic: $diagnostic"
test ! -e "$work/wrong-checker-result.json" || fail "wrong-checker: replay produced an output"
printf '%s\n' "$diagnostic" > "$output/wrong-checker.log"

# --- audit ---------------------------------------------------------------------
{
    echo "# Portable integration audit"
    echo "revision: $revision"
    echo "base: the merged #49 reference flow (real kernel receipts on both targets; the wasm bundle replayed)"
    echo "structural layer: bundle check (source), portable pack/check, recipient bundle copy"
    echo "kernel layer: the recipient replay with the resolved external checker, verified against"
    echo "  the declared digest before replaying; outcome recorded as evidence"
    echo "comparison: the portable recipient outcome matches the minimal replay"
    echo "  (structural fields and kernel records compared separately)"
    echo "controls: restricted snapshot excluded; safe-path pack/check refusals;"
    echo "  missing, altered and duplicate declarations refused; wrong checker refused before replay"
    echo "host: $(uname -s)-$(uname -m)"
} > "$output/audit.txt"

echo "PORTABLE INTEGRATION ACCEPTANCE VERIFIED"
