---
name: resolve-proof
description: Attempt one bounded repair of an open VialCheck proof obligation, record the actual outcome, and stop honestly instead of weakening the property.
---

# Resolve one proof obligation

Work one open obligation at a time with a bounded attempt budget. Record
the actual proof or failure result, including how the proof was produced.

## Prerequisites

- The `vialcheck` CLI on `PATH`, Lean 4 on `PATH`, `VIALCHECK_ROOT`
  exported, Python 3 available (see the verify-project skill).
- A collected result (`result.json`) or an obligation report
  (`obligations.json`) naming the goal to resolve, and the Lean
  specification it was generated against.

## Inputs

- The stable goal ID and its bound statement name.
- A proof candidate: either the exported skeleton refined by you, or an
  existing proof fragment in the project.

## Workflow

Explain the goal, export the candidate skeleton, spend one documented
attempt, and record the outcome. The example runs verbatim in the prepared
example project: the `unresolved` goal stays open after the automatic
strategies, so the budget is spent and the attempt stops; a goal that can
land demonstrates the receipt flow with a manual proof.

```sh
# verbatim: one bounded attempt, then a landing repair with recorded assistance
mkdir -p evidence
open_goal=$(python3 -c 'import json,sys; print(next(g["id"] for g in json.load(open(sys.argv[1]))["goals"] if g.get("statement")=="unresolved"))' obligations.json)
reg_goal=$(python3 -c 'import json,sys; print(next(g["id"] for g in json.load(open(sys.argv[1]))["goals"] if g.get("statement")=="regular"))' obligations.json)
vialcheck proof explain --project . --report obligations.json --goal "$open_goal" > evidence/open-explain.json
vialcheck proof export --project . --report obligations.json --goal "$open_goal" --statement unresolved > evidence/open-candidate.json
set +e
vialcheck proof check --project . --report obligations.json --goal "$open_goal" --statement unresolved --specification GoalSpec.lean > evidence/repair-attempt.json
attempt_rc=$?
set -e
test "$attempt_rc" -eq 1
python3 - evidence/repair-attempt.json <<'PY'
import json, sys
receipt = json.load(open(sys.argv[1]))
assert receipt["version"] == 1 and not receipt["ok"] and receipt["status"] == "open", receipt
assert receipt["outcome"]["reason"] == "unsolved_goals" and receipt["outcome"]["residuals"], receipt
assert receipt["mode"] == "automatic" and receipt["assistance"] == "none", receipt
PY
vialcheck proof check --project . --report obligations.json --goal "$reg_goal" --statement regular --specification GoalSpec.lean --mode manual --proof Manual.lean > evidence/landed-receipt.json
python3 - evidence/landed-receipt.json <<'PY'
import json, sys
receipt = json.load(open(sys.argv[1]))
assert receipt["version"] == 1 and receipt["ok"] and receipt["status"] == "proved", receipt
assert receipt["outcome"]["reason"] == "kernel_checked", receipt
assert receipt["mode"] == "manual" and receipt["assistance"] == "human", receipt
# The proof audit must be present, of kind proof, and may depend only on
# the documented allowed axioms; the exact set is a Lean toolchain property
# and is never assumed.
audit = receipt["outcome"]["audit"]
assert audit is not None and audit["kind"] == "proof", receipt
assert set(audit["axioms"]) <= {"propext", "Classical.choice", "Quot.sound"}, audit
PY
python3 - "$open_goal" "$reg_goal" <<'PY'
import json, sys
open_goal, reg_goal = sys.argv[1], sys.argv[2]
def entry(receipt, goal, statement, extra):
    return {"receipt": receipt, "lemmas": [],
            "reproducer": {"program": "vialcheck", "arguments": ["proof", "check", "--report", "obligations.json",
                             "--goal", goal, "--statement", statement, "--specification", "GoalSpec.lean"] + extra}}
entries = [
    entry("evidence/landed-receipt.json", reg_goal, "regular", ["--mode", "manual", "--proof", "Manual.lean"]),
    entry("evidence/repair-attempt.json", open_goal, "unresolved", []),
]
open("evidence/repair-collect.json", "w").write(json.dumps({"version": 1, "entries": entries}))
PY
vialcheck agent collect . evidence/repair-collect.json example-repair-1 > evidence/repair-result.json
vialcheck agent explain . evidence/repair-result.json example-repair-1 "$reg_goal" --text > evidence/landed-explain.txt
vialcheck agent explain . evidence/repair-result.json example-repair-1 "$open_goal" --text > evidence/open-explain.txt
cat evidence/landed-explain.txt evidence/open-explain.txt
```

The automatic checker records `assistance: none`. A manual proof records
the actual assistance: `human` when you wrote it, `agent` when external
assistance produced it. After a proof lands, read its audit: the audited
term must be of kind `proof`, and its transitive axioms must sit inside
the allowed set `propext`, `Classical.choice`, `Quot.sound` — the exact
subset depends on the Lean toolchain and is never assumed. A missing
audit, a different kind, or any axiom outside the set (an admitted
theorem) fails this check and the receipt must not be collected.

## Decisions

- Never weaken the statement, the premises or the limits to make a goal
  land. A property change is a specification change and goes through the
  review-specification skill and its owner approval gate.
- Record the actual assistance value; never present agent-produced work as
  `human`.
- Spend the attempt budget per goal, then stop. Residuals in an `open`
  receipt are the input for the next attempt, not a reason to retry blind.
- A `rejected_proof` receipt means Lean rejected the candidate against the
  required proposition; stop and compare the proof statement with the goal
  statement instead of resubmitting.

## Stop conditions

- Stop when the goal is proved (`kernel_checked`) with the audit accepted
  and the receipt collected, or when the attempt budget is spent with the
  goal still open.
- Stop on a checked counterexample: the proposition is false; take it to
  review-specification, never to another proof attempt.
- Stop on exit 2 and report the diagnostic unchanged.
- Stop before modifying any project input: this skill only creates new
  artifacts under `evidence/`.

## Evidence

- `evidence/open-explain.json` — the goal's status, premises and residuals.
- `evidence/open-candidate.json` — the exported candidate source.
- `evidence/repair-attempt.json` and `evidence/landed-receipt.json` — the
  actual outcomes with mode, assistance, limits and audit.
- `evidence/repair-collect.json` — the collection request with the receipt
  paths, lemmas and reproducers.
- `evidence/repair-result.json` — the version 1 collected result for the
  named revision.
- `evidence/*-explain.txt` — the collected verdicts with next actions.
