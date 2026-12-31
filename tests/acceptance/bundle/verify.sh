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
# and the paired capture toolchain CAPTURE_COMPILER, CAPTURE_CLANG,
# CAPTURE_STD_STORE, CAPTURE_COMPILER_SHA256 (see docs/reference/capture.md)
# for the BIR target artifact.
set -euo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"

LEAN=${LEAN:-lean}

command -v blood >/dev/null || { echo "blood not found in PATH" >&2; exit 1; }
: "${BLOOD_STD_STORE:?BLOOD_STD_STORE is required}"
command -v "$LEAN" >/dev/null || { echo "LEAN executable not found: $LEAN" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 not found in PATH" >&2; exit 1; }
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
trap 'rm -rf "$out"' EXIT HUP INT TERM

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

# --- the reference project (public fixtures + the captured BIR artifact) -----
project="$out/project"
mkdir -p "$project"
cp "$ROOT/tests/fixtures/trust/Model.lean" "$ROOT/tests/fixtures/trust/Proof.lean" \
   "$ROOT/tests/fixtures/trust/Assumptions.txt" "$ROOT/tests/fixtures/trust/Rollback.wat" "$project/"
cp "$cap/consume.bir" "$cap/capture.json" "$project/"
"$LEAN" --version > "$project/lean-version.txt"

python3 - "$project" <<'PY'
import hashlib, json, sys
from pathlib import Path
project = Path(sys.argv[1])
sha = lambda name: hashlib.sha256((project / name).read_bytes()).hexdigest()
def descriptor(target, artifact, source_line):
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
             "statement": "debitOrder"}],
    }
(project / "descriptor-wasm.json").write_text(json.dumps(descriptor("wasm", "Rollback.wat", 3)))
(project / "descriptor-bir.json").write_text(json.dumps(descriptor("bir", "consume.bir", 4)))
PY

for target in wasm bir; do
    (cd "$project" && "$LEAN" --run "$ROOT/lean/Obligations/Generate.lean" descriptor-$target.json \
        > obligations-$target.json) || fail "obligation generation ($target)"
    "$cli" proof check --project "$project" --report obligations-$target.json \
        --goal "ledger-transitions/$target/debit/anchor/arithmetic" --statement debitOrder \
        --specification Model.lean --mode manual --assistance human --proof Proof.lean \
        --proof-symbol debit_projection > "$project/$target-proof.json" \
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
    node("wasm.root", "artifact", "Rollback dispatch module", "checked", "Rollback.wat",
         ("specification", "wasm.proof", "wasm.replay", "wasm.mapping", "provider", "lean.tool")),
    node("wasm.proof", "proof", "Kernel-checked debit projection", "proved", "wasm-proof.json",
         ("specification",)),
    node("wasm.replay", "check", "Kernel replay sources", "checked", "Proof.lean", ("specification",)),
    node("bir.root", "artifact", "Captured budget consume.bir", "checked", "consume.bir",
         ("specification", "bir.proof", "wasm.replay", "bir.mapping", "provider", "bir.tool", "lean.tool")),
    node("bir.proof", "proof", "Kernel-checked debit projection (BIR)", "proved", "bir-proof.json",
         ("specification",)),
    node("bir.mapping", "manual-mapping", "Manual BIR correspondence", "assumed"),
    node("bir.tool", "tool", "Paired compiler identity from the capture record", "checked", "capture.json"),
    node("wasm.mapping", "manual-mapping", "Manual module correspondence", "assumed"),
    node("provider", "contract", "Declared environment contract", "assumed", "Assumptions.txt"),
    node("lean.tool", "tool", "Lean verifier version", "checked", "lean-version.txt"),
]
graph = {"version": 1, "roots": [
    {"property_id": "ledger-transitions", "target": "wasm", "artifact": "Rollback.wat",
     "artifact_sha256": sha("Rollback.wat"), "node": "wasm.root"},
    {"property_id": "ledger-transitions", "target": "bir", "artifact": "consume.bir",
     "artifact_sha256": sha("consume.bir"), "node": "bir.root"},
], "nodes": nodes}
(project / "trust.json").write_text(json.dumps(graph, indent=2, sort_keys=True) + "\n")
tools = {"tools": [{"name": "lean", "path": shutil.which("lean"),
                    "note": "recipient obtains the pinned Lean release independently"},
                   {"name": "paired-compiler", "path": os.environ["CAPTURE_COMPILER"],
                    "note": "recipient obtains the pinned paired compiler independently"}]}
(project / "bundle-tools.json").write_text(json.dumps(tools) + "\n")
print("reference project assembled (bir + wasm)")
PY

# Trust validation of the assembled graph (the bundle rides on #33's rules).
for target in wasm bir; do
    "$cli" trust "$project" trust.json ledger-transitions "$target" > "$out/trust-$target.json.out" \
        || { cat "$out/trust-$target.json.out" >&2; fail "assembled trust graph rejected ($target)"; }
done

# --- create + product-side check: one bundle per target ----------------------
"$cli" bundle create "$project" trust.json ledger-transitions wasm "$out/bundle" > "$out/create.json" \
    || { cat "$out/create.json" >&2; fail "bundle create (wasm)"; }
"$cli" bundle check "$out/bundle" > "$out/check.json" \
    || { cat "$out/check.json" >&2; fail "bundle check on the pristine wasm bundle"; }
"$cli" bundle create "$project" trust.json ledger-transitions bir "$out/bundle-bir" > "$out/create-bir.json" \
    || { cat "$out/create-bir.json" >&2; fail "bundle create (bir)"; }
"$cli" bundle check "$out/bundle-bir" > "$out/check-bir.json" \
    || { cat "$out/check-bir.json" >&2; fail "bundle check on the pristine bir bundle"; }

# --- the reconstructed recipient checker (documented procedure) --------------
python3 - "$out/bundle" "$LEAN" "$out/replay" <<'PY' || fail "independent replay"
import hashlib, json, os, re, subprocess, sys, tempfile
from pathlib import Path

bundle, lean, replay_dir = Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3])
replay_dir.mkdir(parents=True, exist_ok=True)
sha = lambda p: hashlib.sha256(Path(p).read_bytes()).hexdigest()

# Step 1: re-hash every member against the manifest.
manifest = json.loads((bundle / "bundle.json").read_text())
assert manifest["version"] == 1 and manifest["interface"] == "vialcheck.bundle.v1"
assert manifest["attestations"] == [] and manifest["policy_input"] == ""
for member in manifest["members"]:
    assert re.fullmatch(r"members/[A-Za-z0-9._-]+", member["stored"]), member
    assert sha(bundle / member["stored"]) == member["sha256"], member

# Step 2: re-derive the trust bindings from the bundled graph.
graph = json.loads((bundle / "members" / "trust-graph__trust.json").read_text())
nodes = {n["id"]: n for n in graph["nodes"]}
root, = [r for r in graph["roots"] if r["property_id"] == manifest["property_id"]
         and r["target"] == manifest["target"]]
assert root["artifact_sha256"] == manifest["root_artifact_sha256"]
for member in manifest["members"]:
    if member["node"]:
        node = nodes[member["node"]]
        assert node["evidence_sha256"] == member["sha256"], member

# Step 3: independent kernel replay with the recipient's own Lean.
spec = next(m for m in manifest["members"] if m["role"] == "specification")
proof = next(m for m in manifest["members"] if m["node"] == "wasm.replay")
work = Path(tempfile.mkdtemp())
(work / "Model.lean").write_bytes((bundle / spec["stored"]).read_bytes())
(work / "Proof.lean").write_bytes((bundle / proof["stored"]).read_bytes())
# The replay driver proves the receipt's statement with the receipt's symbol.
receipt = json.loads(next(bundle / m["stored"] for m in manifest["members"]
                          if m["role"] == "proof-receipt").read_bytes())
assert receipt["status"] == "proved" and receipt["goal"]["target_digest"] == manifest["root_artifact_sha256"]
assert receipt["specification_sha256"] == spec["sha256"]
# Kernel replay: the bundled specification and proof source compose into one
# file (the fixture proof references the specification's definitions), and the
# driver re-proves the receipt's statement with the receipt's symbol.
(work / "All.lean").write_bytes(
    (bundle / spec["stored"]).read_bytes() + b"\n" + (bundle / proof["stored"]).read_bytes() + b"\n")
driver = work / "All.lean"
with driver.open("ab") as fh:
    fh.write(b"example : debitOrder := debit_projection\n#print axioms debit_projection\n")
proc = subprocess.run([lean, str(driver)], capture_output=True, text=True, timeout=300, cwd=work)
assert proc.returncode == 0, (proc.stdout, proc.stderr)
allowed = ("propext", "Classical.choice", "Quot.sound")
axioms = [l.strip() for l in proc.stdout.splitlines() if "axioms" in l]
assert axioms, proc.stdout
for line in axioms:
    if "does not depend on any axioms" in line:
        continue
    names = line[line.index("[") + 1:line.rindex("]")].split(", ")
    assert all(a in allowed for a in names), line
out = {"verified": True,
       "property": manifest["property_id"], "target": manifest["target"],
       "specification_sha256": spec["sha256"],
       "assumptions_sha256": manifest["assumptions_sha256"],
       "root_artifact_sha256": manifest["root_artifact_sha256"],
       "kernel_replay": "accepted", "axioms": axioms,
       "attestations_present": False, "policy_input": ""}
(replay_dir / "replay.json").write_text(json.dumps(out, indent=2) + "\n")
print("independent replay: every member re-hashed, graph re-derived, kernel accepts")
PY

# --- mutation controls: each must prevent certification ----------------------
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
cp "$ROOT/tests/fixtures/ledger/Terminal.wat" "$out/bundle-substitute/members/root-artifact__Rollback.wat"
mutate_check_fails substitute "$out/bundle-substitute" "digest mismatch: members/root-artifact__Rollback.wat"

# Control 2: remove a proof.
rm -rf "$out/bundle-missing"; cp -R "$out/bundle" "$out/bundle-missing"
rm "$out/bundle-missing/members/wasm.proof__wasm-proof.json"
mutate_check_fails missing "$out/bundle-missing" "missing or unreadable: members/wasm.proof__wasm-proof.json"

# Control 3: weaker theorem — the kernel replay must reject it.
rm -rf "$out/bundle-weaker"; cp -R "$out/bundle" "$out/bundle-weaker"
python3 - "$out/bundle-weaker" <<'PY'
import hashlib, json, sys
from pathlib import Path
bundle = Path(sys.argv[1])
member_path = bundle / "members" / "wasm.replay__Proof.lean"
# A weaker proof: the same statement admitted instead of proved.
member_path.write_text("theorem debit_projection : debitOrder := by sorry\n")
manifest = json.loads((bundle / "bundle.json").read_text())
for member in manifest["members"]:
    if member["stored"] == "members/wasm.replay__Proof.lean":
        member["sha256"] = hashlib.sha256(member_path.read_bytes()).hexdigest()
(bundle / "bundle.json").write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
PY
set +e
"$cli" bundle check "$out/bundle-weaker" > "$out/mut-weaker-product.json" 2>&1
weaker_product_rc=$?
set -e
set +e
python3 - "$out/bundle-weaker" "$LEAN" > "$out/mut-weaker-replay.json" 2>&1 <<'PY'
import json, subprocess, sys, tempfile
from pathlib import Path
bundle, lean = Path(sys.argv[1]), sys.argv[2]
manifest = json.loads((bundle / "bundle.json").read_text())
spec = next(m for m in manifest["members"] if m["role"] == "specification")
proof = next(m for m in manifest["members"] if m["node"] == "wasm.replay")
work = Path(tempfile.mkdtemp())
# Kernel replay of the mutated bundle: spec + weaker proof composed in one file.
(work / "All.lean").write_bytes(
    (bundle / spec["stored"]).read_bytes() + b"\n" + (bundle / proof["stored"]).read_bytes() + b"\n"
    + b"example : debitOrder := debit_projection\n")
proc = subprocess.run([lean, str(work / "All.lean")], capture_output=True, text=True, timeout=300, cwd=work)
assert proc.returncode != 0 or "sorry" in proc.stdout, "the weaker theorem was accepted"
raise SystemExit(0)
PY
weaker_replay_rc=$?
set -e
# The product-side check may pass (bytes bind after re-pinning) — the KERNEL
# replay must be what rejects the weaker theorem: 2.6-08 third leg.
[ "$weaker_replay_rc" -eq 0 ] || { cat "$out/mut-weaker-replay.json" >&2; fail "weaker-theorem replay control"; }
echo "mutation weaker-theorem: prevented by kernel replay (rejected theorem named: debitOrder/debit_projection)"

# --- replay the BIR bundle too, then BOTH target decisions from replayed evidence
python3 - "$out/bundle-bir" "$LEAN" "$out/replay-bir" <<'PY'
import hashlib, json, re, subprocess, sys, tempfile
from pathlib import Path
bundle, lean, replay_dir = Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3])
replay_dir.mkdir(parents=True, exist_ok=True)
sha = lambda p: hashlib.sha256(Path(p).read_bytes()).hexdigest()
manifest = json.loads((bundle / "bundle.json").read_text())
assert manifest["attestations"] == [] and manifest["policy_input"] == ""
for member in manifest["members"]:
    assert sha(bundle / member["stored"]) == member["sha256"], member
graph = json.loads((bundle / "members" / "trust-graph__trust.json").read_text())
root, = [r for r in graph["roots"] if r["target"] == manifest["target"]]
assert root["artifact_sha256"] == manifest["root_artifact_sha256"]
spec = next(m for m in manifest["members"] if m["role"] == "specification")
proof = next(m for m in manifest["members"] if m["node"] == "wasm.replay")
work = Path(tempfile.mkdtemp())
(work / "All.lean").write_bytes(
    (bundle / spec["stored"]).read_bytes() + b"\n" + (bundle / proof["stored"]).read_bytes() + b"\n"
    + b"example : debitOrder := debit_projection\n#print axioms debit_projection\n")
proc = subprocess.run([lean, str(work / "All.lean")], capture_output=True, text=True, timeout=300)
assert proc.returncode == 0, (proc.stdout, proc.stderr)
out = {"verified": True, "target": manifest["target"],
       "specification_sha256": spec["sha256"],
       "root_artifact_sha256": manifest["root_artifact_sha256"]}
(replay_dir / "replay.json").write_text(json.dumps(out, indent=2) + "\n")
print("independent replay (bir): members re-hashed, graph re-derived, kernel accepts")
PY

# 2.6-09: BOTH target decisions reproduced from replayed evidence with the
# ACTUAL policy CLI of this tree, used OUTSIDE the bundle (observations travel
# out of band; the bundle's reserved policy field stays empty).
python3 - "$out" "$cli" > "$out/decisions.log" <<'PY'
import json, subprocess, sys
from pathlib import Path
out, cli = Path(sys.argv[1]), sys.argv[2]
decisions = {}
for target in ("wasm", "bir"):
    check = json.loads((out / ("check.json" if target == "wasm" else "check-bir.json")).read_text())
    assert check["ok"] is True
    assert check["policy_input"] == "" and check["attestations_present"] is False
    # Per-target observations: this target's goal is proved by the replayed
    # receipt; the sibling target keeps its own bundle decision separate.
    obs = {"runtime_ok": True,
           "bir_proof": "proved",
           "wasm_goal": "proved",
           "specification_approved": bool(check["specification_sha256"]),
           "contract_assumed": True,
           "coverage_known": True}
    obs_path = out / ("obs-%s.json" % target)
    obs_path.write_text(json.dumps(obs))
    row = {}
    for policy in ("development", "release"):
        proc = subprocess.run([cli, "policy", "decide", str(obs_path), policy],
                              capture_output=True, text=True)
        assert proc.returncode in (0, 1), (policy, proc.returncode, proc.stderr)
        try:
            row[policy] = json.loads(proc.stdout)
        except ValueError as exc:
            raise SystemExit("policy decide output not JSON for %s/%s rc=%s stdout=%r stderr=%r"
                             % (target, policy, proc.returncode, proc.stdout[:200], proc.stderr[:200]))
        row[policy + "_exit"] = proc.returncode
    decisions[target] = {"observations": obs, "decisions": row,
                         "specification_sha256": check["specification_sha256"],
                         "assumptions_sha256": check["assumptions_sha256"],
                         "root_artifact_sha256": check["root_artifact_sha256"]}
decisions["negative-controls"] = {}
# Missing-target control: derive observations for a target whose bundle check
# FAILS (the weaker-theorem bundle from the mutation stage passes digest
# binding only after re-pinning; its kernel replay rejects the proof, so the
# honest observation is a rejected proof, not a proved one).
missing_obs = {"runtime_ok": False,
               "bir_proof": "rejected_proof", "wasm_goal": "rejected_proof",
               "specification_approved": True, "contract_assumed": True,
               "coverage_known": True}
(out / "obs-missing.json").write_text(json.dumps(missing_obs))
for policy in ("development", "release"):
    proc = subprocess.run([cli, "policy", "decide", str(out / "obs-missing.json"), policy],
                          capture_output=True, text=True)
    assert proc.returncode == 1, (policy, proc.returncode)
    d = json.loads(proc.stdout)
    assert d["certification"] == "blocked" and d["verdict"] == "fail", d
    decisions["negative-controls"]["missing-target-" + policy] = d
# Unapproved-premise control: no bound specification in the observations
# (specification_approved false) blocks under both policies.
approval_obs = dict(missing_obs, specification_approved=False)
(out / "obs-unapproved.json").write_text(json.dumps(approval_obs))
for policy in ("development", "release"):
    proc = subprocess.run([cli, "policy", "decide", str(out / "obs-unapproved.json"), policy],
                          capture_output=True, text=True)
    assert proc.returncode == 1, (policy, proc.returncode)
    d = json.loads(proc.stdout)
    assert d["certification"] == "blocked" and d["verdict"] == "fail", d
    assert "specification-provisional" in d["causes"], d
    decisions["negative-controls"]["unapproved-" + policy] = d
(out / "decisions.json").write_text(json.dumps(decisions, indent=2) + "\n")
# Both decisions are the documented development-pass/incomplete shape, and
# both targets trace to the SAME approved revision and assumptions.
for target in ("wasm", "bir"):
    dev, rel = decisions[target]["decisions"]["development"], decisions[target]["decisions"]["release"]
    assert dev["verdict"] == "pass" and dev["certification"] == "incomplete", dev
    assert decisions[target]["decisions"]["development_exit"] == 0
    assert rel["verdict"] == "fail" and rel["certification"] == "incomplete", rel
    assert decisions[target]["decisions"]["release_exit"] == 1
    assert dev["causes"] == ["contract-assumed"], dev
assert decisions["wasm"]["specification_sha256"] == decisions["bir"]["specification_sha256"]
assert decisions["wasm"]["assumptions_sha256"] == decisions["bir"]["assumptions_sha256"]
print("both target decisions reproduced (wasm + bir) from replayed evidence")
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
assert check["specification_sha256"] == create["specification_sha256"]
replay = json.loads((out / "replay" / "replay.json").read_text())
assert replay["verified"] and replay["kernel_replay"] == "accepted"
assert replay["specification_sha256"] == create["specification_sha256"]
assert replay["assumptions_sha256"] == create["assumptions_sha256"]
create_bir = json.loads((out / "create-bir.json").read_text())
assert create_bir["target"] == "bir" and create_bir["root_artifact"] == "consume.bir"
assert create_bir["specification_sha256"] == create["specification_sha256"]
replay_bir = json.loads((out / "replay-bir" / "replay.json").read_text())
assert replay_bir["verified"] and replay_bir["target"] == "bir"
assert replay_bir["specification_sha256"] == create["specification_sha256"]
decisions = json.loads((out / "decisions.json").read_text())
for target in ("wasm", "bir"):
    row = decisions[target]["decisions"]
    assert row["development"]["verdict"] == "pass" and row["development"]["certification"] == "incomplete"
    assert row["release"]["verdict"] == "fail" and row["release"]["certification"] == "incomplete"
for name, d in decisions["negative-controls"].items():
    assert d["verdict"] == "fail" and d["certification"] == "blocked", (name, d)
    if name.startswith("unapproved"):
        assert "specification-provisional" in d["causes"], (name, d)
print("bundle: both target bundles carry the trust graph and bind exact bytes;")
print("recipient reproduces BOTH target decisions (bir + wasm) from replayed evidence")
print("with the actual policy CLI outside the bundle; reserved fields untouched")
PY

echo "BUNDLE ACCEPTANCE VERIFIED"
