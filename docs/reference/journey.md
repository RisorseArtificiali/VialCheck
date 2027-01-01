# The verification journey harness

The journey harness assembles the independently ready clean user stages
with real public commands and inputs, runs ONE actual clean Linux user
journey that carries the real digests end to end, and keeps the
integrated journey explicitly UNQUALIFIED until the final inputs exist.
It adds no simulation: every stage is an existing public acceptance
verifier run unchanged, the single journey walks the shipped commands
itself, and the record separates measured outcomes from prerequisites,
deferrals and missing inputs.

## Run it

Prerequisites are the union of the composed stages' prerequisites: blood
with `BLOOD_STD_STORE`, wasm-tools, Lean 4 (`LEAN`), python3, wasmtime,
the paired capture toolchain (`CAPTURE_COMPILER`, `CAPTURE_CLANG`,
`CAPTURE_STD_STORE`, `CAPTURE_COMPILER_SHA256`) and `ENDIVE_JARS`.

```sh
tests/qualification/journey.sh OUT_DIR
```

The harness writes `journey-record.json`, the per-stage logs, the
journey's own `flow/flow-record.json` and the raw stage array into
`OUT_DIR`. See
[../qualification/journey.md](../qualification/journey.md) for the
journey step table, the stage table, the recorded missing inputs and the
pending evidence links.

## The single journey procedure

The flow assembles one clean user project from public checkout inputs
(`tests/fixtures/trust`, `tests/import/cases.blood`,
`frontends/blood/examples/budget`) and walks it through the shipped
commands:

1. `vialcheck import tests` imports the public Blood tests.
2. `vialcheck spec review` (origin agent) exposes the weak proposal;
   `vialcheck spec check-approval --profile release` refuses it.
3. The corrected specification is reviewed and approved: the owner
   record (approval-v1) binds the exact specification and assumptions
   digests.
4. `lean/Obligations/Generate.lean` plus `vialcheck proof check`
   produce kernel-checked receipts per target, each bound to the exact
   artifact digest.
5. `vialcheck trust`, `bundle create` and `bundle check` produce the two
   distributed bundles binding the same specification/assumptions
   digests and their own root artifact digests.
6. Measured runtime probes compare the artifacts with the Lean model.
7. The three affected-failure controls run on this project's own
   outputs: a silently added premise, a substituted module and the
   missing-response fairness premise.
8. A separate clean installation holding only the bundles re-hashes
   every member, re-derives the bindings and replays both kernels.
9. `vialcheck policy decide` derives the development/release decisions
   from this journey's measured evidence only.

Every digest equality (specification, assumptions, artifacts, receipts,
bundles, recipient re-hash) is measured and asserted on these outputs;
no aggregate stage exit stands in for another step's identity.

## Run the public acceptance check

```sh
bash tests/acceptance/journey/verify.sh
```

It asserts that every ready stage ran through its real verifier, that
the single journey ran end to end with its digest threads asserted
equal, that the three affected-failure controls carry their distinct
measured outcomes (in the stages and re-measured on the journey's own
outputs), that the exact missing inputs (#53, #55, #56) are recorded,
that the deferred #109/#110/#113 evidence is linked rather than
simulated, and that the verdict is UNQUALIFIED with the reason.

## Limits

- Apple Silicon receipts are a post-Phase-2 follow-up after the recorded
  attempt threshold (#113); only the Linux x86_64 host is measured here.
- The journey composes, records and classifies; it adds no evidence of
  its own and makes no qualification claim while #53, #55 and #56 are
  pending.
- The journey's owner record is the documented approval-v1 fixture
  procedure; a real release approval remains a separate owner decision,
  and publication remains a separate authorization.
