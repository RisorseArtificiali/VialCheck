# Review and approve a Lean specification

Use a separate review step before accepting a proposed Lean specification
for release. The proposal can come from a person or an agent. Set
`--origin human` or `--origin agent` to record its provenance.

## Check the review evidence

Run this example from the VialCheck checkout.

```sh
vialcheck spec review --project . --property rollback \
  --source tests/fixtures/approval/corrected_candidate.lean \
  --assumptions tests/fixtures/approval/corrected_premises.txt \
  --prior-assumptions tests/fixtures/approval/weak_premises.txt \
  --evidence tests/fixtures/approval/corrected_review.lean
```

The evidence file is a Lean fragment. VialCheck compiles the selected
specification on its own. It then imports that module into the review
fragment and compiles the review in a temporary directory.
Mark descriptions with `-- Example: `, `-- Edge case: ` and `-- Vacuity: `.
The JSON result shows these notes, the evidence path, its SHA-256 and
the added and removed assumption lines. Lean checks the statements in the
evidence. The reviewer checks that those statements cover the intended
property and premises. Use `--lean` to select an installed Lean 4 executable.

The [weak fixture](../../tests/fixtures/approval/weak_proposal.lean) admits a
refund of 2 at state 7 and has an impossible boundary precondition. The
corrected review checks that rollback preserves state with zero refund and
that state 3 satisfies the boundary precondition.

## Apply an owner decision

Store the owner decision in a separate
[approval record](../../schemas/approval-v1.json). Set the property ID,
the exact SHA-256 of the Lean file and of the assumptions file, the owner
identity and a decision reference. Treat the record as a trusted input and
protect changes to it through the repository's owner review controls.

```sh
vialcheck spec check-approval --project . --property rollback \
  --source tests/fixtures/approval/corrected_candidate.lean \
  --assumptions tests/fixtures/approval/corrected_premises.txt \
  --approval tests/fixtures/approval/owner-approval.json \
  --profile release
```

The command reports the actual input digests and approval status for this
property. Exact matches pass this approval gate. A missing record or changed
digest yields a provisional result. The development profile permits provisional
checks. The release profile rejects them with exit 1. Invalid inputs return
exit 2. Run the check separately for other properties to preserve their status.
Release qualification also applies the project's proof and evidence policy.

## Use the GitHub check

Copy [the composite action](../../integrations/git/spec-review.yml) to
`.github/actions/spec-review/action.yml` in the project. After checkout and
installation of the trusted VialCheck binary, add a workflow step like this.

```yaml
- uses: ./.github/actions/spec-review
  with:
    property: rollback
    specification: specs/rollback.lean
    assumptions: specs/rollback-assumptions.txt
    approval: specs/approvals/rollback.json
```

Configure owner review on approval record changes and make the workflow
required for release branches. Supply the record from the approved revision.

Run the fixture with Blood, Lean 4 and Python 3 on PATH.

```sh
bash tests/acceptance/approval/verify.sh
```
