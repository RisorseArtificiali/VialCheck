# Conditional progress and termination

The reference progress model proves that the kernel accepts progress and
termination on both paths with explicit environmental premises. The progress
theorems and the stalled counter-trace live in `lean/Reference/Progress.lean`,
the budget ranking argument in `lean/Reference/Termination.lean`; both build
on the approved revision in [the reference ledger](ledger.md) and on the
reconstruction and effects stacks of the same revision.

## Premises, properties, bounds and negative examples

- Fairness (environmental): every pending effect of the active branch
  eventually receives a reply or a timeout. Property: `progress_by_reply`
  resumes within one fair event and `progress_by_timeout` retries with the
  positive cost; bound: one environmental event for a reply resume, one retry
  cycle for a timeout resume. Negative example: the stalled trace
  (`stalled_trace_exposes_premise`) delivers the abandoned-branch reply
  forever, the outcome stays pending and the state stays enabled - the
  missing premise is exactly the fairness premise.
- Positive retry cost: `RetryCost = 2 > 0` (`retry_cost_positive`). Property:
  `emission_measure_decreases` and `emit_measure_decreases` strictly increase
  the spent total inside the budget bound; bound: the budget itself bounds
  the number of positive-cost emissions. Negative example:
  `tests/fixtures/progress/controls/zero-cost-model.lean` re-emits at zero
  cost and loses the ranking.
- Absorbing rollback domain: rollback is terminal and absorbing
  (`rollback_domain_absorbing`; the general absorption theorems live in
  `lean/Reference/Terminal.lean` of the #29 revision). Negative example:
  `tests/fixtures/progress/controls/endless-rollback-model.lean` reopens the
  rejected terminal, which falls outside the declared domain.

## Run

Prerequisites are the [Blood capture guide](capture.md) toolchain — including
the `wasm-ld` visibility requirement for the capture clean environment — with
`CAPTURE_COMPILER`, `CAPTURE_CLANG` and `CAPTURE_STD_STORE` set, plus Lean,
wasmtime and wasm-tools on PATH.

```sh
bash tests/acceptance/progress/verify.sh OUT
```

The entry point captures the charge primitive into `OUT/bir`, compiles the
terminal dispatch to `OUT/terminal.wasm`, checks the measure descent on both
artifact paths (approved order, swapped order and timeout-retry
continuation), elaborates `lean/Reference/Progress.lean` and
`lean/Reference/Termination.lean`, runs the three negative controls, and
writes `OUT/audit.txt` linking each premise to its property, bound and
negative example, with both artifact digests, the compiler identity, the
combined predecessor commit and the exact theorem types. It returns zero only
when every expected result matches.

```sh
lean --run lean/Reference/Ledger.lean charge 5 2        # 4294967299: the timeout retry consumes the measure
lean --run lean/Reference/Ledger.lean dispatch 4 0 3 7  # 3: rollback keeps the charges
```

## Limits

- Fairness is stated as the two environmental resolutions (reply, timeout)
  and their counter-trace; no temporal encoding of "eventually" is claimed
  beyond the conditional theorems and the stalled exposure.
- The timeout retry can only fire while the budget can afford the positive
  cost; a budget-exhausted state terminates instead of progressing.
- Persistence across restart is the #31 durable record; this module does not
  add crash-window semantics.
