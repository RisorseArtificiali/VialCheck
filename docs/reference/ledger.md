# Reference ledger and terminal safety

The reference ledger proves the approved Phase 2 properties on both captured
targets under one approved revision: conservation, monotonic spending, atomic
emission, correct retry charges, success only after a positive result, and
absorbing terminal states. The model lives in
`lean/Reference/Ledger.lean`, the terminal safety proofs and the recorded
theorem types in `lean/Reference/Terminal.lean`.

## Approved revision

- Budget 10, initial charge 3, retry cost 2. A retransmission retains its
  identity and its cost, so seven remain after the initial charge and five
  after the retry.
- Every charge is an atomic emission: the balance, the spent total, the outbox
  entry and the identity watermark commit in one step. The outbox only grows,
  and rollback keeps the charges, the history and the rejected terminal.
- Success needs a positive reply. The success and rejected terminals absorb
  every later request.
- Allowed transitions: `charge` (fresh identity, affordable cost), `retransmit`
  (no new charge; the identity is not consulted in this model and every
  retransmission is absorbed), `retry` (fresh identity, new cost),
  `replyPositive`, `replyNegative`, `rollback`, `succeed`.
- Bounds: `available + spent = budget`, `0 <= spent <= budget`, outbox
  identities never exceed the watermark.

## Prove and check

Prerequisites are the [Blood capture guide](capture.md) toolchain — including
the `wasm-ld` visibility requirement for the capture clean environment — with
`CAPTURE_COMPILER`, `CAPTURE_CLANG` and `CAPTURE_STD_STORE` set, plus Lean,
wasmtime and wasm-tools on PATH. The BIR target is the approved budget charge
primitive; the WASM target is `tests/fixtures/ledger/Terminal.wat`.

```sh
bash tests/acceptance/ledger/verify.sh OUT
```

The entry point captures the charge primitive into `OUT/bir`, compiles the
terminal dispatch to `OUT/terminal.wasm`, checks every relation between the
Lean model and both artifacts, elaborates `lean/Reference/Terminal.lean`, and
writes `OUT/audit.txt` with the revision, the scenario, the allowed
transitions, the bounds, both artifact digests, the compiler identity and the
exact theorem types. It returns zero only when every expected result matches,
including the negative controls.

```sh
lean --run lean/Reference/Ledger.lean charge 10 3        # 4294967303: 2^32 + 7
lean --run lean/Reference/Ledger.lean retransmit 7       # 7: identity and cost retained
lean --run lean/Reference/Ledger.lean dispatch 4 0 5 5   # 5: rollback keeps the charge
```

## Targeted controls

- A rollback that refunds the charge fails the kept-charge property: the
  mutated model in `tests/fixtures/ledger/controls/refund-model.lean` fails to
  compile and the mutated dispatch returns 10 where the model keeps 5.
- A retransmission that charges again fails the remaining-budget property: the
  mutated model in `controls/double-debit-model.lean` fails to compile and a
  second debit over the captured BIR yields 4 where the model keeps 7.
- A success without a positive result fails the open-terminal property: the
  mutated model in `controls/success-model.lean` fails to compile and the
  unguarded dispatch succeeds where the model traps.

## Limits

- The dispatch relation covers affordable charges; affordability is enforced
  by the charge primitive, and dispatch inputs come from valid protocol states.
- The outbox records emission history and never tracks answers; exact-once
  reply matching and checkpoint reconstruction belong to the protocol issues
  that build on this reference.
- The model is single-node with no restart suspension; progress and
  termination under environmental premises are separate criteria.
- Certifying the reference implementation against a policy stays a separate
  policy step; these proofs bind the model and both artifacts, not approvals.
