# The verification journey harness

The harness runs one Linux user journey with public inputs, then runs the
supporting acceptance checks and assembles the exact candidate's distribution
evidence. The record distinguishes the measured Linux run, outstanding
qualification evidence, and authorization to publish.

## Run it

Prerequisites are the union of the composed stages' prerequisites: blood
with `BLOOD_STD_STORE`, wasm-tools, Lean 4 (`LEAN`), python3, wasmtime,
the paired capture toolchain (`CAPTURE_COMPILER`, `CAPTURE_CLANG`,
`CAPTURE_STD_STORE`, `CAPTURE_COMPILER_SHA256`), `ENDIVE_JARS`, Docker
and user network namespaces for the offline comparison. Configure the
matched stock and instrumented Blood inputs described in the
[release rehearsal guide](release.md). Set `JOURNEY_RECIPIENT_LEAN` if
the recipient uses a separately installed checker. It must match the
digest declared by the producing installation.

```sh
tests/qualification/journey.sh OUT_DIR
```

The harness writes `journey-record.json`, the per-stage logs, the exact
release rehearsal and its checked inventory, and `flow/flow-record.json`
into `OUT_DIR`. See
[../qualification/journey.md](../qualification/journey.md) for the
journey step table, the stage table and the pending evidence links.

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
   artifact digest. An unchanged check reproduces both receipts using
   a byte-identical checker copy with execution disabled.
5. `vialcheck trust`, `bundle create` and `bundle check` produce the two
   distributed bundles binding the same specification/assumptions
   digests and their own root artifact digests.
6. Measured runtime probes compare the artifacts with the Lean model.
7. The three affected-failure controls run on this project's own
   outputs: a silently added premise, a substituted module and the
   missing response — observed on the reference model as a stalled trace
   that keeps the outcome pending with the exact effect still active,
   reversed by one matching reply (kernel-checked; the fairness premise
   is the exposed liveness premise).
8. A separate recipient directory re-hashes the bundle members and
   verifies the installed Lean checker against the declared tool digest
   before replaying either proof.
9. `vialcheck policy decide` derives the development/release decisions
   from this journey's measured evidence only. The dual release check
   means both the two-policy decision and the rehearsal's dual-artifact
   identity chain (the native archive, its inventory and the OCI image
   built from that exact archive).

Every digest equality (specification, assumptions, artifacts, receipts,
bundles, recipient re-hash) is measured and asserted on these outputs;
no aggregate stage exit stands in for another step's identity.

## Run the public acceptance check

```sh
bash tests/acceptance/journey/verify.sh OUT_DIR
```

Use an empty output directory to retain the evidence. With no argument,
the verifier uses temporary storage. It checks the source, specification,
assumption and artifact bindings, the three distinct failure controls,
the stage log digests, and the exact versioned distribution inventory.

## Limits

- The measured host is Linux x86_64. The final native checks (#70) and
  source onboarding (#113) for Apple Silicon remain separate follow-ups.
- The performance stage records pilot evidence. Reference-host
  qualification remains in #109. The checked repair protocol is included
  in the rehearsal while blind agent runs remain in #110.
- The release rehearsal records a blocked publication decision with
  absent authorization. The fixture approval is scoped to the project's
  specification and assumptions.
- The journey's owner record is the documented approval-v1 fixture
  procedure; a real release approval remains a separate owner decision.
