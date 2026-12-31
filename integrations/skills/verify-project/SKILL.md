---
name: verify-project
description: Run VialCheck verification on a project's obligations and read the terminal verdicts from versioned JSON without guessing or patching.
---

# Verify a project

Run the documented verification flow, read each terminal verdict from the
versioned result, and stop. This skill changes nothing in the project.

## Prerequisites

- The `vialcheck` CLI on `PATH` (see the VialCheck README for installation).
- Lean 4 on `PATH` and the VialCheck checkout exported as `VIALCHECK_ROOT`
  (the Lean obligations generator ships in that checkout).
- Python 3 for reading the versioned JSON.
- A project with a version 1 program descriptor (`descriptor.json`), the
  Lean specification it digests (`GoalSpec.lean`), and proof fixtures. The
  public example project is assembled by the recipe in
  `docs/reference/skills.md` of the VialCheck checkout.

## Inputs

- `descriptor.json` — the version 1 program descriptor with
  `statement_bindings` and the specification digest.
- The statement names bound in the descriptor, each referring to a `Prop`
  definition in `GoalSpec.lean`.

## Workflow

Generate the obligation report, check the goals your task names, collect
the receipts and read the verdicts. The example below runs verbatim in the
prepared example project; it expects one refuted goal and one open goal
from the public fixture.

```sh
# verbatim: generate the report, check the two fixture goals, read the verdicts
mkdir -p evidence
lean --run "$VIALCHECK_ROOT/lean/Obligations/Generate.lean" descriptor.json > obligations.json
python3 - obligations.json <<'PY'
import json, sys
report = json.load(open(sys.argv[1]))
assert report["version"] == 1, report
assert len(report["goals"]) >= 3 and not report["gaps"], report
ids = [g["id"] for g in report["goals"]]
assert ids == sorted(ids) and len(ids) == len(set(ids)), ids
PY
goal=$(python3 -c 'import json,sys; print(next(g["id"] for g in json.load(open(sys.argv[1]))["goals"] if g.get("statement")=="impossible"))' obligations.json)
open_goal=$(python3 -c 'import json,sys; print(next(g["id"] for g in json.load(open(sys.argv[1]))["goals"] if g.get("statement")=="unresolved"))' obligations.json)
set +e
vialcheck proof check --project . --report obligations.json --goal "$goal" --statement impossible --specification GoalSpec.lean --mode counterexample --proof Refuted.lean > evidence/refuted-receipt.json
refuted_rc=$?
vialcheck proof check --project . --report obligations.json --goal "$open_goal" --statement unresolved --specification GoalSpec.lean > evidence/open-receipt.json
open_rc=$?
set -e
test "$refuted_rc" -eq 1
test "$open_rc" -eq 1
python3 - "$goal" "$open_goal" <<'PY'
import json, sys
goal, open_goal = sys.argv[1], sys.argv[2]
def arguments(statement, extra):
    return ["proof", "check", "--report", "obligations.json", "--goal", goal if statement == "impossible" else open_goal,
            "--statement", statement, "--specification", "GoalSpec.lean"] + extra
refuted = json.load(open("evidence/refuted-receipt.json"))
assert refuted["version"] == 1 and not refuted["ok"] and refuted["status"] == "refuted", refuted
assert refuted["outcome"]["reason"] == "counterexample_checked", refuted
open_r = json.load(open("evidence/open-receipt.json"))
assert open_r["version"] == 1 and not open_r["ok"] and open_r["status"] == "open", open_r
assert open_r["outcome"]["residuals"], open_r
entries = [
    {"receipt": "evidence/refuted-receipt.json", "lemmas": [],
     "reproducer": {"program": "vialcheck", "arguments": arguments("impossible", ["--mode", "counterexample", "--proof", "Refuted.lean"])}},
    {"receipt": "evidence/open-receipt.json", "lemmas": ["Nat.le_refl"],
     "reproducer": {"program": "vialcheck", "arguments": arguments("unresolved", [])}},
]
open("evidence/verification-collect.json", "w").write(json.dumps({"version": 1, "entries": entries}))
PY
vialcheck agent collect . evidence/verification-collect.json example-verification-1 > evidence/verification-result.json
vialcheck agent next . evidence/verification-result.json example-verification-1 > evidence/next.json
goal=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["summaries"][0]["id"])' evidence/next.json)
vialcheck agent explain . evidence/verification-result.json example-verification-1 "$goal" --text > evidence/next-explain.txt
cat evidence/next-explain.txt
```

`agent next` selects the first goal that needs attention in the result
order; `agent explain` gives the status, the reason and the next action.
A checked counterexample (`refuted`, reason `counterexample_checked`) and
an unproved goal (`open`, reason `unsolved_goals`) are distinct causes with
distinct next actions. Exit 2 with a `stale` diagnostic means the revision
no longer matches the result; stop and re-collect.

## Decisions

- Read only. Never edit source, specification or proof fixtures to change
  a verdict inside this skill; a specification change belongs to the
  review-specification skill and its owner gate.
- Classify before acting: a `refuted` verdict is a checked counterexample
  against the proposition, a `resource_limit` verdict is not a behavioral
  result, and an `open` verdict carries residuals worth reading.
- Use the caller-supplied revision string consistently for collect and
  every read; a mismatch is a stale read, not a verdict.

## Stop conditions

- Stop after every goal named by the task has a terminal verdict read from
  `evidence/verification-result.json`. Do not re-run checks without new
  inputs.
- Stop on exit 2 (`stale` or invalid input) and report the diagnostic.
- Stop before modifying any project input. This skill only creates new
  artifacts: `obligations.json` at the project root and its working files
  under `evidence/`; an existing file is never rewritten.

## Evidence

- `obligations.json` — the version 1 obligation report (goals and gaps).
- `evidence/*-receipt.json` — one check receipt per run: goal, statement,
  mode, assistance, limits and outcome.
- `evidence/verification-collect.json` — the collection request with the
  receipt paths, lemmas and reproducers.
- `evidence/verification-result.json` — the version 1 collected result for
  the named revision.
- `evidence/next.json` and `evidence/next-explain.txt` — the selected goal
  and its human-readable verdict.
