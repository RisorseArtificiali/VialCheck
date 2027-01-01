# Watch mode: streaming consistent incremental results

`vialcheck watch` observes a set of project-relative inputs and, each time
they fall quiet, runs the one-shot verification command you configure — the
standalone CLI stays the reference for the final revision. Every run executes
against a **frozen snapshot** of the whole project staged after the settle and
verified against the run's revision, so edits that land while a check runs
cannot leak into its results. Every step of the lifecycle is emitted as a
versioned JSONL event ([`schemas/watch-v1.json`](../../schemas/watch-v1.json)),
one JSON object per line in strict `seq` order, so an external reader can
reconstruct the current verdict and compare it with a clean one-shot run.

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

**Frozen inputs and accepted results.** Each run stages a private copy of
the whole project (including `.vialcheck`, so cached evidence is frozen too)
and verifies that the copy's watched fingerprint equals the run's revision
before the check starts; a staging race fails closed — `verdict: error`,
`check_status: 5`, no goal results, no check executed. The check runs with
the snapshot as its working directory and `{project}` names the snapshot, so
a mid-check edit of the live project cannot appear under an old revision. A
check output is accepted only when it decodes as a result document whose
`revision` equals the run's: wrong-revision and undecodable outputs are
rejected with distinct diagnostics *before* any per-goal `run_result` is
emitted, and their completions carry an empty goal set.

**Affected goals.** A result document may declare `affected` (goal ids) and
`chains` (explained dependency paths); the completion carries them only when
the same document is bound to the run's revision. The
[invalidation contract](invalidate.md) is the intended source: a check that
runs `vialcheck cache status` reports the `invalidated` and `unknown` rows —
never every reported goal, and never merely retained cache rows — as the
affected evidence, with the explained chains, while goals the cache still
serves keep their proved verdict.

## Run

```sh
bash tests/acceptance/watch/verify.sh OUT
```

The entry point builds the CLI from the clean checkout and drives these
controls from `tests/fixtures/watch` (plus the public
`tests/fixtures/invalidate` diamond): a rapid A/B/C burst that must coalesce
into one run bound to C's content revision; a slow stale completion where B's
1.5 s check is superseded by C and then D while it runs (the queued run is
skipped, the late completion arrives `current: false`, the final current
verdict is D's); and a syntax error followed by a correction that recovers
with a fresh run; a frozen-inputs control that edits the live project to C
while B's slow check executes and requires the run to keep reporting B's
goal states from its snapshot; rejection controls whose checks emit a
wrong-revision document and a non-document output — both must fail with
distinct diagnostics and no per-goal results; and the invalidation control,
which publishes the diamond's five proofs, applies the indirect premise edit
inside watch and requires the completion to carry exactly the four diamond
goals as `affected` (never the disjoint goal, never every reported goal,
never retained rows) with both explained branches to the edited premise, the
affected goals open, and the disjoint goal proved only through its served
receipt — the check replays every served goal against a byte-identical
non-executable copy of the Lean binary, so a row that cannot actually serve
fails instead of asserting proof. It replays the last current completion
against a standalone one-shot run on the frozen inputs — revision, per-goal
statuses and, for the invalidation scenario, the affected set and chains
must match exactly (the external reader reconstruction) — recomputes the
content revision independently, checks the event stream is strictly ordered
and shape-stable across a replay, and verifies the usage contract with its
distinct exit-2 diagnostics. It returns zero only when every expected
result, including each negative control, matches, and writes
`OUT/events-*.jsonl`, `OUT/runs.jsonl` and `OUT/audit.txt`. Prerequisites:
blood, wasm-tools, Lean 4 (`LEAN`, default `lean`; the pinned tool is 4.36.0)
for the invalidation control, python3.

## Limits

- The watcher executes one check at a time; superseded checks run to
  completion (bounded by `--check-timeout-ms`) and are suppressed at the
  result level, not cancelled. Run IDs never repeat within a watch.
- Edits are observed by polling content digests, not filesystem events; the
  observation latency is bounded by `--poll-ms`. A watched input that is
  momentarily absent digests as `absent`, which is itself a change.
- The frozen snapshot copies regular files and directories; symbolic links
  and other entry kinds are skipped, and the snapshot is deleted when the
  run completes. A project whose check depends on materialized links must
  stage them itself. A snapshot allocated inside the watched project (for
  example a `TMPDIR` below it) is refused before any copying and fails
  closed.
- Affected evidence is data declared by the check: watch carries it only when
  the declaring document is bound to the run's revision. Whether it derives
  from [the invalidation contract](invalidate.md) (`cache status` rows with
  status `invalidated` or `unknown`) is the check's responsibility; watch
  never derives affectedness itself.
- `vialcheck watch` itself never fails a build: verdicts belong to the check
  and to the policy decisions that consume them.
