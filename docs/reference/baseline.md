# Immutable baseline regression comparison

The baseline comparison is the fourth independent output: the verification
result describes what happened, the policy decides whether the run is usable
for a profile, certification requires every required proof — and a configured
baseline blocks the run when a verification guarantee regressed. The
comparator is a pure function in `src/policy/baseline.blood` — no side
effects, deterministic over two documents — so later proofs can reason about
it directly. The versioned output contract is
[`schemas/baseline-v1.json`](../../schemas/baseline-v1.json).

## Model

A **snapshot** records, for one revision, the per-property guarantee state of
a run: for each property, one entry per *stable target identifier* (`target`,
e.g. `bir` or `wasm`, plus the artifact `target_digest`) with its proof
`status`, the trust `assumptions` with their approval state, and the observed
scenario `verdicts`. A **baseline** is a snapshot frozen by
`vialcheck baseline capture`: its `baseline_id` is the SHA-256 digest of its
own frozen content, so any later edit of historical evidence invalidates the
stored identity and is diagnosed as a tampered baseline. The run's snapshot
names the baseline it requests through `baseline_id`; the comparison is bound
to exactly that baseline.

Comparison rules — each named regression blocks (exit 1) and names the
affected property:

| Regression | Named cause | Blocks when |
| --- | --- | --- |
| Newly open proof | `lost-proof:PROPERTY:TARGET:STATUS` | the baseline goal was `proved`, the run's is not |
| Refuted open goal | `refuted:PROPERTY:TARGET` | the baseline goal was not proved and the run's is `refuted` |
| New unapproved assumption | `new-assumption:PROPERTY:ASSUMPTION` | the run carries an assumption the baseline did not, unapproved |
| Withdrawn approval | `assumption-unapproved:PROPERTY:ASSUMPTION` | an assumption approved in the baseline is unapproved in the run |
| Removed property | `removed-property:PROPERTY` | the baseline guaranteed a property the run no longer lists |
| Removed target | `removed-target:PROPERTY:TARGET` | a target kind the baseline covered is absent from the run |
| Changed target | `target-change:PROPERTY:TARGET:OLD->NEW` | the target digest changed, even when the goal stays proved |
| Behavioral regression | `behavior-regression:SCENARIO` | a scenario that matched the baseline diverged |
| Lost coverage | `coverage-unavailable:SCENARIO` | a matched scenario could not be observed |
| Removed coverage | `coverage-removed:SCENARIO` | a baseline scenario is absent from the run |

Improvements are named and never block: `proved:…`, `added-property:…`,
`added-target:…`, `assumption-added:…` (approved), `assumption-approved:…`,
`assumption-removed:…`, `scenario-added:…`. A clean improvement retains the
baseline identity in its report and modifies no historical evidence:
comparison is read-only, and re-capturing is always an explicit step.

Diagnoses return exit 2 with a distinct verdict: `missing-baseline` (the
snapshot requests no baseline, or the baseline file is unreadable),
`unknown-baseline` (the provided baseline is not the requested one),
`tampered-baseline` (the stored identity does not match the frozen content),
`malformed-snapshot`, `malformed-baseline` and `usage-error`. A policy cannot
promote what the baseline blocks: the comparison verdict is an independent
input to the policy and certification decisions.

## Run

```sh
bash tests/acceptance/baseline/verify.sh OUT
```

The entry point builds the comparator and the wired CLI from the clean
checkout, captures the immutable baseline from
`tests/fixtures/baseline/base-snapshot.json` (two proved properties, one open
WASM goal, two matched scenarios) and compares every run fixture in the same
directory: a newly open proof, a new unapproved assumption, a removed
property, a changed target, a removed target, a withdrawn approval, a
behavioral regression and removed coverage — each must block with the named
cause and the affected property. It verifies the improvement-only run
(proves the open goal, adds a proved property, an approved assumption and a
matched scenario) passes clean with the baseline byte-identical before and
after, that an unrelated edit stays quiet, that both interfaces render the
same document, that repeated comparisons are byte-identical, that every
non-proved status on a proved baseline goal blocks, that target digest
changes block while proved, and that missing, unrequested, unknown, tampered
and malformed inputs produce their distinct exit-2 diagnoses. It returns zero
only when every expected result, including each negative control, matches,
and writes `OUT/comparisons.jsonl` and `OUT/audit.txt`.

```sh
vialcheck baseline capture run-snapshot.json > baseline.json
vialcheck baseline compare run-snapshot.json baseline.json
# {"schema_version":1,"verdict":"regression","baseline_id":"1e8a41c6…","regressions":["lost-proof:ledger.conservation:wasm:open"],…}
# exit 1
```

## End-to-end control: invalidation evidence feeds the baseline

The acceptance runs an end-to-end control that connects the live
verification flow to the baseline comparison. It assembles the diamond
fixture (issue 36) with its own synthetic fixture owner approval binding
the same property, `GoalSpec.lean` and the real assumption bytes (the
descriptor's `assumptions_sha256` is that digest), runs the proof checks
through the obligation cache, captures the baseline from those receipts,
edits the shared premise, and builds the post-edit run document from the
actual cache evidence:

- target digests are the artifact digest (`program.blood`), stable across
  a premise-only edit; receipts and goal fragments are never substituted;
- the stale snapshot is taken immediately from the same-identity
  non-executable tool probes: the affected rows cannot reproduce a proved
  receipt (they miss), the disjoint result is the actual served receipt
  (verified proved), and the honest run document marks the stale rows
  open;
- the comparator reports exactly the four lost-proof causes for the
  affected targets and never names the disjoint target;
- the approved assumptions come from the checked approval receipt, whose
  `assumptions_sha256` pins the checked assumption bytes; no cache row
  carries approval data at all;
- a drifted or missing approval is rejected by the release-profile gate;
- after true recompute the restored comparison is clean (same artifact
  digests, every target proved again, `unchanged` covering all targets).

## Limits

- The comparator decides from the two documents only; it does not re-run
  checks, walk the trust graph or read evidence files. The snapshot producer
  (the verification layers of the run) is responsible for the truth of each
  recorded status, digest and approval.
- Snapshot documents are hand- or tool-authored JSON. The public integration
  control derives the diamond snapshot from checked proof receipts, live
  [cache invalidation](invalidate.md), and the bound fixture approval.
  Production snapshot producers must likewise record an invalidated proof
  as non-proved and a withdrawn approval as unapproved. Keep the property
  and target identifiers stable across runs.
- Scenarios are compared only where the baseline recorded a verdict; a newly
  added scenario that diverges is surfaced by the run itself, not by the
  baseline. Behavioral comparison policy stays with the comparison modules.
- The baseline identity is computed from the version-1 canonical JSON form;
  a future schema version must re-derive identities and must not silently
  accept baselines frozen under a different form.
