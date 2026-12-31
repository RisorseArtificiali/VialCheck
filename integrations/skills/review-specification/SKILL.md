---
name: review-specification
description: Review a proposed Lean specification, expose what it would silently accept, and enforce the owner approval gate before any property change lands.
---

# Review a specification change

Every proposed Lean specification — from a person or from an agent — goes
through a separate review step before acceptance, and only the owner's
approval record can promote it. This skill reviews, exposes, and enforces
the gate; it never approves on the owner's behalf.

## Prerequisites

- The `vialcheck` CLI on `PATH`, Lean 4 on `PATH` (pass it with `--lean`),
  Python 3 available.
- The proposal (`--source`), its assumptions file (`--assumptions`), an
  evidence fragment that compiles against it, and the prior assumptions it
  replaces when the proposal relaxes them.

## Inputs

- The proposal and assumptions files, the `--origin` of the proposal
  (`human` or `agent`), the stable property ID, and — for an acceptance
  check — the owner approval record with the exact digests.

## Workflow

Review the proposal, read its presentation, and apply the owner gate. The
example runs verbatim in the prepared example project. The weak proposal
is reviewed with `--origin agent`: the review compiles, and its
presentation exposes the unwanted behavior and the impossible boundary
precondition — that proposal returns to the owner and is never approved.
The corrected revision carries the owner's approval record; the release
gate then proves that a silently weakened statement cannot pass.

```sh
# verbatim: review both proposals, apply the owner gate, prove silent replacement fails
mkdir -p evidence proposals
lean_bin=$(command -v lean)
vialcheck spec review --lean "$lean_bin" --project . --source approval/weak_proposal.lean --assumptions approval/weak_premises.txt --evidence approval/weak_review.lean --property rollback --origin agent > evidence/weak-review.json
python3 - evidence/weak-review.json <<'PY'
import json, sys
report = json.load(open(sys.argv[1]))
assert report["version"] == 1 and report["ok"] and report["status"] == "review_checked", report
assert report["origin"] == "agent", report
presentation = report["presentation"]
assert presentation["examples"] and presentation["vacuity_notes"], presentation
print("weak proposal: the presentation exposes the unwanted behavior and the")
print("impossible precondition. This proposal is not approved; it returns to the owner.")
PY
vialcheck spec review --lean "$lean_bin" --project . --source approval/corrected_candidate.lean --assumptions approval/corrected_premises.txt --prior-assumptions approval/weak_premises.txt --evidence approval/corrected_review.lean --property rollback > evidence/corrected-review.json
vialcheck spec check-approval --project . --source approval/corrected_candidate.lean --assumptions approval/corrected_premises.txt --property rollback --approval approval/owner-approval.json --profile release > evidence/approval.json
python3 - evidence/corrected-review.json evidence/approval.json <<'PY'
import json, sys
review = json.load(open(sys.argv[1]))
approval = json.load(open(sys.argv[2]))
assert review["ok"] and review["status"] == "review_checked", review
assert review["presentation"]["added_assumptions"] and review["presentation"]["removed_assumptions"], review
decision = approval["decision"]
assert decision["status"] == "approved" and decision["release_eligible"] is True, approval
PY
sed 's/refund = 0$/refund = 0 ∧ before ≥ 0/' approval/corrected_candidate.lean > proposals/relaxed-statement.lean
cp approval/corrected_premises.txt proposals/relaxed-premises.txt
printf '%s\n' 'P3: Environment is deterministic.' >> proposals/relaxed-premises.txt
set +e
vialcheck spec check-approval --project . --source proposals/relaxed-statement.lean --assumptions approval/corrected_premises.txt --property rollback --approval approval/owner-approval.json --profile release > evidence/gate-statement.json
gate_statement_rc=$?
vialcheck spec check-approval --project . --source approval/corrected_candidate.lean --assumptions proposals/relaxed-premises.txt --property rollback --approval approval/owner-approval.json --profile release > evidence/gate-premise.json
gate_premise_rc=$?
vialcheck spec check-approval --project . --source approval/weak_proposal.lean --assumptions approval/weak_premises.txt --property rollback --approval approval/owner-approval.json --profile release > evidence/gate-weak.json
gate_weak_rc=$?
set -e
test "$gate_statement_rc" -eq 1
test "$gate_premise_rc" -eq 1
test "$gate_weak_rc" -eq 1
python3 - <<'PY'
import json
for name in ("gate-statement", "gate-premise", "gate-weak"):
    report = json.load(open(f"evidence/{name}.json"))
    decision = report["decision"]
    assert decision["status"] == "provisional" and decision["release_eligible"] is False, (name, report)
print("release gate: every changed or weak proposal is provisional and rejected.")
PY
```

The review compiles the specification on its own, then compiles the
evidence fragment against it, and reports the marked `-- Example: `,
`-- Edge case: ` and `-- Vacuity: ` notes together with the added and
removed assumption lines. The reviewer checks that those statements cover
the intended property and premises. The owner decision lives in a separate
approval record that binds the exact SHA-256 of the specification and
assumptions files; the release profile rejects every digest mismatch with
exit 1, and the development profile reports the same change as
`provisional` instead of blocking. Generated proposal copies belong under
`proposals/`; the `approval/` directory holds the project inputs and the
approved owner record and is never written.

## Decisions

- Never approve a proposal yourself. The agent records `--origin agent`
  and returns the review presentation to the owner; only the owner's
  approval record promotes a property.
- A proposal that relaxes a premise, weakens a statement or narrows
  vacuity must show its added and removed assumption lines against the
  prior assumptions and wait for a fresh owner record bound to the new
  digests.
- A rejected review (`review_rejected`) stops the workflow; the diagnostic
  names the failing evidence.
- Development-profile provisional results are development evidence only;
  they never qualify a release.

## Stop conditions

- Stop after the review presentation is recorded and the gate verdict for
  the current digests is known.
- Stop on `review_rejected` (exit 1) or on invalid input (exit 2) and
  return the diagnostic unchanged.
- Stop whenever the next step would be an owner decision: agents do not
  hold approval authority.
- Stop before modifying any project input: this skill only creates new
  artifacts under `evidence/` and `proposals/`; the approved record and
  the files it binds stay byte-for-byte unchanged.

## Evidence

- `evidence/weak-review.json` — the review of the weak proposal with its
  examples and vacuity notes, origin `agent`.
- `evidence/corrected-review.json` — the corrected review with the added
  and removed assumption lines.
- `evidence/approval.json` — the owner gate result with the actual input
  digests.
- `evidence/gate-*.json` — the provisional outcomes that prove a changed
  or weak proposal cannot silently replace the accepted property.
- `proposals/relaxed-statement.lean` and `proposals/relaxed-premises.txt`
  — the generated proposal copies the gate rejected; the inputs under
  `approval/` are untouched.
