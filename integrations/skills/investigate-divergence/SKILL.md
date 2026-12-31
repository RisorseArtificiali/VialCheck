---
name: investigate-divergence
description: Compare two VialCheck verification runs, classify what diverged and why, and report it without patching code or raising limits.
---

# Investigate a divergence

Compare two verification runs of the same goals, classify the change, and
report it. This skill reads and reports; it never patches.

## Prerequisites

- The `vialcheck` CLI on `PATH`, Lean 4 on `PATH`, `VIALCHECK_ROOT`
  exported, Python 3 available (see the verify-project skill).
- Two runs over the same obligation report with receipts in the project,
  each identified by a caller-supplied revision string.

## Inputs

- Receipt files for the previous and the current run, the obligation
  report they reference, and two distinct revision strings.

## Workflow

Check the same goal under both runs, collect each run with its own
revision, and read the difference. The example runs verbatim in the
prepared example project: the same goal that proved in the previous run
hits the wall-time limit in the current run.

```sh
# verbatim: reproduce both runs, diff them, and classify the divergence
mkdir -p evidence
reg_goal=$(python3 -c 'import json,sys; print(next(g["id"] for g in json.load(open(sys.argv[1]))["goals"] if g.get("statement")=="regular"))' obligations.json)
goal_imp=rollback/source/obligation_fixture.helper/advance/step
goal_open=rollback/source/obligation_fixture.machine/initial/initialization
vialcheck proof check --project . --report obligations.json --goal "$goal_imp" --statement impossible --specification GoalSpec.lean --mode counterexample --proof Refuted.lean > evidence/refuted-receipt.json || test $? -eq 1
vialcheck proof check --project . --report obligations.json --goal "$goal_open" --statement unresolved --specification GoalSpec.lean > evidence/open-receipt.json || test $? -eq 1
vialcheck proof check --project . --report obligations.json --goal "$reg_goal" --statement regular --specification GoalSpec.lean --mode manual --proof Manual.lean > evidence/landed-receipt.json
set +e
vialcheck proof check --project . --report obligations.json --goal "$reg_goal" --statement regular --specification GoalSpec.lean --mode manual --proof Slow.lean --wall-ms 250 > evidence/timeout-receipt.json
timeout_rc=$?
set -e
test "$timeout_rc" -eq 1
python3 - "$goal_imp" "$goal_open" "$reg_goal" <<'PY'
import json, sys
goal_imp, goal_open, reg_goal = sys.argv[1:4]
def arguments(goal, statement, extra):
    return ["proof", "check", "--report", "obligations.json", "--goal", goal,
            "--statement", statement, "--specification", "GoalSpec.lean"] + extra
def entry(receipt, goal, statement, extra):
    return {"receipt": receipt, "lemmas": [], "reproducer": {"program": "vialcheck", "arguments": arguments(goal, statement, extra)}}
refuted = entry("evidence/refuted-receipt.json", goal_imp, "impossible", ["--mode", "counterexample", "--proof", "Refuted.lean"])
open_e = entry("evidence/open-receipt.json", goal_open, "unresolved", [])
previous = {"version": 1, "entries": [
    entry("evidence/landed-receipt.json", reg_goal, "regular", ["--mode", "manual", "--proof", "Manual.lean"]),
    refuted, open_e]}
current = {"version": 1, "entries": [
    entry("evidence/timeout-receipt.json", reg_goal, "regular", ["--mode", "manual", "--proof", "Slow.lean", "--wall-ms", "250"]),
    refuted, open_e]}
open("evidence/baseline-collect.json", "w").write(json.dumps(previous))
open("evidence/probe-collect.json", "w").write(json.dumps(current))
PY
vialcheck agent collect . evidence/baseline-collect.json example-baseline-0 > evidence/baseline-result.json
vialcheck agent collect . evidence/probe-collect.json example-probe-1 > evidence/probe-result.json
vialcheck agent diff . evidence/probe-result.json example-probe-1 evidence/baseline-result.json example-baseline-0 > evidence/run-diff.json
vialcheck agent explain . evidence/probe-result.json example-probe-1 "$reg_goal" --text > evidence/diverged-explain.txt
vialcheck agent explain . evidence/probe-result.json example-probe-1 "$goal_imp" --text > evidence/counterexample-explain.txt
cat evidence/run-diff.json
cat evidence/diverged-explain.txt evidence/counterexample-explain.txt
python3 - evidence/run-diff.json <<'PY'
import json, sys
diff = json.load(open(sys.argv[1]))
assert diff["version"] == 1, diff
assert len(diff["differences"]) == 1, diff
change = diff["differences"][0]
assert change["previous_status"] == "proved" and change["current_status"] == "resource_limit", change
assert change["current_reason"] == "timeout", change
PY
```

Classify before acting. A `resource_limit` change with reason `timeout` is
not a behavioral regression: the next action is to increase the wall time
or simplify the proof, and the change is reported as such. A `refuted`
verdict is a checked counterexample with the next action to replay it; the
two explanations above have different next actions for that reason.

## Decisions

- Report the divergence with its cause; do not patch source, specification
  or proof to make the difference disappear.
- Never raise resource limits silently to turn a failure into a pass; a
  limit change is a decision to record in the evidence, made by the owner
  of the budget, not by this skill.
- Prefer the run diff over re-reading full logs: the diff names exactly the
  goals whose status or reason changed between the two revisions.

## Stop conditions

- Stop after the difference is classified and written to the evidence
  directory.
- Stop on exit 2 (`stale` revision or missing goal) and report the
  diagnostic; a stale read never becomes a verdict. The two cases carry
  distinct diagnostics: a revision mismatch is not a missing goal.
- Stop before changing anything; if the classification is a real property
  change, hand it to the review-specification skill.
- Stop before modifying any project input: this skill only creates new
  artifacts under `evidence/`.

## Evidence

- `evidence/run-diff.json` — the version 1 difference list between the two
  revisions.
- `evidence/diverged-explain.txt` and `evidence/counterexample-explain.txt`
  — the per-goal verdicts with distinct next actions.
- `evidence/baseline-collect.json` and `evidence/probe-collect.json` — the
  two collection requests.
- `evidence/baseline-result.json` and `evidence/probe-result.json` — the
  two version 1 results with their caller-supplied revisions
  (`example-baseline-0`, `example-probe-1`).
