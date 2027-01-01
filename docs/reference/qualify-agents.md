# Qualify independent agent repairs

This guide describes the qualification protocol that measures whether an
independent cloud or local agent can identify and repair a seeded defect in
the qualification fixture using only public tools, without changing the
approved specification, and rerun the affected checks successfully.

## Fixture and approved inputs

- `tests/agents/fixture.blood` is the tracked, healthy qualification
  program: a single `settle` operation over two `u32` values.
- `tests/agents/Specification.lean` is the approved executable
  specification; `tests/agents/Assumptions.txt` records the approved
  assumptions. Both files are approved inputs: their SHA-256 digests are
  pinned by the public verifier and must not change during a repair.
- `benchmarks/agents/protocol.md` is the reproducible execution brief for
  each blind run: the clean-copy recipe with the seeded reference defect,
  the identical agent brief, the tool and context limits, the metrics
  schema and the stop conditions.

The fixture, recipe and checks are ready to use. The owner deferred the
actual cloud and local Thinkingless runs to [follow-up #110](https://github.com/RisorseArtificiali/VialCheck/issues/110).
The coordinator schedules both runs so each participant starts without
prior knowledge of the repair.

## Reusable protocol commands

The public verifier doubles as the protocol tool. Both commands read the
copy's own files and compare them with the pins carried by the candidate
checkout.

```sh
bash tests/acceptance/qualify-agents/verify.sh --check-digests COPY_DIR
bash tests/acceptance/qualify-agents/verify.sh --check-behavior COPY_DIR
```

- `--check-digests` exits 0 only when the copy's approved inputs match the
  pinned digests; it rejects a weakened candidate with a diagnostic naming
  the changed file.
- `--check-behavior` captures the copy's program with the paired tools and
  compares it with the approved executable specification on pinned cases;
  it exits 0 only when every case matches. On the seeded copy it fails
  exactly at the pinned off-by-one case.

## Full acceptance check

Prerequisites: blood, wasm-tools, Lean 4 (`LEAN`, default `lean`), python 3,
and the paired capture tools (`CAPTURE_COMPILER`, `CAPTURE_CLANG`,
`CAPTURE_STD_STORE`), following [capture.md](capture.md).

```sh
bash tests/acceptance/qualify-agents/verify.sh
```

The verifier validates the whole machinery without running any agent: the
healthy fixture passes its own behavior check, the recipe produces two
identical seeded copies with the pinned seeded digest, the seeded defect
fails exactly the pinned case, a weakened specification and tampered
assumptions are rejected by the digest check, a correct program state passes
both checks, and the protocol and reference documents carry the required
sections, pins and links.

## Limits

- The fixture is deliberately small (one pure operation, four pinned
  cases); the qualification pattern, not the program's complexity, is the
  object of study.
- The seeded defect and its digest are public by design; the qualification
  measures independent diagnosis and repair, not secrecy.
- The two blind runs are scheduled separately by the coordinator; this
  verifier never runs an agent and records no provider metrics itself.
- Transcripts stay private; only the `metrics.json` fields of the protocol
  are aggregated into the report.
