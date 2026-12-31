# Prefix reconstruction and branch safety

The reference replay proves that both captured targets reconstruct every
allowed recorded prefix without re-emitting effects or reversing prior
charges. The reconstruction lives in `lean/Reference/History.lean`, the
branch restore safety in `lean/Reference/Rollback.lean`; both build on the
approved revision in [the reference ledger](ledger.md).

## Approved scenario

- The charge (identity 1, cost 3) completes and is recorded. The checkpoint is
  the recorded state after it: seven available, three spent, one emission.
- The protocol suspends. A later request (identity 2) is abandoned without a
  recorded result and stays recorded as abandoned for audit.
- The branch restores from the checkpoint with a failed cancellation. The
  restored state is the checkpoint exactly, whether the cancellation fails or
  succeeds.
- The continuation uses the fresh identity 3 for the retry; identity 2 is
  never re-emitted, and rollback keeps the charges and the recorded history.

## Reconstruct and restore

Prerequisites are the [Blood capture guide](capture.md) toolchain — including
the `wasm-ld` visibility requirement for the capture clean environment — with
`CAPTURE_COMPILER`, `CAPTURE_CLANG` and `CAPTURE_STD_STORE` set, plus Lean,
wasmtime and wasm-tools on PATH.

```sh
bash tests/acceptance/replay/verify.sh OUT
```

The entry point captures the charge primitive into `OUT/bir`, compiles the
terminal dispatch to `OUT/terminal.wasm`, checks the model relations on both
artifacts, elaborates `lean/Reference/History.lean` and
`lean/Reference/Rollback.lean`, and writes `OUT/audit.txt` with the
checkpoint, branch and history assumptions used on each path, the BIR and
WASM relation values, both artifact digests, the compiler identity and the
exact theorem types. It returns zero only when every expected result matches,
including the negative controls.

```sh
lean --run lean/Reference/Ledger.lean retransmit 7      # 7: replay keeps the balance
lean --run lean/Reference/Ledger.lean dispatch 2 0 7 3  # 7: the restore path keeps the checkpoint
```

## Assumptions recorded for the audit

- Checkpoint: the checkpoint is the recorded state after the committed
  prefix; reconstruction replays recorded results only and emits no external
  action.
- History: every recorded result is the step the approved revision prescribes
  (`matchesFrom`); recorded prefixes preserve conservation, the spent bound
  and the outbox watermark by induction, and every prefix of a recorded
  history is itself recorded-compatible.
- Branch: the restored state is the checkpoint unchanged whether cancellation
  fails or succeeds; abandoned identities are distinct from committed
  identities, stay recorded for audit and are never re-emitted.

## Targeted controls

- A restored branch that accepts a duplicate emission identity fails the
  remaining-budget property: `tests/fixtures/replay/controls/duplicate-model.lean`
  fails to compile, and the seeded duplicate debit over the captured BIR
  yields 4 where the model keeps 7.
- A branch restore that re-includes the abandoned request's charge fails the
  restored-state property even when the cancellation failed:
  `controls/abandoned-restore-model.lean` fails to compile.
- A reconstruction that reverses the recorded charge fails the kept-charge
  property: `controls/refund-restore-model.lean` fails to compile, and the
  mutated restore dispatch returns 10 where the model keeps 7.

## Limits

- Reconstruction replays recorded results; it does not re-derive them from
  sources, so a corrupted recording is refused by the matching check and not
  repaired.
- Abandoned identities are retained but not tracked for cancellation retry;
  answering or cancelling them externally is outside this reference.
- The outbox is append-only emission history without answer tracking;
  exact-once reply matching belongs to the protocol issues that continue this
  work.
