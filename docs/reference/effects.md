# Effect order, suspension and response identity

The reference effects model proves ordered effects, persistent suspension and
exactly one accepted response for the active branch and request. The pending
relation and the delivery rule live in `lean/Reference/Effects.lean`, the
approved restart scenario in `lean/Reference/Resume.lean`; both build on the
approved revision in [the reference ledger](ledger.md).

## Approved scenario

- Branch 1 emits the charge (identity 1, cost 3, sequence 1) and is
  abandoned. Branch 2 becomes active while suspended and emits the retry
  request (identity 2, cost 2, sequence 2).
- The pending relation carries the branch and sequence identifiers in
  emission order across the branch switch.
- The late reply of the abandoned branch arrives and is refused: the state,
  the pending relation, the sequence watermark and the emission history are
  unchanged.
- The protocol restarts. The durable record reloads unchanged, so the active
  reply is accepted after the restart exactly as it would have been before.
- The active reply is delivered twice: the first delivery resumes the branch
  with the positive outcome and erases the answered effect; the repeated
  delivery matches nothing and changes nothing.
- Swapping two distinct requests keeps the final value on both artifact
  traces (5 either way); the emission order itself is carried by the sequence
  identifiers.

## Run

Prerequisites are the [Blood capture guide](capture.md) toolchain — including
the `wasm-ld` visibility requirement for the capture clean environment — with
`CAPTURE_COMPILER`, `CAPTURE_CLANG` and `CAPTURE_STD_STORE` set, plus Lean,
wasmtime and wasm-tools on PATH.

```sh
bash tests/acceptance/effects/verify.sh OUT
```

The entry point captures the charge primitive into `OUT/bir`, compiles the
terminal dispatch to `OUT/terminal.wasm`, checks the ordered emission traces
and the swapped traces on both artifacts, elaborates
`lean/Reference/Effects.lean` and `lean/Reference/Resume.lean`, and writes
`OUT/audit.txt` with the environmental premises, the observed and proved
parts per property, both artifact digests, the compiler identity and the
exact theorem types. It returns zero only when every expected result matches,
including the negative controls.

## Environmental premises and evidence split

- Premises: reply delivery timing and order come from the environment; the
  durable record is the whole effect state (ledger, active branch, next
  sequence, pending relation); abandoned branches keep their recorded
  emissions; the assumptions of each property follow the scope selection
  convention of listing them by property.
- Observed parts: the BIR evaluator trace (4294967303 then 4294967301), the
  swapped trace (4294967302 then 4294967301) and the wasmtime dispatch traces
  on the same request identifiers.
- Proved parts: identifier-carrying pending relation, ordered emission
  appends, unmatched-reply no-op, exactly-once acceptance, restart
  preservation, swap invariance of the final value, and the artifact trace
  relations.

## Targeted controls

- A delivery that ignores the branch check accepts the late reply of the
  abandoned branch: `tests/fixtures/effects/controls/stale-model.lean` fails
  to compile, while the approved model keeps the suspended state unchanged.
- A delivery that keeps the matched effect pending re-accepts the repeated
  reply and re-emits an effect each time: `controls/duplicate-model.lean`
  fails to compile, while the approved model erases the answered effect.
- An emitter that orders its pending relation out of emission order fails
  the ordered-effects property: `controls/reorder-model.lean` fails to
  compile, while the approved model appends every effect.

## Limits

- Delivery matches the active branch only; replies for other pending
  branches stay pending until their own branch is active again. There is no
  timeout or cancellation of pending effects in this reference.
- Persistence is modelled as reloading the whole durable record; crash
  windows inside an emission step are outside this reference.
- The response identity is (branch, sequence, identity); replaying the same
  sequence on a new branch is refused because the branch differs, and
  cross-branch sequence reuse is deliberately permitted.
