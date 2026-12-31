#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
cd "$ROOT"
unset PYTHONOPTIMIZE
LEAN=${LEAN:-lean}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
sh "$ROOT/build.sh" "$d/bin"
mkdir "$d/project"
cp -R "$ROOT/tests/fixtures/approval/." "$d/project/"
cli="$d/bin/vialcheck"
project="$d/project"
run_check() {
    label=$1 expected_rc=$2 expected_status=$3 expected_eligible=$4
    shift 4
    rc=0
    "$cli" spec check-approval --project "$project" "$@" > "$d/$label.json" || rc=$?
    test "$rc" -eq "$expected_rc"
    python3 - "$d/$label.json" "$expected_status" "$expected_eligible" <<'PYTHON'
import json,sys
report=json.load(open(sys.argv[1]))
decision=report["decision"]
assert decision["status"]==sys.argv[2] and decision["release_eligible"]==(sys.argv[3]=="true"), report
PYTHON
}

run_check original 0 approved true --source corrected_candidate.lean --assumptions corrected_premises.txt --property rollback --approval owner-approval.json --profile release
run_check agent-approved 0 approved true --source corrected_candidate.lean --assumptions corrected_premises.txt --property rollback --approval owner-approval.json --origin agent --profile release
run_check agent-unapproved 1 provisional false --source corrected_candidate.lean --assumptions corrected_premises.txt --property rollback --origin agent --profile release
run_check dev-unapproved 0 provisional false --source corrected_candidate.lean --assumptions corrected_premises.txt --property rollback

sed 's/refund = 0$/refund = 0 ∧ before ≥ 0/' "$project/corrected_candidate.lean" > "$project/changed-statement.lean"
cp "$project/corrected_premises.txt" "$project/changed-premise.txt"
printf '%s\n' 'P3: Environment is deterministic.' >> "$project/changed-premise.txt"
"$LEAN" "$project/changed-statement.lean"
run_check stale-statement 1 provisional false --source changed-statement.lean --assumptions corrected_premises.txt --property rollback --approval owner-approval.json --profile release
run_check stale-premise 1 provisional false --source corrected_candidate.lean --assumptions changed-premise.txt --property rollback --approval owner-approval.json --profile release
run_check dev-stale 0 provisional false --source corrected_candidate.lean --assumptions changed-premise.txt --property rollback --approval owner-approval.json
run_check wrong-property 2 invalid false --source corrected_candidate.lean --assumptions corrected_premises.txt --property different --approval owner-approval.json --profile release
ln -s "$d/untrusted.json" "$project/escaped.json"
cp "$project/owner-approval.json" "$d/untrusted.json"
run_check escaped-record 2 invalid false --source corrected_candidate.lean --assumptions corrected_premises.txt --property rollback --approval escaped.json --profile release

python3 - "$d" <<'PYTHON'
import hashlib,json,sys
from pathlib import Path
d=Path(sys.argv[1])
project=d/"project"
spec=project/"other.lean"
premises=project/"other.txt"
spec.write_text("example : True := by trivial\n")
premises.write_text("U1: No additional premise.\n")
control={
    "version":1,"property_id":"separate",
    "specification_sha256":hashlib.sha256(spec.read_bytes()).hexdigest(),
    "assumptions_sha256":hashlib.sha256(premises.read_bytes()).hexdigest(),
    "approved_by":"fixture-test-owner","decision_ref":"unrelated-control-only",
}
(project/"separate.json").write_text(json.dumps(control))
original=json.loads((d/"original.json").read_text())
agent=json.loads((d/"agent-approved.json").read_text())
assert original["origin"]=="human" and agent["origin"]=="agent"
assert original["decision"] == agent["decision"]
PYTHON
run_check unrelated 0 approved true --source other.lean --assumptions other.txt --property separate --approval separate.json --profile release
echo APPROVAL CLI VERIFIED

"$cli" spec review --lean "$LEAN" --project "$d/project" --source corrected_candidate.lean --assumptions corrected_premises.txt --prior-assumptions weak_premises.txt --evidence corrected_review.lean --property rollback > "$d/review.json"
python3 - "$d" <<'PYTHON'
import hashlib,json,sys
from pathlib import Path
d=Path(sys.argv[1])
root=d/"project"
report=json.loads((d/"review.json").read_text())
assert report["ok"] and report["status"]=="review_checked",report
for field, filename in [
    ("specification_sha256","corrected_candidate.lean"),
    ("assumptions_sha256","corrected_premises.txt"),
    ("prior_assumptions_sha256","weak_premises.txt"),
    ("evidence_sha256","corrected_review.lean"),
]:
    assert report[field]==hashlib.sha256((root/filename).read_bytes()).hexdigest(),report
pres=report["presentation"]
assert len(pres["examples"])==len(pres["edge_cases"])==len(pres["vacuity_notes"])==1,report
assert pres["added_assumptions"]==(root/"corrected_premises.txt").read_text().splitlines(),report
assert pres["removed_assumptions"]==(root/"weak_premises.txt").read_text().splitlines(),report
PYTHON
expect_rejected() {
    label=$1
    shift
    rc=0
    "$cli" spec review --lean "$LEAN" --project "$d/project" --source corrected_candidate.lean --assumptions corrected_premises.txt --property rollback "$@" > "$d/$label.json" || rc=$?
    test "$rc" -eq 1
    python3 -c 'import json,sys;r=json.load(open(sys.argv[1])); assert not r["ok"] and r["status"]=="review_rejected" and r["diagnostic"],r' "$d/$label.json"
}
printf 'example : False := by sorry\n' > "$d/project/bad.lean"
expect_rejected bad --evidence bad.lean
expect_rejected inert --evidence corrected_review.lean --lean true
printf 'theorem incomplete : True :=\n' > "$d/project/incomplete.lean"
printf 'by trivial\n' > "$d/project/suffix.lean"
printf 'set_option warningAsError false in\nexample : False := by sorry\n' > "$d/project/allow-warning.lean"
expect_rejected incomplete --source incomplete.lean --evidence suffix.lean
expect_rejected warning --evidence allow-warning.lean


"$cli" spec review --lean "$LEAN" --project "$d/project" --source weak_proposal.lean --assumptions weak_premises.txt --evidence weak_review.lean --property rollback --origin agent > "$d/weak-review.json"
python3 - "$d/weak-review.json" <<'PY_WEAK'
import json,sys
report=json.load(open(sys.argv[1]))
assert report["ok"] and report["status"]=="review_checked" and report["origin"]=="agent", report
assert report["presentation"]["examples"] and report["presentation"]["vacuity_notes"], report
PY_WEAK
echo APPROVAL PUBLIC ACCEPTANCE VERIFIED
