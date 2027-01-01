#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
output=${1:-$(mktemp -d)}
unset PYTHONOPTIMIZE
mkdir -p "$output"
output=$(cd -- "$output" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fixtures="$root/tests/fixtures/baseline"

# The wired vialcheck CLI, built through the standard staging so the pure
# baseline module and the baseline command are part of the product build.
(cd "$root" && sh build.sh "$work/bin")
cli="$work/bin/vialcheck"
test -x "$cli"

# First capability assertion: capturing an immutable baseline from a verified
# snapshot must succeed through the public CLI.
set +e
"$cli" baseline capture "$fixtures/base-snapshot.json" > "$work/probe-baseline.json" 2> "$work/probe-baseline.err"
probe_rc=$?
set -e
if [ "$probe_rc" -ne 0 ]; then
    echo "FAIL: vialcheck baseline capture exited $probe_rc (expected 0)" >&2
    cat "$work/probe-baseline.json" "$work/probe-baseline.err" >&2 2>/dev/null || true
    exit 1
fi

# Stage the pure baseline comparator and its runner as a flat blood package and
# build the standalone baseline CLI.
mkdir -p "$work/stage"
cp "$root/src/policy/baseline.blood" "$work/stage/baseline.blood"
cp "$root/src/policy/baseline_runner.blood" "$work/stage/baseline_runner.blood"
cp "$root/package.blood" "$work/stage/package.blood"
cp "$root/package.lock" "$work/stage/package.lock"
(cd "$work/stage" && blood pkg fetch)
(cd "$work/stage" && blood --all-errors build --dev vialcheck_policy_baseline_runner.main -o "$work/baseline-runner")
runner="$work/baseline-runner"

python3 - "$runner" "$cli" "$fixtures" "$output" <<'PYTHON'
import hashlib
import json
import subprocess
import sys

runner, cli, fixtures, out_dir = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]

BIR1 = "7c2f0a27dc13cfd4d926823ec58f5b16270b481313d217035590a32753ca640f"
WASM1 = "ad2c0cdbb19bc8e718de47fb647f80caf94ea09371c3c103bc28c23b128e7bc3"
WASM2 = "31a503cf6efd3b44ea09ca301e4cc5cb5e4e545e8402795fd71e4268de320c18"
STATUSES = ["proved", "refuted", "open", "rejected_proof", "resource_limit", "infrastructure_error"]

failures = []
log = open(f"{out_dir}/comparisons.jsonl", "w", encoding="utf-8")

def check(label, condition, detail):
    if not condition:
        failures.append(f"{label}: {detail}")

def run_tool(interface, *args):
    proc = subprocess.run([interface, *args], capture_output=True, text=True)
    return proc.returncode, proc.stdout

def decode_or_fail(label, text):
    try:
        return json.loads(text)
    except ValueError:
        check(f"{label} json", False, f"unparseable output: {text[:160]}")
        return None

def load_fixture(name):
    with open(f"{fixtures}/{name}", encoding="utf-8") as handle:
        return json.load(handle)

def materialize(name, baseline_id, target_dir, suffix=""):
    doc = load_fixture(name)
    doc["baseline_id"] = baseline_id
    path = f"{target_dir}/{name}{suffix}"
    with open(path, "w", encoding="utf-8") as handle:
        json.dump(doc, handle)
    return path

def compare_both(label, snapshot_path, baseline_path, work):
    """Run one comparison through both interfaces; log and return (rc, report, stdout)."""
    rc_r, out_r = run_tool(runner, "compare", snapshot_path, baseline_path)
    rc_c, out_c = run_tool(cli, "baseline", "compare", snapshot_path, baseline_path)
    check(f"{label} interface-status", rc_r == rc_c, f"runner {rc_r} vs cli {rc_c}")
    check(f"{label} interface-output", out_r == out_c,
          f"runner and cli documents differ:\nrunner: {out_r[:200]}\ncli:    {out_c[:200]}")
    report = decode_or_fail(label, out_r)
    log.write(json.dumps({"case": label, "status": rc_r, "report": report}) + "\n")
    return rc_r, report, out_r

# --- capture: freeze the immutable baseline from the origin snapshot ----------
rc, out = run_tool(runner, "capture", f"{fixtures}/base-snapshot.json")
check("capture status", rc == 0, f"exit {rc}: {out[:200]}")
baseline_doc = decode_or_fail("capture", out)
captured_id = baseline_doc["baseline_id"] if baseline_doc else ""
check("capture id shape", len(captured_id) == 64 and all(c in "0123456789abcdef" for c in captured_id),
      f"baseline_id not a sha256 digest: {captured_id!r}")
check("capture revision", baseline_doc and baseline_doc["revision"] == "9d3f21c",
      f"revision {baseline_doc and baseline_doc.get('revision')!r}")
check("capture schema", baseline_doc and baseline_doc["schema_version"] == 1, "schema_version must be 1")

# The identity must bind the frozen content: capture is deterministic and the
# wired CLI produces the same immutable document.
rc2, out2 = run_tool(runner, "capture", f"{fixtures}/base-snapshot.json")
check("capture determinism", out2 == out, "two captures of one snapshot differ")
rc3, out3 = run_tool(cli, "baseline", "capture", f"{fixtures}/base-snapshot.json")
check("capture interface-status", rc3 == 0, f"cli capture exit {rc3}")
check("capture interface-output", out3 == out, "cli and runner capture documents differ")

baseline_path = f"{out_dir}/baseline.json"
with open(baseline_path, "w", encoding="utf-8") as handle:
    handle.write(out)
baseline_digest_before = hashlib.sha256(open(baseline_path, "rb").read()).hexdigest()

import tempfile
scratch = tempfile.mkdtemp()

# --- 2.6-04: configured baseline blocks newly open proofs and new assumptions --
CASES = [
    ("open-proof", "run-open-proof.json", 1, "regression",
     ["lost-proof:ledger.conservation:wasm:open"]),
    ("new-assumption", "run-new-assumption.json", 1, "regression",
     ["new-assumption:ledger.monotonic-spend:premises.deterministic-env"]),
    ("removed-property", "run-removed-property.json", 1, "regression",
     ["removed-property:ledger.conservation"]),
    ("target-change", "run-target-change.json", 1, "regression",
     [f"target-change:ledger.conservation:wasm:{WASM1}->{WASM2}"]),
    ("removed-target", "run-removed-target.json", 1, "regression",
     ["removed-target:ledger.conservation:wasm"]),
    ("assumption-unapproved", "run-assumption-unapproved.json", 1, "regression",
     ["assumption-unapproved:ledger.conservation:env.reply-or-timeout"]),
    ("behavior-regression", "run-behavior-regression.json", 1, "regression",
     ["behavior-regression:retransmit.single-charge"]),
    ("coverage-removed", "run-coverage-removed.json", 1, "regression",
     ["coverage-removed:rollback.refund-once"]),
]
for label, fixture, want_rc, want_verdict, want_regressions in CASES:
    snap = materialize(fixture, captured_id, scratch)
    rc, report, _ = compare_both(label, snap, baseline_path, scratch)
    check(f"{label} status", rc == want_rc, f"exit {rc}, expected {want_rc}")
    check(f"{label} verdict", report and report["verdict"] == want_verdict,
          f"verdict {report and report.get('verdict')!r}")
    check(f"{label} regressions", report and sorted(report["regressions"]) == sorted(want_regressions),
          f"expected {sorted(want_regressions)} got {report and report.get('regressions')}")
    for named in want_regressions:
        parts = named.split(":")
        if parts[0] in ("lost-proof", "new-assumption", "removed-property", "target-change",
                        "removed-target", "assumption-unapproved"):
            property_id = parts[1]
            affected = any(property_id in r for r in report["regressions"]) if report else False
            check(f"{label} names-property", affected,
                  f"no regression names the affected property {property_id}")
    check(f"{label} baseline-binding", report and report["baseline_id"] == captured_id,
          "report must retain the identity of the baseline it compared against")

# --- 2.6-06: a clean improvement reports added guarantees, modifies nothing ----
snap = materialize("run-improvement.json", captured_id, scratch)
rc, report, _ = compare_both("improvement", snap, baseline_path, scratch)
check("improvement status", rc == 0, f"exit {rc}, expected 0")
check("improvement verdict", report and report["verdict"] == "clean",
      f"verdict {report and report.get('verdict')!r}")
want_improvements = [
    "proved:progress.termination:wasm",
    "added-property:terminal.absorbing",
    "assumption-added:terminal.absorbing:state.initialized",
    "scenario-added:terminal.no-effect-after-final",
]
check("improvement gains", report and sorted(report["improvements"]) == sorted(want_improvements),
      f"expected {sorted(want_improvements)} got {report and report.get('improvements')}")
check("improvement no-regressions", report and report["regressions"] == [],
      f"regressions {report and report.get('regressions')}")
check("improvement unchanged", report and report["unchanged"] == 5,
      f"unchanged {report and report.get('unchanged')}")
check("improvement retains-baseline-identity", report and report["baseline_id"] == captured_id,
      "improvement must retain the baseline identity")
baseline_digest_after = hashlib.sha256(open(baseline_path, "rb").read()).hexdigest()
check("improvement baseline-immutable", baseline_digest_after == baseline_digest_before,
      "historical baseline evidence was modified by a comparison")

# Unrelated edit: guarantees unchanged, revision changed -> clean, no changes.
snap = materialize("run-unrelated-edit.json", captured_id, scratch)
rc, report, _ = compare_both("unrelated-edit", snap, baseline_path, scratch)
check("unrelated-edit status", rc == 0, f"exit {rc}")
check("unrelated-edit verdict", report and report["verdict"] == "clean",
      f"verdict {report and report.get('verdict')!r}")
check("unrelated-edit quiet", report and report["regressions"] == [] and report["improvements"] == [],
      f"expected no changes, got {report and report.get('regressions')} / {report and report.get('improvements')}")
check("unrelated-edit unchanged", report and report["unchanged"] == 5,
      f"unchanged {report and report.get('unchanged')}")

# Determinism: the same comparison twice yields the identical document.
snap = materialize("run-open-proof.json", captured_id, scratch, suffix="-det")
rc_a, _, out_a = compare_both("determinism-a", snap, baseline_path, scratch)
rc_b, _, out_b = compare_both("determinism-b", snap, baseline_path, scratch)
check("determinism", out_a == out_b, "repeated comparison is not byte-identical")

# --- 2.6-05 second half + input diagnoses: distinct verdicts, exit 2 ------------
def diagnose(label, args_runner, args_cli, want_verdict, same_output=True):
    rc_r, out_r = run_tool(runner, *args_runner)
    rc_c, out_c = run_tool(cli, "baseline", *args_cli)
    check(f"{label} status", rc_r == 2 and rc_c == 2, f"runner {rc_r} cli {rc_c}, expected 2")
    # The usage message names its own interface; every other diagnosis document
    # must be identical through both interfaces.
    if same_output:
        check(f"{label} interface-output", out_r == out_c, f"runner/cli differ: {out_r[:120]} vs {out_c[:120]}")
    report = decode_or_fail(label, out_r)
    report_c = decode_or_fail(f"{label}-cli", out_c)
    check(f"{label} verdict", report and report["verdict"] == want_verdict,
          f"verdict {report and report.get('verdict')!r}, expected {want_verdict!r}")
    check(f"{label} cli-verdict", report_c and report_c["verdict"] == want_verdict,
          f"cli verdict {report_c and report_c.get('verdict')!r}, expected {want_verdict!r}")
    log.write(json.dumps({"case": label, "status": rc_r, "report": report}) + "\n")
    return report

snap = materialize("run-open-proof.json", captured_id, scratch, suffix="-miss")
diagnose("missing-baseline", ["compare", snap, f"{scratch}/absent.json"],
         ["compare", snap, f"{scratch}/absent.json"], "missing-baseline")

raw = f"{fixtures}/run-open-proof.json"  # baseline_id stays empty: nothing requested
diagnose("unrequested-baseline", ["compare", raw, baseline_path],
         ["compare", raw, baseline_path], "missing-baseline")

unknown = f"{scratch}/unknown-request.json"
doc = load_fixture("run-open-proof.json")
doc["baseline_id"] = "00" * 32
with open(unknown, "w", encoding="utf-8") as handle:
    json.dump(doc, handle)
report = diagnose("unknown-baseline", ["compare", unknown, baseline_path],
                  ["compare", unknown, baseline_path], "unknown-baseline")
check("unknown-baseline names-request", report and report["diagnostic"].find("00" * 32) >= 0,
      "diagnostic must name the requested baseline identity")

tampered = f"{scratch}/baseline-tampered.json"
doc = json.loads(out)
for prop in doc["properties"]:
    if prop["property_id"] == "ledger.monotonic-spend":
        for target in prop["targets"]:
            if target["target"] == "bir":
                target["status"] = "open"
with open(tampered, "w", encoding="utf-8") as handle:
    json.dump(doc, handle)
diagnose("tampered-baseline", ["compare", materialize("run-open-proof.json", captured_id, scratch, suffix="-tam"),
                               tampered],
         ["compare", materialize("run-open-proof.json", captured_id, scratch, suffix="-tam2"),
          tampered], "tampered-baseline")

malformed_snap = f"{scratch}/malformed-snapshot.json"
doc = load_fixture("run-open-proof.json")
doc["properties"][0]["targets"][1]["status"] = "sorta-proved"
with open(malformed_snap, "w", encoding="utf-8") as handle:
    json.dump(doc, handle)
diagnose("malformed-snapshot", ["compare", malformed_snap, baseline_path],
         ["compare", malformed_snap, baseline_path], "malformed-snapshot")

malformed_base = f"{scratch}/malformed-baseline.json"
doc = json.loads(out)
doc["schema_version"] = 2
with open(malformed_base, "w", encoding="utf-8") as handle:
    json.dump(doc, handle)
diagnose("malformed-baseline", ["compare", materialize("run-open-proof.json", captured_id, scratch, suffix="-mb"),
                                malformed_base],
         ["compare", materialize("run-open-proof.json", captured_id, scratch, suffix="-mb2"),
          malformed_base], "malformed-baseline")

diagnose("usage-error", ["compare"], ["compare"], "usage-error", same_output=False)

# --- enumeration: the comparison rules hold over synthesized mutations ---------
def mutate(base_doc, revision, property_id, target_name, status=None, digest=None,
           drop_property=None, drop_target=None, assumptions=None, scenarios=None):
    doc = json.loads(json.dumps(base_doc))
    doc["revision"] = revision
    doc["baseline_id"] = captured_id
    if drop_property:
        doc["properties"] = [p for p in doc["properties"] if p["property_id"] != drop_property]
        return doc
    if scenarios is not None:
        doc["scenarios"] = scenarios
        return doc
    for prop in doc["properties"]:
        if prop["property_id"] == property_id:
            if drop_target:
                prop["targets"] = [t for t in prop["targets"] if t["target"] != drop_target]
                return doc
            if assumptions is not None:
                prop["assumptions"] = assumptions
                return doc
            for target in prop["targets"]:
                if target["target"] == target_name:
                    if status is not None:
                        target["status"] = status
                    if digest is not None:
                        target["target_digest"] = digest
    return doc

def write_doc(doc, name):
    path = f"{scratch}/{name}"
    with open(path, "w", encoding="utf-8") as handle:
        json.dump(doc, handle)
    return path

base_doc = json.loads(out)
base_doc_raw = json.loads(out)
base_doc_raw["baseline_id"] = ""

PROPERTIES = ["ledger.conservation", "ledger.monotonic-spend", "progress.termination"]

# every non-proved status on a proved baseline goal is a blocking lost proof
for status in [s for s in STATUSES if s != "proved"]:
    doc = mutate(base_doc, "mut", "ledger.conservation", "wasm", status=status)
    rc, report, _ = compare_both(f"enum-lost-{status}", write_doc(doc, f"enum-lost-{status}.json"),
                                 baseline_path, scratch)
    check(f"enum-lost-{status} status", rc == 1, f"exit {rc}")
    check(f"enum-lost-{status} named", report and
          f"lost-proof:ledger.conservation:wasm:{status}" in report["regressions"],
          f"regressions {report and report.get('regressions')}")

# a refutation on a previously open goal is a distinct named regression
doc = mutate(base_doc, "mut", "progress.termination", "wasm", status="refuted")
rc, report, _ = compare_both("enum-refuted-open", write_doc(doc, "enum-refuted-open.json"),
                             baseline_path, scratch)
check("enum-refuted-open status", rc == 1, f"exit {rc}")
check("enum-refuted-open named", report and "refuted:progress.termination:wasm" in report["regressions"],
      f"regressions {report and report.get('regressions')}")

# removing any property blocks
for prop in PROPERTIES:
    doc = mutate(base_doc, "mut", prop, None, drop_property=prop)
    rc, report, _ = compare_both(f"enum-removed-{prop}", write_doc(doc, f"enum-removed-{prop}.json"),
                                 baseline_path, scratch)
    check(f"enum-removed-{prop} status", rc == 1, f"exit {rc}")
    check(f"enum-removed-{prop} named", report and f"removed-property:{prop}" in report["regressions"],
          f"regressions {report and report.get('regressions')}")

# changing any target digest blocks even when the goal stays proved
for prop, target, digest in [("ledger.conservation", "bir", "11" * 32),
                             ("ledger.monotonic-spend", "wasm", WASM2),
                             ("progress.termination", "wasm", "22" * 32)]:
    doc = mutate(base_doc, "mut", prop, target, digest=digest)
    name = f"enum-target-{prop}-{target}"
    rc, report, _ = compare_both(name, write_doc(doc, f"{name}.json"), baseline_path, scratch)
    check(f"{name} status", rc == 1, f"exit {rc}")
    check(f"{name} named", report and
          any(r.startswith(f"target-change:{prop}:{target}:") for r in report["regressions"]),
          f"regressions {report and report.get('regressions')}")

# dropping any target blocks
doc = mutate(base_doc, "mut", "ledger.monotonic-spend", None, drop_target="wasm")
rc, report, _ = compare_both("enum-dropped-target", write_doc(doc, "enum-dropped-target.json"),
                             baseline_path, scratch)
check("enum-dropped-target status", rc == 1, f"exit {rc}")
check("enum-dropped-target named", report and
      "removed-target:ledger.monotonic-spend:wasm" in report["regressions"],
      f"regressions {report and report.get('regressions')}")

# an unapproved assumption on any property blocks and names the property
for prop in PROPERTIES:
    doc = mutate(base_doc, "mut", prop, None,
                 assumptions=[{"id": "premises.hidden-lemma", "approved": False}])
    name = f"enum-new-assumption-{prop}"
    rc, report, _ = compare_both(name, write_doc(doc, f"{name}.json"), baseline_path, scratch)
    check(f"{name} status", rc == 1, f"exit {rc}")
    check(f"{name} named", report and
          f"new-assumption:{prop}:premises.hidden-lemma" in report["regressions"],
          f"regressions {report and report.get('regressions')}")

# proving a baseline-open goal is a clean improvement; approving is too
doc = mutate(base_doc, "mut", "progress.termination", "wasm", status="proved")
rc, report, _ = compare_both("enum-proved-open", write_doc(doc, "enum-proved-open.json"),
                             baseline_path, scratch)
check("enum-proved-open status", rc == 0, f"exit {rc}")
check("enum-proved-open gain", report and "proved:progress.termination:wasm" in report["improvements"],
      f"improvements {report and report.get('improvements')}")

approved_base = json.loads(json.dumps(base_doc_raw))
for prop in approved_base["properties"]:
    if prop["property_id"] == "ledger.conservation":
        prop["assumptions"][0]["approved"] = False
rc, approved_out = run_tool(runner, "capture", write_doc(approved_base, "approved-base.json"))
check("approved-capture status", rc == 0, f"exit {rc}")
approved = json.loads(approved_out)
approved_path = write_doc(approved, "approved-baseline.json")
run_doc = mutate(base_doc, "mut", None, None)
run_doc["baseline_id"] = approved["baseline_id"]
rc, report, _ = compare_both("enum-assumption-approved", write_doc(run_doc, "enum-assumption-approved.json"),
                             approved_path, scratch)
check("enum-assumption-approved status", rc == 0, f"exit {rc}")
check("enum-assumption-approved gain", report and
      "assumption-approved:ledger.conservation:env.reply-or-timeout" in report["improvements"],
      f"improvements {report and report.get('improvements')}")

# scenario coverage: removal, divergence and unavailability all block
scenarios = [s for s in base_doc["scenarios"] if s["scenario_id"] != "rollback.refund-once"]
doc = mutate(base_doc, "mut", None, None, scenarios=scenarios)
rc, report, _ = compare_both("enum-scenario-removed", write_doc(doc, "enum-scenario-removed.json"),
                             baseline_path, scratch)
check("enum-scenario-removed status", rc == 1, f"exit {rc}")
check("enum-scenario-removed named", report and "coverage-removed:rollback.refund-once" in report["regressions"],
      f"regressions {report and report.get('regressions')}")

for verdict, expected_name in [("diverged", "behavior-regression"), ("unavailable", "coverage-unavailable")]:
    scenarios = [{"scenario_id": "retransmit.single-charge", "verdict": verdict},
                 {"scenario_id": "rollback.refund-once", "verdict": "matched"}]
    doc = mutate(base_doc, "mut", None, None, scenarios=scenarios)
    name = f"enum-scenario-{verdict}"
    rc, report, _ = compare_both(name, write_doc(doc, f"{name}.json"), baseline_path, scratch)
    check(f"{name} status", rc == 1, f"exit {rc}")
    check(f"{name} named", report and f"{expected_name}:retransmit.single-charge" in report["regressions"],
          f"regressions {report and report.get('regressions')}")

# a regression still blocks after an improvement was reported: the comparison
# always binds to the original immutable baseline.
snap = materialize("run-open-proof.json", captured_id, scratch, suffix="-post")
rc, report, _ = compare_both("post-improvement-block", snap, baseline_path, scratch)
check("post-improvement-block status", rc == 1, f"exit {rc}")

# capture freezes any snapshot, including one that requests a baseline
rc, out_c2 = run_tool(runner, "capture", materialize("run-open-proof.json", captured_id, scratch, suffix="-cap"))
check("capture-of-run status", rc == 0, f"exit {rc}")
doc = decode_or_fail("capture-of-run", out_c2)
check("capture-of-run identity", doc and doc["baseline_id"] != captured_id,
      "capture must compute a fresh identity, not inherit the request")
check("capture-of-run revision", doc and doc["revision"] == "e77b0a4", "revision must come from the snapshot")

# --- baseline immutability across the whole run ---------------------------------
baseline_digest_final = hashlib.sha256(open(baseline_path, "rb").read()).hexdigest()
check("baseline-immutable-final", baseline_digest_final == baseline_digest_before,
      "the baseline document changed during the acceptance run")

log.close()

# --- audit ---------------------------------------------------------------------
counts = {}
for line in open(f"{out_dir}/comparisons.jsonl", encoding="utf-8"):
    entry = json.loads(line)
    verdict = entry["report"]["verdict"] if entry["report"] else "unparseable"
    counts[verdict] = counts.get(verdict, 0) + 1
with open(f"{out_dir}/audit.txt", "w", encoding="utf-8") as audit:
    audit.write("# Baseline regression comparison audit\n")
    audit.write("comparator: pure comparison of stable property and target identifiers\n")
    audit.write("  against a content-addressed immutable baseline; no side effects\n")
    audit.write(f"baseline identity: {captured_id}\n")
    audit.write(f"baseline digest (before == after): {baseline_digest_before == baseline_digest_final}\n")
    audit.write(f"comparisons logged: {sum(counts.values())}\n")
    for verdict in sorted(counts):
        audit.write(f"  {verdict}: {counts[verdict]}\n")
    audit.write("log: comparisons.jsonl\n")

if failures:
    for failure in failures:
        print("FAIL:", failure)
    raise SystemExit(1)
print("BASELINE REGRESSION COMPARISON ACCEPTANCE VERIFIED")
PYTHON

# --- End-to-end control: actual invalidation evidence feeds the baseline ---
# The run documents are built from the live verification flow (the issue 36
# cache over the diamond fixture) with one evidence join per field: proof
# statuses come from the non-executable probes and real recomputes, the
# target digests are the artifact digest (stable across a premise-only
# edit), and the approved assumptions come from the checked approval
# receipt for the SAME property, specification and assumption bytes.

diamond="$work/diamond"
mkdir -p "$diamond"
cp "$root/tests/fixtures/invalidate/GoalSpec.lean" "$diamond/"
cp "$root/tests/fixtures/invalidate/program.blood" "$diamond/"
cp "$root/tests/fixtures/invalidate/Assumptions.txt" "$diamond/"
cp "$root/tests/fixtures/invalidate/owner-approval.json" "$diamond/"
python3 - "$root" "$diamond" <<'PYE2E'
import hashlib, json, sys
from pathlib import Path
root, project = Path(sys.argv[1]), Path(sys.argv[2])
descriptor = json.loads((root / "tests/fixtures/invalidate/descriptor.json").read_text())
descriptor["specification_sha256"] = hashlib.sha256(
    (project / "GoalSpec.lean").read_bytes()).hexdigest()
assert descriptor["assumptions_sha256"] == hashlib.sha256(
    (project / "Assumptions.txt").read_bytes()).hexdigest(), \
    "the descriptor must bind the real assumption bytes"
(project / "descriptor.json").write_text(json.dumps(descriptor))
PYE2E

LEAN_BIN=${LEAN:-lean}
"$LEAN_BIN" --run "$root/lean/Obligations/Generate.lean" "$diamond/descriptor.json" \
    > "$diamond/obligations.json"

python3 - "$cli" "$diamond" "$root" "$LEAN_BIN" <<'PYE2E2'
import hashlib, json, shutil, subprocess, sys, os
from pathlib import Path
cli, diamond, root, lean = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3]), sys.argv[4]

# The approval join: the checked receipt binds the SAME diamond property,
# the SAME GoalSpec.lean and the REAL assumption bytes. Missing and
# drifted approvals are rejected by the actual gate.
artifact_digest = hashlib.sha256((diamond / "program.blood").read_bytes()).hexdigest()
receipt = json.loads(subprocess.run(
    [str(cli), "spec", "check-approval", "--project", str(diamond),
     "--source", "GoalSpec.lean", "--assumptions", "Assumptions.txt",
     "--property", "invalidate", "--approval", "owner-approval.json"],
    capture_output=True, text=True, timeout=120).stdout)
assert receipt["decision"]["ok"] and receipt["decision"]["status"] == "approved", receipt
approval_property = receipt["decision"]["property_id"]
assert approval_property == "invalidate", receipt
assert receipt["decision"]["specification_sha256"] == hashlib.sha256(
    (diamond / "GoalSpec.lean").read_bytes()).hexdigest(), receipt
assert receipt["decision"]["assumptions_sha256"] == hashlib.sha256(
    (diamond / "Assumptions.txt").read_bytes()).hexdigest(), receipt
assert artifact_digest == hashlib.sha256(
    (diamond / "program.blood").read_bytes()).hexdigest(), artifact_digest

# The drift and missing controls run under the release profile, the gate
# that actually blocks: the development profile reports drift as
# provisional by design.
drifted = json.loads((diamond / "owner-approval.json").read_text())
drifted["assumptions_sha256"] = "0" * 64
(diamond / "owner-drifted.json").write_text(json.dumps(drifted))
drifted_proc = subprocess.run(
    [str(cli), "spec", "check-approval", "--project", str(diamond),
     "--source", "GoalSpec.lean", "--assumptions", "Assumptions.txt",
     "--property", "invalidate", "--approval", "owner-drifted.json",
     "--profile", "release"],
    capture_output=True, text=True, timeout=120)
assert drifted_proc.returncode != 0, (drifted_proc.returncode, drifted_proc.stdout)
assert "assumptions_sha256" in drifted_proc.stdout, drifted_proc.stdout
missing_proc = subprocess.run(
    [str(cli), "spec", "check-approval", "--project", str(diamond),
     "--source", "GoalSpec.lean", "--assumptions", "Assumptions.txt",
     "--property", "invalidate", "--approval", "owner-missing.json",
     "--profile", "release"],
    capture_output=True, text=True, timeout=120)
assert missing_proc.returncode != 0, (missing_proc.returncode, missing_proc.stdout)
assert "could not be read" in missing_proc.stdout, missing_proc.stdout
print("e2e: the approval joins the diamond property, spec and assumption bytes; drift and missing are rejected")

def checks(use_lean):
    out = {}
    for g in json.loads((diamond / "obligations.json").read_text())["goals"]:
        fn = g["id"].split("/")[2].split(".")[-1]
        proc = subprocess.run(
            [str(cli), "proof", "check", "--project", str(diamond),
             "--report", "obligations.json", "--goal", g["id"],
             "--statement", g["statement"], "--specification", "GoalSpec.lean",
             "--lean", use_lean], capture_output=True, text=True, timeout=300)
        out[fn] = (proc.returncode, proc.stdout)
    return out

# No cache row carries approval data: the approval truth cannot come from
# rows at all (the rows are checked again after they exist).
def no_approval_in_rows():
    for entry_dir in (diamond / ".vialcheck/cache/entries").iterdir():
        entry = json.loads((entry_dir / "entry.json").read_text())
        assert "approved" not in json.dumps(entry["scope"]), "a cache row carries approval data"
        assert "approved" not in json.dumps(entry["closure"]), "a cache row carries approval data"

def doc_from_evidence(statuses, served_receipts, requested_baseline=""):
    """A run document from actual evidence only: the property is the
    checked approval identity; target digests come from the decoded
    receipts (the artifact digest the descriptor and every proof receipt
    bind — stable across a premise-only edit); a goal is proved only with
    a served fresh receipt; a stale or unknown row is open."""
    goals = json.loads((diamond / "obligations.json").read_text())["goals"]
    decoded = {}
    for fn, raw in served_receipts.items():
        receipt_text = raw[1] if isinstance(raw, tuple) else raw
        receipt = json.loads(receipt_text)
        assert receipt["ok"] and receipt["status"] == "proved", (fn, receipt)
        bound = receipt["goal"]["target_digest"]
        assert bound == artifact_digest, (fn, bound, artifact_digest)
        decoded[fn] = bound
    for fn in statuses:
        if fn not in decoded:
            decoded[fn] = artifact_digest
    properties = [{
        "property_id": approval_property,
        "targets": [
            {"target": fn, "target_digest": decoded[fn],
             "status": ("proved" if statuses[fn] == "valid" else "open")}
            for fn in sorted(statuses)
        ],
        "assumptions": [
            {"id": "premises.checked", "approved": True},
        ],
    }]
    return {"schema_version": 1, "revision": "e2e-control",
            "baseline_id": requested_baseline,
            "properties": properties, "scenarios": []}

# Cold flow: every goal proved through the cache; capture the baseline.
cold = checks(lean)
assert all(rc == 0 for rc, _ in cold.values()), cold
no_approval_in_rows()
base_doc = doc_from_evidence({fn: "valid" for fn in cold}, cold)
(diamond / "base-snapshot.json").write_text(json.dumps(base_doc))
proc = subprocess.run([str(cli), "baseline", "capture", str(diamond / "base-snapshot.json")],
                      capture_output=True, text=True, timeout=60)
assert proc.returncode == 0, proc.stdout
baseline = json.loads(proc.stdout)
assert baseline["baseline_id"], baseline
captured_baseline_text = proc.stdout
(diamond / "baseline.json").write_text(captured_baseline_text)

# The indirect premise edit: the issue 36 cache reports the invalidation.
descriptor = diamond / "descriptor.json"
doc = json.loads(descriptor.read_text())
for f in doc["functions"]:
    if f["id"] == "qualify_fixture.root":
        for op in f["operations"]:
            op["premises"] = ["P1", "P3"]
descriptor.write_text(json.dumps(doc))
gen = subprocess.run([lean, "--run", str(root / "lean/Obligations/Generate.lean"),
                      str(descriptor)], capture_output=True, text=True, timeout=300)
(diamond / "obligations.json").write_text(gen.stdout)
status = json.loads(subprocess.run(
    [str(cli), "cache", "status", "--project", str(diamond),
     "--report", str(diamond / "obligations.json"), "--lean", lean],
    capture_output=True, text=True, timeout=120).stdout)
row = {}
for entry in status["entries"]:
    if entry["kind"] == "obligation" and entry["goal_id"]:
        row.setdefault(entry["goal_id"].split("/")[2].split(".")[-1], entry["status"])
assert row["disjoint"] == "valid", row
for fn in ("top", "left", "right", "root"):
    assert row[fn] == "invalidated", row

# The stale snapshot comes IMMEDIATELY from the non-executable probes: the
# affected rows cannot reproduce a proved receipt (miss), and the disjoint
# result is the actual served receipt, verified proved.
ro = diamond / "lean-ro"
shutil.copy(lean, ro)
os.chmod(ro, 0o644)
probe = {}
for g in json.loads((diamond / "obligations.json").read_text())["goals"]:
    fn = g["id"].split("/")[2].split(".")[-1]
    proc = subprocess.run(
        [str(cli), "proof", "check", "--project", str(diamond),
         "--report", "obligations.json", "--goal", g["id"],
         "--statement", g["statement"], "--specification", "GoalSpec.lean",
         "--lean", str(ro)], capture_output=True, text=True, timeout=300)
    probe[fn] = (proc.returncode, proc.stdout)
for fn in ("top", "left", "right", "root"):
    assert probe[fn][0] == 2, (fn, probe[fn][0])
disjoint_receipt = json.loads(probe["disjoint"][1])
assert disjoint_receipt["ok"] and disjoint_receipt["status"] == "proved", disjoint_receipt
print("e2e: stale rows cannot reproduce a proved receipt; the disjoint result is the served receipt, verified proved")

no_approval_in_rows()

# The stale snapshot: affected targets open, disjoint proved; the artifact
# digest is stable across the premise-only edit.
statuses2 = {fn: ("valid" if row[fn] == "valid" else "invalidated") for fn in row}
served_receipts = {"disjoint": probe["disjoint"]}
doc2 = doc_from_evidence(statuses2, served_receipts, baseline["baseline_id"])
for target in doc2["properties"][0]["targets"]:
    assert target["target_digest"] == artifact_digest, target
(diamond / "run-post-edit.json").write_text(json.dumps(doc2))
proc = subprocess.run([str(cli), "baseline", "compare", str(diamond / "run-post-edit.json"),
                       str(diamond / "baseline.json")], capture_output=True, text=True, timeout=60)
assert proc.returncode == 1, (proc.returncode, proc.stdout)
report = json.loads(proc.stdout)
expected = sorted(
    "lost-proof:%s:%s:open" % (approval_property, fn)
    for fn in ("top", "left", "right", "root"))
assert sorted(report["regressions"]) == expected, report["regressions"]
assert all("disjoint" not in cause for cause in report["regressions"]), report["regressions"]
print("e2e: the comparator reports exactly the four lost-proof causes; disjoint is untouched")

# An unapproved new assumption is a named regression; the approved one came
# from the checked receipt.
doc_unapproved = json.loads(json.dumps(doc2))
doc_unapproved["properties"][0]["assumptions"].append(
    {"id": "external.extra", "approved": False})
(diamond / "run-unapproved.json").write_text(json.dumps(doc_unapproved))
proc = subprocess.run([str(cli), "baseline", "compare", str(diamond / "run-unapproved.json"),
                       str(diamond / "baseline.json")], capture_output=True, text=True, timeout=60)
assert proc.returncode == 1, (proc.returncode, proc.stdout)
report = json.loads(proc.stdout)
assert "new-assumption:%s:external.extra" % approval_property in report["regressions"], report["regressions"]
print("e2e: the unapproved assumption is a named regression sourced from the checked receipt")

# True recompute of the affected goals: the restored comparison is clean
# (same artifact digests, every target proved again).
fresh = checks(lean)
assert all(rc == 0 for rc, _ in fresh.values()), fresh
doc3 = doc_from_evidence({fn: "valid" for fn in fresh}, fresh, baseline["baseline_id"])
(diamond / "run-fresh.json").write_text(json.dumps(doc3))
proc = subprocess.run([str(cli), "baseline", "compare", str(diamond / "run-fresh.json"),
                       str(diamond / "baseline.json")], capture_output=True, text=True, timeout=60)
assert proc.returncode == 0, (proc.returncode, proc.stdout)
report = json.loads(proc.stdout)
assert not report["regressions"] and report["unchanged"] == 5, report
print("e2e: the restored comparison is clean after true recompute")
PYE2E2

echo "E2E CONTROL VERIFIED: invalidation evidence governs the baseline input"
