#!/usr/bin/env bash
set -euo pipefail

# Acceptance check for VialCheck issue 42 (generate, shrink and save
# differential regressions). See docs/reference/generate.md for the
# prerequisites, the output contract and the seeded fault description.
#
# Prerequisites: blood 0.0.26 on PATH with BLOOD_STD_STORE set, python3.
# The check writes every artifact into one isolated temporary directory and
# returns zero only when every expected result, including each negative
# control, matches. It never writes into the checkout.

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
cd "$ROOT"

fail() {
    echo "FAIL: $1" >&2
    exit 1
}

command -v blood >/dev/null || fail "blood not found in PATH (see docs/reference/generate.md)"
: "${BLOOD_STD_STORE:?BLOOD_STD_STORE is required (see docs/reference/generate.md)}"
command -v python3 >/dev/null || fail "python3 is required"
unset PYTHONOPTIMIZE

SEED=20261231
CASES=24

d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
mkdir "$d/orig" "$d/fixed"

# --- Stage assembly -------------------------------------------------------

for src in frontends/blood/generate.blood frontends/blood/shrink.blood; do
    if [ ! -f "$ROOT/$src" ]; then
        echo "MISSING CAPABILITY: $src not found; the generate, shrink and replay" \
             "scenario capability of issue 42 is not implemented in this checkout" >&2
        exit 1
    fi
    cp "$ROOT/$src" "$d/orig/"
done
cat > "$d/orig/package.blood" <<'EOF'
Package {
    name: "vialcheck_generate",
    entry: "generate_cli.main",
    ffi: Ffi {}
}
EOF

# The corrected build is the same candidate with the seeded fault removed.
# Everything else must be identical; the diff is checked below.
sed 's/pub const SEEDED_EXACT_BUDGET_FAULT: bool = true;/pub const SEEDED_EXACT_BUDGET_FAULT: bool = false;/' \
    "$d/orig/generate.blood" > "$d/fixed/generate.blood"
cp "$d/orig/shrink.blood" "$d/orig/package.blood" "$d/fixed/"

changed_lines=$(diff "$d/orig/generate.blood" "$d/fixed/generate.blood" | grep -c '^[<>]' || true)
if [ "$changed_lines" -ne 2 ]; then
    fail "the corrected stage must differ from the original only in SEEDED_EXACT_BUDGET_FAULT (got $changed_lines changed lines)"
fi

(cd "$d/orig" && blood --all-errors build --dev generate_cli.main -o "$d/vialcheck-generate-original") \
    || fail "original build failed"
(cd "$d/fixed" && blood --all-errors build --dev generate_cli.main -o "$d/vialcheck-generate-corrected") \
    || fail "corrected build failed"
test -x "$d/vialcheck-generate-original"
test -x "$d/vialcheck-generate-corrected"

orig="$d/vialcheck-generate-original"
fixed="$d/vialcheck-generate-corrected"

# --- 2.5-04: a fixed seed produces the same cases across supported runs ---

"$orig" generate --seed "$SEED" --cases "$CASES" --out "$d/report-1.json" >/dev/null
"$orig" generate --seed "$SEED" --cases "$CASES" --out "$d/report-2.json" >/dev/null
"$fixed" generate --seed "$SEED" --cases "$CASES" --out "$d/report-3.json" >/dev/null
cmp "$d/report-1.json" "$d/report-2.json" || fail "same seed produced different cases on repeated runs"
cmp "$d/report-1.json" "$d/report-3.json" || fail "generation depends on the seeded fault"

"$orig" generate --seed "$((SEED + 1))" --cases "$CASES" --out "$d/report-other-seed.json" >/dev/null
if cmp -s "$d/report-1.json" "$d/report-other-seed.json"; then
    fail "different seeds produced identical cases; the seed is not bound"
fi

# --- 2.5-04: the generated suite exposes the seeded boundary defect -------

set +e
"$orig" check --report "$d/report-1.json" > "$d/check-original.json"
check_original_rc=$?
set -e
"$fixed" check --report "$d/report-1.json" > "$d/check-corrected.json"
check_corrected_rc=$?

# Pick the case that exercises the shrink trail: the failing case with the
# largest funded wallet. The selection is derived from the report, not
# hard-coded to an id.
python3 - "$d" <<'PYTHON'
import json
from pathlib import Path
import sys

d = Path(sys.argv[1])
report = json.loads((d / "report-1.json").read_text())
check = json.loads((d / "check-original.json").read_text())
assert check["ok"] is False and check["status"] == "divergence", check
first_id = check["detail"]["case_id"]
failing = [c for c in report["scenarios"]
           if c["steps"][0]["input"][0] == c["initial_state"]["value"]
           and c["initial_state"]["value"] > 0]
assert len(failing) >= 1, "the generated suite exposes no funded exact-budget case"
trail_case = max(failing, key=lambda c: c["initial_state"]["value"])
assert trail_case["initial_state"]["value"] >= 2, "no failing case leaves the shrink room"
(d / "trail-case.txt").write_text(trail_case["id"] + "\n")
print("first failing case: " + first_id)
print("shrink trail case:  " + trail_case["id"])
PYTHON

TRAIL_CASE=$(cat "$d/trail-case.txt")

# --- 2.5-05: shrink retains the divergence and stays inside the bounds ----

"$orig" shrink --report "$d/report-1.json" --out "$d/reduced.json" > "$d/shrink.json"
shrink_rc=$?
"$orig" shrink --report "$d/report-1.json" --case "$TRAIL_CASE" --out "$d/reduced-trail.json" > "$d/shrink-trail.json"
shrink_trail_rc=$?

# --- 2.5-06: the reduced cases replay after restart -----------------------

set +e
"$orig" replay --case "$d/reduced.json" > "$d/replay-original.json"
replay_original_rc=$?
"$orig" replay --case "$d/reduced-trail.json" > "$d/replay-trail-original.json"
replay_trail_original_rc=$?
set -e
"$fixed" replay --case "$d/reduced.json" > "$d/replay-corrected.json"
replay_corrected_rc=$?
"$fixed" replay --case "$d/reduced-trail.json" > "$d/replay-trail-corrected.json"
replay_trail_corrected_rc=$?

# --- Negative controls (each must fail exactly as expected) ---------------

python3 - "$d" <<'PYTHON'
import json
from pathlib import Path
import sys

d = Path(sys.argv[1])
reduced_path = d / "reduced.json"

# Negative control 1: a reduced case outside the dependent generator bound.
outside = json.loads(reduced_path.read_text())
outside["case"]["initial_state"]["value"] = 2
outside["case"]["steps"][0]["input"] = [5]
outside["draws"] = [2, 5]
(d / "nc1-outside-bound.json").write_text(json.dumps(outside))

# Negative control 3: a predicate the replay cannot evaluate.
unknown = json.loads(reduced_path.read_text())
unknown["predicate"] = "budget-debit-divergence-v9"
(d / "nc3-unknown-predicate.json").write_text(json.dumps(unknown))

# Negative control 4: an expectation that is not the approved result.
tampered = json.loads(reduced_path.read_text())
tampered["case"]["expected_value"] = 4294967297
(d / "nc4-unapproved-expectation.json").write_text(json.dumps(tampered))

# Negative control 6: a report from a foreign interface version.
report = json.loads((d / "report-1.json").read_text())
report["version"] = 2
(d / "nc6-foreign-version.json").write_text(json.dumps(report))

# Draw-replay controls. A structurally valid case (0, 0): the canonical
# draws [0, 0] reproduce it exactly, while the out-of-span draws [0, 5]
# cannot (uint_span(0, 0) records only 0), so strict replay must refuse
# them instead of clamping draw 5 down to 0.
canonical = json.loads(reduced_path.read_text())
canonical["case"]["id"] = canonical["case"]["id"] + "-zero"
canonical["case"]["initial_state"]["value"] = 0
canonical["case"]["steps"][0]["input"] = [0]
canonical["case"]["expected_value"] = 4294967296
canonical["draws"] = [0, 0]
(d / "pc7-canonical-draws.json").write_text(json.dumps(canonical))
out_of_span = json.loads(json.dumps(canonical))
out_of_span["draws"] = [0, 5]
(d / "nc7-out-of-span-draws.json").write_text(json.dumps(out_of_span))
PYTHON

set +e
"$orig" replay --case "$d/nc1-outside-bound.json" > "$d/nc1.json"; nc1_rc=$?
"$fixed" shrink --report "$d/report-1.json" --out "$d/nc2.json" > /dev/null; nc2_rc=$?
"$orig" replay --case "$d/nc3-unknown-predicate.json" > "$d/nc3.json"; nc3_rc=$?
"$orig" replay --case "$d/nc4-unapproved-expectation.json" > "$d/nc4.json"; nc4_rc=$?
"$orig" generate --seed "$SEED" --cases 0 --out "$d/nc5a.json" > /dev/null; nc5a_rc=$?
"$orig" generate --seed "$SEED" --cases 513 --out "$d/nc5b.json" > /dev/null; nc5b_rc=$?
"$orig" generate --seed "not-a-number" --cases 2 --out "$d/nc5c.json" > /dev/null; nc5c_rc=$?
"$orig" check --report "$d/nc6-foreign-version.json" > "$d/nc6.json"; nc6_rc=$?
"$orig" replay --case "$d/pc7-canonical-draws.json" > "$d/pc7.json"; pc7_rc=$?
"$orig" replay --case "$d/nc7-out-of-span-draws.json" > "$d/nc7.json"; nc7_rc=$?
set -e

# --- Assertions -----------------------------------------------------------

python3 - "$d" <<PYTHON
import json
from pathlib import Path
import sys

d = Path(sys.argv[1])
SEED = $SEED
CASES = $CASES
AVAILABLE_MAX = 10
SUCCESS_TAG = 4294967296

def load(name):
    return json.loads((d / name).read_text())

def envelope_ok(name, status, fault_seeded=True):
    env = load(name)
    assert env["ok"] is True, env
    assert env["status"] == status, env
    assert env["fault_seeded"] is fault_seeded, env
    return env

def envelope_fail(name, status):
    env = load(name)
    assert env["ok"] is False, env
    assert env["status"] == status, env
    return env

# The generated report follows the versioned scenario interface.
report = load("report-1.json")
assert report["version"] == 1, report
assert report["interface"] == "vialcheck.generate.scenarios", report
assert report["seed"] == SEED, report
assert report["domain"] == {"available_max": AVAILABLE_MAX, "cost_rule": "cost <= available"}, report
assert len(report["scenarios"]) == CASES, report
seen = set()
for index, case in enumerate(report["scenarios"], start=1):
    assert case["version"] == 1, case
    assert case["id"] == "generate-budget-{:03d}".format(index), case
    assert case["id"] not in seen, case
    seen.add(case["id"])
    available = case["initial_state"]["value"]
    cost = case["steps"][0]["input"][0]
    assert 0 <= available <= AVAILABLE_MAX, case
    assert 0 <= cost <= available, case
    assert len(case["steps"]) == 1 and len(case["steps"][0]["replies"]) == 0, case
    if cost <= available:
        assert case["expected_value"] == SUCCESS_TAG + (available - cost), case
    else:
        assert case["expected_value"] == available, case
assert len(report["draws"]) == 2 * CASES, report

# 2.5-04: the suite exposes the seeded boundary defect on the original build.
assert $check_original_rc == 1, $check_original_rc
first = envelope_fail("check-original.json", "divergence")
detail = first["detail"]
failing_id = detail["case_id"]
assert detail["step"] == 1 and detail["path"] == "/result/value", detail
failing = next(c for c in report["scenarios"] if c["id"] == failing_id)
available = failing["initial_state"]["value"]
cost = failing["steps"][0]["input"][0]
assert available > 0 and cost == available, (failing_id, available, cost)
assert detail["expected"] == SUCCESS_TAG, detail
assert detail["observed"] == SUCCESS_TAG + available, detail

# The corrected build passes every generated case of the same report.
assert $check_corrected_rc == 0, $check_corrected_rc
envelope_ok("check-corrected.json", "match", fault_seeded=False)

# 2.5-05: the shrink retains the divergence and stays inside the bounds.
assert $shrink_rc == 0, $shrink_rc
envelope_ok("shrink.json", "reduced")
reduced = load("reduced.json")
assert reduced["version"] == 1, reduced
assert reduced["interface"] == "vialcheck.generate.regression", reduced
assert reduced["predicate"] == "budget-debit-divergence-v1", reduced
assert reduced["origin_seed"] == SEED, reduced
assert reduced["shrunk_from"] == {"available": available, "cost": cost}, reduced
witness_available = reduced["case"]["initial_state"]["value"]
witness_cost = reduced["case"]["steps"][0]["input"][0]
assert 0 <= witness_available <= AVAILABLE_MAX, reduced
assert 0 <= witness_cost <= witness_available, reduced
assert witness_available > 0 and witness_cost == witness_available, reduced
assert reduced["case"]["expected_value"] == SUCCESS_TAG, reduced
assert reduced["draws"] == [witness_available, witness_cost], reduced
for point in reduced["reductions"]:
    assert 0 <= point["available"] <= AVAILABLE_MAX, point
    assert 0 <= point["cost"] <= point["available"], point

# The trail run starts from the selected larger failing case and reaches the
# same minimal witness, recording every accepted reduction.
assert $shrink_trail_rc == 0, $shrink_trail_rc
envelope_ok("shrink-trail.json", "reduced")
trail = load("reduced-trail.json")
TRAIL_CASE = "$TRAIL_CASE"
trail_source = next(c for c in report["scenarios"] if c["id"] == TRAIL_CASE)
trail_available = trail_source["initial_state"]["value"]
trail_cost = trail_source["steps"][0]["input"][0]
assert trail_available > witness_available, (TRAIL_CASE, trail_available)
assert trail["shrunk_from"] == {"available": trail_available, "cost": trail_cost}, trail
assert trail["case"]["id"] == TRAIL_CASE + "-reduced", trail
assert trail["case"]["initial_state"]["value"] == witness_available, trail
assert trail["case"]["steps"][0]["input"][0] == witness_cost, trail
assert trail["case"]["expected_value"] == SUCCESS_TAG, trail
assert trail["draws"] == [witness_available, witness_cost], trail
reductions = trail["reductions"]
assert len(reductions) >= 1, reductions
assert reductions[0] == {"available": trail_available - 1, "cost": trail_available - 1}, reductions
assert reductions[-1] == {"available": witness_available, "cost": witness_cost}, reductions
previous = trail_available
for point in reductions:
    assert 0 <= point["available"] < previous, point
    previous = point["available"]
    assert 0 <= point["cost"] <= point["available"], point
    assert point["cost"] == point["available"], point

# 2.5-06: both saved reduced cases still diverge on the original build.
assert $replay_original_rc == 1, $replay_original_rc
again = envelope_fail("replay-original.json", "divergence")
assert again["detail"]["case_id"] == reduced["case"]["id"], again
assert again["detail"]["expected"] == SUCCESS_TAG, again
assert again["detail"]["observed"] == SUCCESS_TAG + witness_available, again
assert $replay_trail_original_rc == 1, $replay_trail_original_rc
envelope_fail("replay-trail-original.json", "divergence")

# 2.5-06: the same saved files pass on the corrected build.
assert $replay_corrected_rc == 0, $replay_corrected_rc
envelope_ok("replay-corrected.json", "match", fault_seeded=False)
assert $replay_trail_corrected_rc == 0, $replay_trail_corrected_rc
envelope_ok("replay-trail-corrected.json", "match", fault_seeded=False)

# Negative control 1: an input outside the dependent bound is not admitted.
assert $nc1_rc == 2, $nc1_rc
envelope_fail("nc1.json", "outside_domain")

# Negative control 2: the corrected build has no failing case to shrink.
assert $nc2_rc == 2, $nc2_rc

# Negative control 3: an unknown predicate is refused.
assert $nc3_rc == 2, $nc3_rc
envelope_fail("nc3.json", "unknown_predicate")

# Negative control 4: an unapproved expectation cannot be replayed.
assert $nc4_rc == 2, $nc4_rc
envelope_fail("nc4.json", "unapproved_expectation")

# Negative control 5: usage errors are rejected with exit code 2.
assert $nc5a_rc == 2 and $nc5b_rc == 2 and $nc5c_rc == 2, ($nc5a_rc, $nc5b_rc, $nc5c_rc)

# Negative control 6: a foreign interface version is refused.
assert $nc6_rc == 2, $nc6_rc
envelope_fail("nc6.json", "unsupported_version")

# Draw-replay controls: the canonical [0, 0] draws of the case (0, 0) replay
# (a benign pass on both builds), and the out-of-span [0, 5] draws are
# refused by strict replay with the draw_replay_mismatch diagnostic.
assert $pc7_rc == 0, $pc7_rc
envelope_ok("pc7.json", "match", fault_seeded=True)
assert $nc7_rc == 2, $nc7_rc
envelope_fail("nc7.json", "draw_replay_mismatch")

print("generate acceptance: determinism, seeded boundary defect, bound-preserving")
print("shrink and restart replay all verified; strict draw replay held for the")
print("canonical [0, 0] and out-of-span [0, 5] controls, with all six prior")
print("negative controls intact.")
PYTHON

echo "GENERATE ACCEPTANCE VERIFIED"
