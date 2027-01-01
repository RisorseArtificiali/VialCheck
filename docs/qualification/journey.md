# Qualification journey record

Status: **UNQUALIFIED**. This record assembles the independently ready
clean user stages of the issue 57 journey with real public commands and
inputs, runs one actual clean Linux user journey that carries the real
digests end to end, and separates the measured outcomes from the exact
missing final inputs and the owner-deferred evidence. Nothing here is a
release decision; publication is a separate authorization.

## The one actual user journey

The harness walks ONE clean user project (public checkout inputs only)
through the shipped commands itself; no stage exit stands in for another
step's identity. The real digests observed at each step are threaded and
asserted equal:

| Step | Command | Evidence carried |
|---|---|---|
| Import | `vialcheck import tests` | the public Blood scenarios and the fixture exclusion |
| Weak review | `vialcheck spec review --origin agent` | the weak proposal exposed by the presentation |
| Weak gate | `vialcheck spec check-approval --profile release` | refused: provisional, exit 1 |
| Corrected review + approval | `vialcheck spec review`, `spec check-approval --profile release` | approved exit 0; the owner record binds the exact specification and assumptions digests |
| Proof receipts | `vialcheck proof check` per target | kernel-checked receipts whose `goal.target_digest` is the exact artifact digest |
| Bundles | `vialcheck trust`, `bundle create`, `bundle check` per target | both target bundles bind the same specification/assumptions digests and their own root artifact digest |
| Runtime | BIR evaluator, wasmtime vs the Lean model | measured probes match at every point |
| Recipient replay | re-hash, re-derive, kernel replay on a clean installation | both kernels accept; the specification and root artifact digests equal the producer's |
| Policy | `vialcheck policy decide` | development/release decisions derived only from this journey's evidence |

The three affected-failure controls are re-measured on this journey's own
outputs: the silently added premise is rejected by the release gate (exit
1, the changed input named), the substituted module is a digest mismatch
naming the member (exit 2), and the missing response is exposed by the
journey's own Lean run of the reference progress audit
(`stalled_trace_exposes_premise`: the stalled trace keeps the outcome
pending and exposes exactly the fairness premise).

## What ran

Each stage additionally invokes an existing public acceptance verifier
unchanged. The harness (`tests/qualification/journey.sh`) records the
exact verifier command, its exit code and its log per stage, plus the
revision, host architecture and tool versions.

| Stage | Verifier | Journey role |
|---|---|---|
| import | `tests/acceptance/import/verify.sh` | import Blood tests and replay the regression |
| skills | `tests/acceptance/skills/verify.sh` | weak proposal refusal, corrected approval, owner gates |
| bundle | `tests/acceptance/bundle/verify.sh` | dual artifact identities, recipient replay, substituted-module control |
| invalidate | `tests/acceptance/invalidate/verify.sh` | incremental verification with transitive invalidation |
| watch | `tests/acceptance/watch/verify.sh` | the watched change event stream |
| progress | `tests/acceptance/progress/verify.sh` | the missing-response liveness premise |
| baseline | `tests/acceptance/baseline/verify.sh` | regression detection against a captured baseline |
| performance | `tests/acceptance/performance/verify.sh` | incremental correctness and pilot observability |
| e14 | `tests/acceptance/e14/verify.sh` | offline portable verification study |

## What is missing

The final integrated journey cannot be qualified until these inputs
exist:

- **#53** — the version-matched release inventory and the repeatable
  deep-check report; no tag rehearsal exists at this revision.
- **#55** — the certification kernel that decides full certification
  against invalid cache entries, provisional specifications, refutations
  and changed artifacts.
- **#56** — the README-only onboarding receipts on Linux x86_64 and
  Apple Silicon.

## Pending evidence

Linked, not simulated; the owner deferred each:

- **#109** — quiet reference-host performance measurements.
- **#110** — blind cloud and local Thinkingless agent executions.
- **#113** — onboarding evidence.

## Record contract

`journey.sh OUT_DIR` writes `journey-record.json` (schema: revision,
host, tools, per-stage verifier/exit/log, the single-journey
`journey_flow` block with its steps, controls, digest threads and
identity assertions, the three controls with their carried stages and
outcomes, `missing_inputs`, `pending_evidence`, and
`qualification.verdict` = `UNQUALIFIED` with the reason), the per-stage
logs, `flow/flow-record.json` (the journey's own record) and
`stages.jsonl` (the raw stage array). The public acceptance check is
[tests/acceptance/journey/verify.sh](../../tests/acceptance/journey/verify.sh).
