# Qualification journey record

Status: **UNQUALIFIED**. This record assembles the independently ready
clean user stages of the issue 57 journey with real public commands and
inputs, and separates them from the exact missing final inputs and the
owner-deferred evidence. Nothing here is a release decision; publication
is a separate authorization.

## What ran

Each stage invokes an existing public acceptance verifier unchanged. The
harness (`tests/qualification/journey.sh`) records the exact verifier
command, its exit code and its log per stage, plus the revision, host
architecture and tool versions.

| Stage | Verifier | Journey role |
|---|---|---|
| import | `tests/acceptance/import/verify.sh` | import Blood tests and replay the regression |
| skills | `tests/acceptance/skills/verify.sh` | weak proposal refusal, corrected approval, owner gates |
| bundle | `tests/acceptance/bundle/verify.sh` | dual artifact identities, recipient replay, substituted-module control |
| invalidate | `tests/acceptance/invalidate/verify.sh` | incremental verification with transitive invalidation |
| watch | `tests/acceptance/watch/verify.sh` | the watched change event stream |
| progress | `tests/acceptance/progress/verify.sh` | the missing-response liveness premise |

The three affected-failure controls carry their distinct measured
outcomes inside those stages: the unapproved assumption is rejected by
the release-profile approval gate (skills), the substituted module is a
named digest mismatch (bundle), and the missing response exposes exactly
the fairness premise (progress).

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
- **#48 (draft #115)** — the baseline regression comparison with the
  invalidation-evidence control, in independent review; the baseline
  stage joins the journey when it merges.

## Pending evidence

Linked, not simulated; the owner deferred each:

- **#109** — quiet reference-host performance measurements.
- **#110** — blind cloud and local Thinkingless agent executions.
- **#113** — onboarding evidence.

## Record contract

`journey.sh OUT_DIR` writes `journey-record.json` (schema: revision,
host, tools, per-stage verifier/exit/log, the three controls with their
carried stages and outcomes, `missing_inputs`, `pending_evidence`, and
`qualification.verdict` = `UNQUALIFIED` with the reason), the per-stage
logs, and `stages.jsonl` (the raw stage array). The public acceptance
check is [tests/acceptance/journey/verify.sh](../../tests/acceptance/journey/verify.sh).
