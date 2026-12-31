# Watch mode: streaming consistent incremental results

`vialcheck watch` observes a set of project-relative inputs and, each time
they fall quiet, runs the one-shot verification command you configure — the
standalone CLI stays the reference for the final revision. Every step of the
lifecycle is emitted as a versioned JSONL event
([`schemas/watch-v1.json`](../../schemas/watch-v1.json)), one JSON object per
line in strict `seq` order, so an external reader can reconstruct the current
verdict and compare it with a clean one-shot run.

## Lifecycle

```sh
vialcheck watch PROJECT \
  --watch proof-receipts.json --watch receipts/monotonic-spend.json \
  --settle-ms 400 --poll-ms 25 --max-runs 3 \
  -- vialcheck agent collect . proof-receipts.json {revision}
```

- `--watch PATH` (repeatable) names the watched inputs. Their content, in the
  given order, defines the **revision**: the SHA-256 of the
  `path=digest;…` fingerprint, so a revision is exactly a content state.
- `--settle-ms` is the quiet window: edits that arrive inside it **coalesce
  into one run** grouped under the next run ID (`r1`, `r2`, …). `--poll-ms`
  is the observation interval. `--max-runs` bounds created runs and ends the
  watch once all work is reported; `--max-wait-ms` is the total budget.
- The check command after `--` runs once per executed run with the project as
  working directory. `{revision}` and `{project}` are substituted; the
  revision argument binds the check output to the run: a result document
  whose revision differs from the run's is reported as `verdict: error` and
  never accepted as the run's outcome. `--check-timeout-ms` bounds each
  check; a check killed by the timeout is reported with `check_status` 4.

Events:

| Event | Carries |
| --- | --- |
| `watch_start` | `watch_id`, the watched set, the check command, `settle_ms` |
| `run_start` | `run_id`, the settled `revision`, the `changed` paths, the run it `supersedes` |
| `run_result` | one per goal the check reported: `goal_id`, `status`, bound to the run's `revision` |
| `run_skipped` | a queued run replaced before execution: `superseded_by` names the replacing run |
| `run_complete` | `verdict` (`pass`/`fail`/`error`), `check_status`, the `goals` id/status set, and `current` |
| `watch_stop` | the number of `runs` created and the `stop_reason` |

**Supersession.** A run created while a previous check is still executing
supersedes it. The slow prior run is not cancelled: it runs to completion,
and its late `run_complete` is retained as an observation with
`current: false` — a slow prior run can never overwrite the latest result.
A run queued behind a still-busy check that is replaced before it ever
executes is reported as `run_skipped` and never completes. Only the latest
created run's completion may carry `current: true`. A broken input (for
example a malformed manifest) surfaces as an error run that is current —
the broken state is the truth — and the next valid edit recovers with a
fresh run ID.

## Run

```sh
bash tests/acceptance/watch/verify.sh OUT
```

The entry point builds the CLI from the clean checkout and drives three
controls from `tests/fixtures/watch`: a rapid A/B/C burst that must coalesce
into one run bound to C's content revision; a slow stale completion where B's
1.5 s check is superseded by C and then D while it runs (the queued run is
skipped, the late completion arrives `current: false`, the final current
verdict is D's); and a syntax error followed by a correction that recovers
with a fresh run. It replays the last current completion against a standalone
`vialcheck agent collect` on the frozen inputs — revision and per-goal
statuses must match the one-shot run exactly (the external reader
reconstruction), recomputes the content revision independently, checks the
event stream is strictly ordered and shape-stable across a replay, and
verifies the usage contract with its distinct exit-2 diagnostics. It returns
zero only when every expected result, including each negative control,
matches, and writes `OUT/events-*.jsonl`, `OUT/runs.jsonl` and `OUT/audit.txt`.

## Limits

- The watcher executes one check at a time; superseded checks run to
  completion (bounded by `--check-timeout-ms`) and are suppressed at the
  result level, not cancelled. Run IDs never repeat within a watch.
- The check is an external command that reads the watched inputs when it
  runs: if the inputs change while a slow check executes, its report
  describes the newer content under the older revision. The revision
  binding above detects a lying revision but not lying goal states; checks
  that must be immune can snapshot their inputs from the revision digest.
- Edits are observed by polling content digests, not filesystem events; the
  observation latency is bounded by `--poll-ms`. A watched input that is
  momentarily absent digests as `absent`, which is itself a change.
- The affected set reported per run is currently every goal the check
  reports. When the dependency-invalidation work of
  [VialCheck #36](https://github.com/RisorseArtificiali/VialCheck/issues/36)
  lands, its affected-results output connects exactly here: `run_start`
  already carries the per-run `changed` path set, and the `run_result` /
  `run_complete` goal sets become #36's affected goals instead of the full
  check output. No lifecycle event changes.
- `vialcheck watch` itself never fails a build: verdicts belong to the check
  and to the policy decisions that consume them.
