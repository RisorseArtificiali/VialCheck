# Verification, policy and certification decisions

The policy decision table separates three decisions that must never collapse
into one: what the verification observed, what the selected policy accepts,
and whether certification is complete. The table is a pure function in
`src/policy/evaluate.blood` — no side effects, deterministic over the
observations and the selected policy — so later proofs can reason about it
directly. The versioned output contract is
[`schemas/decision-v1.json`](../../schemas/decision-v1.json).

## Decision table

Observations (version 1):

- `runtime_ok`: the runtime observation matched; a mismatch is a conflicting
  observation that is retained as a cause.
- `bir_proof`: `proved`, `refuted`, `missing` or `rejected_proof` (the
  receipt records that the attempted proof was rejected).
- `wasm_goal`: `proved`, `timeout` (the check was skipped by a timeout),
  `unresolved` (an open goal), `missing`, `refuted` or `rejected_proof`.
  `missing` and `rejected_proof` are distinct: the first means no receipt
  exists, the second means the receipt exists with the established rejected
  status.
- `specification_approved`: false means a provisional specification.
- `contract_assumed`: true means the dependency is assumed rather than
  tested.
- `coverage_known`: false means coverage observations are unavailable.

Decisions:

- Certification is **blocked** — under every policy — when the BIR proof or
  the WASM goal is refuted, missing or rejected, or when the specification is
  provisional. A refutation can never issue full certification, and a policy
  cannot promote a missing or rejected proof. The cause names the target and
  the state, for example `wasm-goal:rejected_proof`.
- The **development** policy passes when the runtime matched, the BIR proof
  is proved, and the WASM goal is proved, unresolved or timed out. An
  unresolved or timed-out WASM goal is retained as a cause and certification
  stays **incomplete**: a development pass can coexist with incomplete
  certification. An assumed contract is permitted and retained as a cause.
- The **release** policy passes and certifies **complete** only when the
  runtime matched, both proofs are proved, the specification is approved, the
  contract is tested and coverage is known. Any shortfall is a `fail` with
  certification **incomplete** and its causes.
- The three output dimensions — `verdict`, `certification` and `causes` —
  are rendered together in the decision JSON and as the runner exit status
  (0 pass, 1 fail, 2 usage or input error).

## Run

```sh
bash tests/acceptance/policy/verify.sh OUT
```

The entry point builds the decision-table CLI from the pure module, compares
the reviewed decision table in `tests/fixtures/policy/rows.json` — exact
expectations for both policies on all three output dimensions — enumerates
every observation combination, checks the three invariants above, and writes
`OUT/decisions.jsonl` and `OUT/audit.txt`. It returns zero only when every
expected result, including each negative control, matches.

```sh
echo '{"runtime_ok": true, "bir_proof": "proved", "wasm_goal": "unresolved", "specification_approved": true, "contract_assumed": true, "coverage_known": true}' > /tmp/obs.json
vialcheck policy decide /tmp/obs.json development
# {"schema_version":1,"policy":"development",...,"verdict":"pass","certification":"incomplete","causes":["wasm-goal:unresolved","contract-assumed"]}
```

## Limits

- The table decides from the six observation dimensions only; it does not
  re-run checks, validate receipts or read evidence files. The observations
  come from the verification layers of the same revision.
- Coverage is a known/unknown dimension; per-effect coverage decisions belong
  to the comparison policy module. Lost guarantees against a recorded
  baseline are detected separately by the
  [baseline comparison](baseline.md), whose verdict is an independent input
  to this decision.
- Certification values describe this decision only; the release packaging and
  distribution steps consume the decision and stay separate.
