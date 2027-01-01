# The verification journey harness

The journey harness assembles the independently ready clean user stages
with real public commands and inputs, and keeps the integrated journey
explicitly UNQUALIFIED until the final inputs exist. It adds no
simulation: every stage is an existing public acceptance verifier run
unchanged, and the record separates measured outcomes from
prerequisites, deferrals and missing inputs.

## Run it

Prerequisites are the union of the composed stages' prerequisites: blood
with `BLOOD_STD_STORE`, wasm-tools, Lean 4 (`LEAN`), python3, wasmtime,
the paired capture toolchain (`CAPTURE_COMPILER`, `CAPTURE_CLANG`,
`CAPTURE_STD_STORE`, `CAPTURE_COMPILER_SHA256`) and `ENDIVE_JARS`.

```sh
tests/qualification/journey.sh OUT_DIR
```

The harness writes `journey-record.json`, the per-stage logs and the raw
stage array into `OUT_DIR`. See
[../qualification/journey.md](../qualification/journey.md) for the stage
table, the recorded missing inputs and the pending evidence links.

## Run the public acceptance check

```sh
bash tests/acceptance/journey/verify.sh
```

It asserts that every ready stage ran through its real verifier, that
the three affected-failure controls carry their distinct measured
outcomes, that the exact missing inputs (#53, #55, #56 and the pending
#48 review) are recorded, that the deferred #109/#110/#113 evidence is
linked rather than simulated, and that the verdict is UNQUALIFIED with
the reason.

## Limits

- Apple Silicon receipts are a post-Phase-2 follow-up after the recorded
  attempt threshold; only the Linux x86_64 host is measured here.
- The harness adds no evidence of its own: it composes, records and
  classifies.
- Publication remains a separate authorization and is not part of the
  harness.
