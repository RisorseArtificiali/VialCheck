# Portable agent workflows

VialCheck ships four portable skills and an agent guide under
`integrations/`. Each skill exercises one workflow with the installed CLI
and public documentation only: no embedded orchestration, no private
tools, no research inputs. External harnesses own model selection,
scheduling and retries.

| Skill | Workflow | Entry |
| --- | --- | --- |
| `verify-project` | verification | read terminal verdicts from versioned JSON |
| `resolve-proof` | repair | one bounded attempt, honest assistance, honest stop |
| `investigate-divergence` | divergence analysis | run diff, cause classification, report |
| `review-specification` | specification review | review, expose, owner approval gate |

Copy a skill directory into your harness's skill location, or point the
harness at `integrations/skills/<name>/SKILL.md`. The agent guide for a
consumer project is [integrations/agents/AGENTS.md.example](../../integrations/agents/AGENTS.md.example).

## Prerequisites

- The `vialcheck` CLI on `PATH` (see the project README).
- Lean 4 on `PATH` and the VialCheck checkout exported as `VIALCHECK_ROOT`.
- Python 3 for reading versioned JSON.

## The example project

The skills' examples run verbatim in a prepared project directory. Build
it from the public fixtures shipped in the VialCheck checkout:

```sh
mkdir -p project/approval project/evidence
cp "$VIALCHECK_ROOT/tests/fixtures/tactics/"*.lean project/
cp "$VIALCHECK_ROOT/tests/fixtures/approval/"* project/approval/
```

Then bind the fixture goals to their statements and digest the
specification into a version 1 program descriptor:

```sh
python3 - "$VIALCHECK_ROOT" <<'PY'
import hashlib, json, sys
from pathlib import Path
root, project = Path(sys.argv[1]), Path("project")
fixture = json.loads((root / "tests/fixtures/goals/program.json").read_text())
fixture["specification_sha256"] = hashlib.sha256((project / "GoalSpec.lean").read_bytes()).hexdigest()
fixture["statement_bindings"] = [
    {"goal_id": "rollback/source/obligation_fixture.pure/add/arithmetic", "statement": "regular"},
    {"goal_id": "rollback/source/obligation_fixture.helper/advance/step", "statement": "impossible"},
    {"goal_id": "rollback/source/obligation_fixture.machine/initial/initialization", "statement": "unresolved"},
]
(project / "descriptor.json").write_text(json.dumps(fixture))
PY
```

The example project has one provable goal (`regular`), one goal with a
checked counterexample (`impossible`) and one genuinely open goal
(`unresolved`), plus the weak and corrected specification proposals of the
approval fixtures. Goal IDs are stable across unrelated edits.

## Verbatim examples

Every skill carries fenced blocks whose first line is `# verbatim:`.
Those blocks are the documented examples: they run as-is with `bash -e`
from the prepared project directory and assert their documented outcomes
inline. Run the four skills in the order listed above: each example reads
the obligation report and receipts the earlier examples wrote, and
re-derives what it needs where that is cheap. Any other fenced block is
illustrative prose support. The public acceptance check extracts the
verbatim blocks from the skills and runs them in that order in a fresh
temporary project, so the shipped examples cannot drift from the CLI.

## What the gate proves

The review-specification workflow demonstrates the criterion this guide
exists for: a proposal is reviewed before acceptance, the review
presentation exposes what the proposal would silently accept (the weak
fixture admits a refund of 2 at state 7 and carries an impossible boundary
precondition), and the owner approval record binds exact file digests. A
statement or premise that changes without a fresh owner record stays
`provisional`, and the release profile rejects it with exit 1. The
development profile reports the same change as `provisional` instead of
blocking, so development evidence and release evidence stay distinct.

## Limits

- The examples cover the toy budget fixture domain of the public fixtures:
  obligations with statement bindings, one counterexample mode check, one
  bounded repair attempt, one run-to-run divergence and one proposal gate.
- Cross-engine replay (BIR, Wasmtime, Endive) and capture need external
  prerequisites and are documented in [import.md](import.md) and
  [parity.md](parity.md); the skills do not embed them.
- The skills only create new artifacts inside the project and never
  modify an existing file: `obligations.json` at the project root,
  collected results, receipts, review and gate JSONs under `evidence/`,
  and generated proposal copies under `proposals/`. The project inputs —
  the descriptor, the fixtures and the approved owner record — stay
  byte-for-byte unchanged, and the public acceptance checks that.
- Approval authority stays with the owner. The agent records origin and
  returns the presentation; nothing in the skills signs an approval.

Run the public check from a clean checkout with Blood, Lean 4 and Python 3
on `PATH`:

```sh
bash tests/acceptance/skills/verify.sh
```
