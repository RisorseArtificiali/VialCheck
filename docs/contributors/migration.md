# Phase 1 → Phase 2 Migration Map

This map records the contributor handoff for issue #11. It separates public product entry points from evidence kept by the operator. It does not claim parity beyond the executed evidence.

## Public entry points

| Migration item | Public entry point or separate authority |
| --- | --- |
| CLI and frontend | [Frontend reference](../reference/frontend.md) and [configuration reference](../reference/config.md) |
| Numeric profile 1 and numeric profile 2 | [Migration case index](../../tests/fixtures/migration/case-index.json) and [numeric migration checks](../../tests/migration/numeric.sh) |
| Approved protocol example and approved sequence example | [Protocol example](../../tests/migration/protocol.sh) and [sequence example](../../tests/migration/sequence.sh) |
| Typed effect replay | [Runtime acceptance checks](../../tests/acceptance/runtime/verify.sh) and [runtime reference](../reference/runtime.md) |
| Original and changed rollback Lean proof controls | [Rollback proof checks](../../tests/migration/proofs.sh) and [parity guide](../reference/parity.md) |
| Phase 1 lightweight replay and portable replay | [Replay checks](../../tests/migration/replay.sh) |
| Historical cache evidence | Operator-held Phase 1 exit-report authority. The product cache is deferred to a later milestone. |
| External project qualification | Operator-held qualification authority. It is evidence for that external project, not a VialCheck product dependency. |

Use the [parity guide](../reference/parity.md) for native reproducible commands. This map does not add commands or release artifacts.

## Executed evidence

The implemented Linux integrated suite passed 294 exact observations. The executed evidence covers:

- Both approved public examples.
- Runtime capture and replay.
- Both original and changed rollback proof controls.
- Both lightweight and portable replay forms.
- The withheld evaluator control, with no result claimed beyond that control's recorded status.

Native Apple Silicon CI builds and tests the root product. This is not a statement of full parity with operator-supplied external artifacts. Full parity is a separate gate.

## Accepted partial evidence

- D2 remains partial and provisional, as accepted by the owner.
- Checked generator BIR was unavailable. The dependent bound therefore remains provisional.
- Both widened generator negative cases are recorded: **(11, 3)** and **(10, 11)**.
- The corrected external case remains Phase 1 evidence. It is not a product input.
- Historical cache receipts remain in the separately kept exit report. They are not part of the product cache in this migration.

## Checkout, prerequisites, and ownership

Start from a clean checkout. Local evidence uses separately supplied reviewed source and dependency bundles. These bundles are external prerequisites. VialCheck does not distribute them in this change.

The operator supplies and owns the external proof and replay artifacts and their qualification evidence. Those inputs are not locally verified product behavior. Public fixtures, migration scripts, and reference documents remain the product entry points listed above.
