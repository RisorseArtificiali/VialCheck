# Phase 1 → Phase 2 Migration Map

This map describes the migration from Phase 1 to Phase 2. It lists the artifacts, checks, and evidence that move across the boundary, and it separates what was verified locally from what was provided externally by the test operator.

## Artifacts and links

- CLI and frontend: [../reference/frontend.md](../reference/frontend.md) and [../reference/config.md](../reference/config.md)
- Cross-profile corpus: [../../tests/fixtures/migration/case-index.json](../../tests/fixtures/migration/case-index.json) and [../../tests/migration/numeric.sh](../../tests/migration/numeric.sh)
- Public runtime examples and typed effect replay: [../../tests/acceptance/runtime/verify.sh](../../tests/acceptance/runtime/verify.sh) and [../reference/runtime.md](../reference/runtime.md)
- Approved Lean reference and two formal rollback gates: [../../tests/migration/proofs.sh](../../tests/migration/proofs.sh) and [../reference/parity.md](../reference/parity.md)
- Lightweight and portable replay: [../../tests/migration/replay.sh](../../tests/migration/replay.sh)
- External qualification: https://github.com/maeste/HemoKaizen/blob/80897568600310f40634fe9ca7a974771ee54647/docs/qualification/phase-1-exit-report.md

## Evidence status

- The corrected external case remains evidence from Phase 1. The product uses public fixtures, not the external case as a product input.
- Historical cache receipts remain in the exit report. The product cache is a later milestone and is not part of this migration.
- The owner accepted D2 as partial because checked generator BIR was unavailable. The dependent bound therefore stayed provisional.
- Both widened generator negative cases are recorded: (11, 3) and (10, 11).
- No statement of whole Apple Silicon parity is made here.

## Verified locally vs external inputs

- Verified locally: the public fixtures, the migration scripts, and the reference documents listed above were checked in the local workspace.
- Provided externally by the test operator: the pinned research exit report and the external qualification evidence referenced above. These are inputs to the migration, not locally verified product behavior.

## Notes

- The external qualification link is pinned to a specific commit and is used as evidence, not as a product dependency.
- The product cache is explicitly deferred to a later milestone.
- The provisional dependent bound reflects the unavailable checked generator BIR and should not be treated as final.
