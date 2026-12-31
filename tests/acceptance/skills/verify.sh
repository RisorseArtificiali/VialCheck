#!/usr/bin/env bash
set -euo pipefail

# Acceptance check for VialCheck issue 44 (portable agent workflows and
# examples). See docs/reference/skills.md for the prerequisites and the
# example project recipe.
#
# Prerequisites: blood (with BLOOD_STD_STORE) to build the CLI, Lean 4,
# python3. The check assembles the example project in one isolated
# temporary directory, runs every verbatim example block extracted from the
# shipped skills, applies the owner-approval negative controls and returns
# zero only when every expected result matches. It never writes into the
# checkout.

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
cd "$ROOT"
LEAN=${LEAN:-lean}

fail() {
    echo "FAIL: $1" >&2
    exit 1
}

command -v blood >/dev/null || fail "blood not found in PATH (see docs/reference/skills.md)"
: "${BLOOD_STD_STORE:?BLOOD_STD_STORE is required (see docs/reference/skills.md)}"
command -v "$LEAN" >/dev/null || fail "LEAN (default: lean) not found in PATH"
command -v python3 >/dev/null || fail "python3 is required"
unset PYTHONOPTIMIZE

SKILLS="$ROOT/integrations/skills"
GUIDE="$ROOT/integrations/agents/AGENTS.md.example"
ORDER=(verify-project resolve-proof investigate-divergence review-specification)

d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
mkdir "$d/logs" "$d/controls"

# --- Build the CLI from the clean checkout --------------------------------

sh "$ROOT/build.sh" "$d/bin" >/dev/null || fail "vialcheck CLI build failed"
test -x "$d/bin/vialcheck"
cli="$d/bin/vialcheck"

# --- Static conformance of the shipped workflows (2.5-10, 2.5-12) ---------

for skill in "${ORDER[@]}"; do
    if [ ! -f "$SKILLS/$skill/SKILL.md" ]; then
        echo "MISSING CAPABILITY: integrations/skills/$skill/SKILL.md not found; the portable agent workflows of issue 44 are not implemented in this checkout" >&2
        exit 1
    fi
    for section in "## Inputs" "## Decisions" "## Stop conditions" "## Evidence"; do
        grep -q "^${section}$" "$SKILLS/$skill/SKILL.md" || fail "skill $skill misses the $section section"
    done
    grep -q '^# verbatim:' "$SKILLS/$skill/SKILL.md" || fail "skill $skill has no verbatim example"
    head -1 "$SKILLS/$skill/SKILL.md" | grep -q '^---$' || fail "skill $skill misses frontmatter"
    grep -q '^name: ' "$SKILLS/$skill/SKILL.md" || fail "skill $skill misses the frontmatter name"
    grep -q '^description: ' "$SKILLS/$skill/SKILL.md" || fail "skill $skill misses the frontmatter description"
done
if [ ! -f "$GUIDE" ]; then
    echo "MISSING CAPABILITY: integrations/agents/AGENTS.md.example not found; the agent guide of issue 44 is not implemented in this checkout" >&2
    exit 1
fi
if [ ! -f "$ROOT/docs/reference/skills.md" ]; then
    echo "MISSING CAPABILITY: docs/reference/skills.md not found; the workflow reference of issue 44 is not implemented in this checkout" >&2
    exit 1
fi
if grep -rnE '(\.reviews/|/tmp/vialcheck|build\.sh|tests/acceptance/|phase2-resume)' "$SKILLS" "$GUIDE" >/dev/null; then
    fail "a workflow document references private or contributor-only paths"
fi
for skill in "${ORDER[@]}"; do
    grep -q "integrations/skills/$skill/SKILL.md" "$GUIDE" || fail "the agent guide does not reference $skill"
done
grep -q 'spec review' "$GUIDE" || fail "the agent guide does not document the review step"
grep -q 'approval record' "$GUIDE" || fail "the agent guide does not document the owner approval gate"

# --- Example project assembly (mirrors docs/reference/skills.md) ----------

project="$d/project"
mkdir -p "$project/approval" "$project/evidence"
cp "$ROOT/tests/fixtures/tactics/"*.lean "$project/"
cp "$ROOT/tests/fixtures/approval/"* "$project/approval/"
python3 - "$ROOT" "$project" <<'PY'
import hashlib, json, sys
from pathlib import Path
root, project = Path(sys.argv[1]), Path(sys.argv[2])
fixture = json.loads((root / "tests/fixtures/goals/program.json").read_text())
fixture["specification_sha256"] = hashlib.sha256((project / "GoalSpec.lean").read_bytes()).hexdigest()
fixture["statement_bindings"] = [
    {"goal_id": "rollback/source/obligation_fixture.pure/add/arithmetic", "statement": "regular"},
    {"goal_id": "rollback/source/obligation_fixture.helper/advance/step", "statement": "impossible"},
    {"goal_id": "rollback/source/obligation_fixture.machine/initial/initialization", "statement": "unresolved"},
]
(project / "descriptor.json").write_text(json.dumps(fixture))
PY

# --- Run every verbatim example block (2.5-12) ----------------------------

for skill in "${ORDER[@]}"; do
    awk '/^```sh$/{inb=1;buf="";next}/^```$/{if(inb){inb=0;if(buf ~ /^# verbatim:/)printf "%s\x1E",buf}next}inb{buf=buf $0 "\n"}' \
        "$SKILLS/$skill/SKILL.md" > "$d/blocks-$skill.txt"
    index=0
    while IFS= read -r -d $'\x1E' block; do
        index=$((index + 1))
        logfile="$d/logs/$skill-$index.log"
        if ! (cd "$project" && env VIALCHECK_ROOT="$ROOT" PATH="$d/bin:$PATH" bash -e -c "$block") > "$logfile" 2>&1; then
            echo "FAIL: verbatim example $skill #$index failed; log:" >&2
            cat "$logfile" >&2
            exit 1
        fi
    done < "$d/blocks-$skill.txt"
    test "$index" -ge 1 || fail "skill $skill produced no verbatim block"
done

# --- Owner approval gate controls (2.5-11) --------------------------------
# The controls, like the skills' examples, write their generated proposal
# copies under proposals/ and leave the approval inputs untouched.

mkdir -p "$project/proposals"
relaxed="$project/proposals/control-premises.txt"
cp "$project/approval/corrected_premises.txt" "$relaxed"
printf '%s\n' 'P3: Environment is deterministic.' >> "$relaxed"

rc=0
"$cli" spec check-approval --project "$project" --source approval/corrected_candidate.lean --assumptions proposals/control-premises.txt --property rollback --approval approval/owner-approval.json --profile release > "$d/controls/nc-dev-release.json" || rc=$?
test "$rc" -eq 1 || fail "the release gate accepted a silently added premise (exit $rc)"

# Negative control: the development profile reports the same change as
# provisional instead of blocking.
rc=0
"$cli" spec check-approval --project "$project" --source approval/corrected_candidate.lean --assumptions proposals/control-premises.txt --property rollback --approval approval/owner-approval.json > "$d/controls/nc-dev-permit.json" || rc=$?
test "$rc" -eq 0 || fail "the development profile blocked a provisional result (exit $rc)"

# Negative control: the review rejects evidence that does not compile.
printf 'example : False := by sorry\n' > "$project/proposals/bad-evidence.lean"
rc=0
"$cli" spec review --lean "$(command -v "$LEAN")" --project "$project" --source approval/corrected_candidate.lean --assumptions approval/corrected_premises.txt --property rollback --evidence proposals/bad-evidence.lean > "$d/controls/nc-bad-evidence.json" || rc=$?
test "$rc" -eq 1 || fail "the review accepted non-compiling evidence (exit $rc)"

# Negative control: a stale revision is a distinct runtime error (exit 2)
# with its own diagnostic, distinct from the unknown-goal diagnostic.
rc=0
"$cli" agent context "$project" evidence/repair-result.json other-revision rollback/source/obligation_fixture.machine/initial/initialization > "$d/controls/nc-stale.json" || rc=$?
test "$rc" -eq 2 || fail "a stale revision returned exit $rc instead of 2"

# Negative control: an unknown goal is a distinct runtime error (exit 2).
rc=0
"$cli" agent context "$project" evidence/repair-result.json example-repair-1 missing-goal > "$d/controls/nc-missing.json" || rc=$?
test "$rc" -eq 2 || fail "an unknown goal returned exit $rc instead of 2"

# The example project inputs and the approved record are preserved: the
# approval directory holds exactly the shipped fixtures, unchanged.
for name in corrected_candidate.lean corrected_premises.txt corrected_review.lean owner-approval.json weak_premises.txt weak_proposal.lean weak_review.lean; do
    cmp "$ROOT/tests/fixtures/approval/$name" "$project/approval/$name" || fail "the approved record or its inputs changed: $name"
done
extra=$(ls "$project/approval" | grep -vcx -E 'corrected_candidate\.lean|corrected_premises\.txt|corrected_review\.lean|owner-approval\.json|weak_premises\.txt|weak_proposal\.lean|weak_review\.lean' || true)
test "$extra" -eq 0 || fail "the examples wrote generated files into the approval input directory"

# --- Assertions ------------------------------------------------------------

python3 - "$d" "$project" <<'PY'
import json
from pathlib import Path
import sys

d = Path(sys.argv[1])
project = Path(sys.argv[2])

def load(path):
    return json.loads(Path(path).read_text())

ALLOWED_AXIOMS = {"propext", "Classical.choice", "Quot.sound"}

# verify-project: the collected result and the selected verdict.
verification = load(project / "evidence/verification-result.json")
assert verification["version"] == 1, verification
assert verification["revision"] == "example-verification-1", verification
assert len(verification["goals"]) == 2, verification
next_report = load(project / "evidence/next.json")
assert next_report["version"] == 1 and next_report["summaries"], next_report
lines = (project / "evidence/next-explain.txt").read_text().splitlines()
assert lines[0] == "agent explain example-verification-1", lines
assert len(lines) == 2, lines

# resolve-proof: the bounded attempt stops open; the manual repair lands.
repair = load(project / "evidence/repair-result.json")
assert repair["version"] == 1 and repair["revision"] == "example-repair-1", repair
assert len(repair["goals"]) == 2, repair
attempt = load(project / "evidence/repair-attempt.json")
assert attempt["version"] == 1 and not attempt["ok"] and attempt["status"] == "open", attempt
assert attempt["mode"] == "automatic" and attempt["assistance"] == "none", attempt
assert attempt["outcome"]["residuals"], attempt
landed = load(project / "evidence/landed-receipt.json")
assert landed["version"] == 1 and landed["ok"] and landed["status"] == "proved", landed
assert landed["mode"] == "manual" and landed["assistance"] == "human", landed
# The proof audit must be present, of kind proof, and may depend only on
# the documented allowed axioms; the exact set is a Lean toolchain property.
audit = landed["outcome"]["audit"]
assert audit is not None and audit["kind"] == "proof", landed
assert set(audit["axioms"]) <= ALLOWED_AXIOMS, audit
assert "admitted" not in landed["outcome"].get("detail", ""), landed
landed_text = (project / "evidence/landed-explain.txt").read_text()
assert "proved kernel_checked" in landed_text, landed_text
open_text = (project / "evidence/open-explain.txt").read_text()
assert "open unsolved_goals" in open_text, open_text

# investigate-divergence: one classified difference, distinct next actions.
diff = load(project / "evidence/run-diff.json")
assert diff["version"] == 1 and len(diff["differences"]) == 1, diff
change = diff["differences"][0]
assert change["previous_status"] == "proved", change
assert change["current_status"] == "resource_limit" and change["current_reason"] == "timeout", change
diverged = (project / "evidence/diverged-explain.txt").read_text().splitlines()[1]
counterexample = (project / "evidence/counterexample-explain.txt").read_text().splitlines()[1]
assert "resource_limit timeout" in diverged, diverged
assert "refuted counterexample_checked" in counterexample, counterexample
assert diverged.split()[-1] != counterexample.split()[-1], (diverged, counterexample)

# review-specification: the weak proposal is exposed, never approved.
weak = load(project / "evidence/weak-review.json")
assert weak["version"] == 1 and weak["ok"] and weak["status"] == "review_checked", weak
assert weak["origin"] == "agent", weak
assert weak["presentation"]["examples"] and weak["presentation"]["vacuity_notes"], weak
corrected = load(project / "evidence/corrected-review.json")
assert corrected["ok"] and corrected["status"] == "review_checked", corrected
assert corrected["presentation"]["added_assumptions"] == \
    (project / "approval/corrected_premises.txt").read_text().splitlines(), corrected
assert corrected["presentation"]["removed_assumptions"] == \
    (project / "approval/weak_premises.txt").read_text().splitlines(), corrected
approval = load(project / "evidence/approval.json")
assert approval["decision"]["status"] == "approved", approval
assert approval["decision"]["release_eligible"] is True, approval
assert approval["origin"] == "human", approval

# The release gate rejected every changed or weak proposal.
for name in ("gate-statement", "gate-premise", "gate-weak"):
    gate = load(project / f"evidence/{name}.json")
    assert gate["decision"]["status"] == "provisional", (name, gate)
    assert gate["decision"]["release_eligible"] is False, (name, gate)

# The verify.sh controls agree with the skills' documented behavior.
dev_release = load(d / "controls/nc-dev-release.json")
assert dev_release["decision"]["status"] == "provisional", dev_release
assert dev_release["decision"]["release_eligible"] is False, dev_release
dev_permit = load(d / "controls/nc-dev-permit.json")
assert dev_permit["decision"]["status"] == "provisional", dev_permit
assert dev_permit["decision"]["release_eligible"] is False, dev_permit
bad_evidence = load(d / "controls/nc-bad-evidence.json")
assert not bad_evidence["ok"] and bad_evidence["status"] == "review_rejected", bad_evidence
stale = load(d / "controls/nc-stale.json")
assert stale["kind"] == "stale" and not stale["ok"], stale
assert stale["diagnostic"] == "requested revision differs from the result revision", stale
missing = load(d / "controls/nc-missing.json")
assert missing["kind"] == "stale" and not missing["ok"], missing
assert missing["diagnostic"] == "goal is absent from the requested revision", missing
assert stale["diagnostic"] != missing["diagnostic"], (stale, missing)

print("skills acceptance: four workflows run verbatim from the shipped skills,")
print("the proof audit enforces the documented allowed axioms, the owner")
print("approval gate rejects silent replacements, project inputs and the")
print("approved record are preserved, and all seven negative controls held")
print("with distinct exit codes and diagnostics.")
PY

echo "SKILLS ACCEPTANCE VERIFIED"
