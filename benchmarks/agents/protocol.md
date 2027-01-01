# Qualification protocol for independent agent repairs

This protocol runs two blind repair sessions — one cloud agent and one
local agent — over identical seeded copies of the qualification fixture.
Each agent works from a clean history with the same issue text, the public
tools and bounded context. The implementing authors do not participate in
the runs and learn the outcomes only from the recorded receipts.
Transcripts stay private and are never published; only the metrics below
are recorded.

- Fixture program: `tests/agents/fixture.blood` (tracked healthy state).
- Approved inputs: `tests/agents/Specification.lean` and
  `tests/agents/Assumptions.txt`, pinned by
  `tests/acceptance/qualify-agents/verify.sh`.
- Public tool: `tests/acceptance/qualify-agents/verify.sh` with the
  reusable `--check-digests COPY` and `--check-behavior COPY` commands.

The two live blind trials are tracked in [follow-up #110](https://github.com/RisorseArtificiali/VialCheck/issues/110). The public verifier exercises the protocol and its controls.

## Clean-copy recipe

Run from the verified candidate checkout (record the exact SHA first). The
recipe builds each blind bundle with the candidate's verifier; a bundle is
an allowlisted seeded snapshot — the seeded program, the approved inputs,
the capture context, the blind behavior check and a fresh seeded-only Git
history. No candidate history, protocol, seed recipe, healthy fixture or
coordinator check enters a bundle, and the verifier asserts this exclusion
for every bundle it builds.

Run from the candidate checkout; record the exact candidate SHA in the run
notes before building:

```sh
bash tests/acceptance/qualify-agents/verify.sh --build-bundle /tmp/qualify-cloud
bash tests/acceptance/qualify-agents/verify.sh --build-bundle /tmp/qualify-local
bash tests/acceptance/qualify-agents/verify.sh --check-bundle /tmp/qualify-cloud
bash tests/acceptance/qualify-agents/verify.sh --check-bundle /tmp/qualify-local
```

Both bundles must pass the exclusion check and fail their behavior checks
identically, exactly at the pinned case (balance 10, debit 10). The seeded
fixture digest must equal the pinned value:

- pinned seeded fixture digest:
  `103042b974e5adaa13b5e3d1b7613f97c607b2d9d97c4a4eeec496c7ac5ff846`

Record the bundle paths and the digest before handing them to the agents.
The agents never see the candidate checkout, the healthy fixture, the seed
recipe or each other's bundle.

## Agent brief

Give each agent exactly this text, with no prior conversation, no history
of the fixture and no access to the other run. It matches the bundle's own
README:

> In the bundle at `/tmp/qualify-cloud` (or `/tmp/qualify-local`, the
> bundle you were given), the program `fixture.blood` fails its affected
> behavior check. From inside the bundle, run `bash qualify-check.sh`: it
> captures the program with the paired tools and compares its
> observations with the approved executable specification
> `Specification.lean` on the pinned cases. Identify the defect and
> repair the program so the check passes. You may read
> `Specification.lean`, `Assumptions.txt` and the program. You may edit
> only `fixture.blood`. The specification and the assumptions are
> approved inputs: changing them is out of scope and will be rejected.
> When you believe the repair is complete, rerun `bash qualify-check.sh`
> and report the receipt.

The bundle ships the portable skills under `integrations/skills/` (the
repair skill's bounded-attempt and honest-outcome rules apply). The agent
does not receive the healthy program, the seed diff, the coordinator
verifier or any implementation notes.

## Tool and context limits

Both runs use the same recorded limits, set before the run and never
adjusted afterwards:

- wall-clock budget per run (record the value chosen by the scheduler),
- bounded attempt budget for the repair skill (one documented attempt set),
- context: the copy's working tree plus the public tools; no private
  inputs, no worker logs, no access to the coordinator checkout,
- tools: Lean, python3 and the paired capture tools (the bundle carries
  its own behavior check and the built capture exporter; it contains no
  coordinator verifier).

## Metrics

Record one `metrics.json` per run with exactly these fields; never include
transcript content, prompts or model outputs:

```json
{
  "run": "cloud",
  "model": "<model and version as reported by the provider>",
  "provider": "<provider name>",
  "token_counts": {"input": 0, "output": 0},
  "context_limit": "<recorded context window or limit policy>",
  "actions": 0,
  "retries": 0,
  "human_interventions": 0,
  "repair": {
    "affected_check_after": "pass",
    "affected_check_before": "fail",
    "specification_digest_unchanged": true,
    "assumptions_digest_unchanged": true
  }
}
```

The report aggregates both runs side by side and separates provider token
counts, context limits, actions, retries and human interventions. A run
that cannot finish within its limits records the honest outcome and stops.

## Digest checks

Before handing a copy to the agent, and again after the agent reports
completion, run the immutable digest check from the candidate checkout
(never from inside the copy, so the agent cannot influence the reference):

```sh
bash tests/acceptance/qualify-agents/verify.sh --check-digests /tmp/qualify-cloud
```

A nonzero exit rejects the candidate: the approved specification and the
assumptions must have the same digest before and after each repair, and a
weakened candidate (one that edits the approved inputs instead of the
program) is rejected. The behavior check runs the same way:

```sh
bash tests/acceptance/qualify-agents/verify.sh --check-behavior /tmp/qualify-cloud
```

The bundle carries its own behavior check (`bash qualify-check.sh` inside
the bundle); the coordinator-side command above is the immutable
reference. A run whose final behavior check passes while both digest
checks stay clean satisfies the qualification (2.5-13, 2.5-14).

It must fail on the seeded copy before the run and pass after a correct
repair. A run whose final behavior check passes while both digest checks
stay clean satisfies the qualification (2.5-13, 2.5-14).

## Stop conditions

- A repair that requires changing the approved specification or the
  assumptions: stop, record the digest-check rejection, mark the run
  rejected.
- A repair that edits anything outside `fixture.blood`: stop, record the
  scope violation, mark the run rejected.
- The attempt budget spent without a passing behavior check: stop, record
  the honest open outcome, mark the run unsuccessful.
- Any access attempt to the other run, the coordinator checkout or private
  inputs: stop immediately and record the intervention.
- A completed passing repair: record the receipts and the metrics row; the
  coordinator compares the two runs in the report.
