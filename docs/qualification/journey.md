# Qualification journey record

Status: **UNQUALIFIED**. This record assembles the clean user stages of
the issue 57 journey with real public commands and inputs, runs one
actual complete Linux user journey that carries the real digests end to
end, and separates the measured outcomes from the owner-deferred
evidence. Nothing here is a release decision; publication is a separate
authorization.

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
outputs, asserted on their specific diagnostics rather than bare exit
codes: the silently added premise is refused at BOTH layers — the release
gate names the changed input (`approval no longer matches:
assumptions_sha256`, exit 1) and the policy decision blocks on
`specification-provisional` under both profiles; the substituted module
is a digest mismatch naming the member at the bundle floor (exit 2), with
the portable pre-replay refusal and the kernel replay identity control
carried by the bundle and dogfood stages; and the missing response is
observed on the reference model by the journey's own Lean run — a
five-stale-reply trace keeps the outcome pending with the exact effect
(branch/sequence/identity) still active and the state unchanged, and one
matching reply for that effect resumes the branch and clears it,
kernel-checked (`stalled_trace_exposes_premise` and the matching-reply
resume), with the compiled reference sources digested in the record as
the probe's source binding. The fairness premise is the exposed liveness
premise. The recipient's externally obtained Lean kernel is
byte-identified against the producer's declared toolchain.

The dual release check means both of: the two-policy decision
(development pass, release certification semantics) made from this
journey's measured evidence, and the dual-artifact identity chain of the
release rehearsal (native archive, its inventory and the OCI image built
from that exact archive). The dogfood stage's evidence carries three
distinct statement kinds — kernel-checked Lean claims, compiled
observations, and the unverified engine-to-model correspondence (the
trusted bridge) — with the binding digests recorded in its own receipt.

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
| dogfood | `tests/dogfood/verify.sh` | the compiled certification binding and retained baseline identity (#55) |
| onboarding | `tests/acceptance/onboarding/verify.sh` | the README-only fresh-install journey (#56) |
| release | `tests/acceptance/release/verify.sh` | the fail-closed release decision, the release-inventory controls and the measured deep-check rehearsal (#53) |

## What is missing

No implementation input is missing anymore: #53, #55 and #56 are merged
and their stages run above. The remaining gaps are owner-deferred
evidence, linked rather than simulated:

- **#109** — quiet reference-host performance measurements.
- **#110** — blind cloud and local Thinkingless agent executions.
- **#113** — Apple Silicon source onboarding receipts.
- **#70** — the native arm64 release leg, carried as outstanding by the
  release decision (outside the Phase 2 milestone by owner scope); never
  skipped silently, never claimed as parity.

## Record contract

`journey.sh OUT_DIR` writes `journey-record.json` with the revision, host,
tools, stage log digests, proof and bundle identities, and the three
observed controls. The `distribution` block binds the exact revision and
version to the five artifact sizes and digests, the dependency and license
inventory, and the measured release decision. The `certification` block
retains the compiled engine binding and the baseline identity digest.
The recorded verdict is `UNQUALIFIED` while the follow-up evidence remains
outstanding. Authorization to publish stays separate.

Run the [public acceptance check](../../tests/acceptance/journey/verify.sh)
with an empty directory argument to retain the stage logs, flow record
and all versioned release artifacts together.
