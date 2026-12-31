# Generate, shrink and save differential regressions

Build a candidate, then run the public check from the VialCheck checkout.

```sh
bash tests/acceptance/generate/verify.sh
```

Install Blood 0.0.26 (store vintage `#33f2e756`), put `blood` on `PATH`, and
set `BLOOD_STD_STORE` as for the [capture procedure](capture.md). Python 3
is required for the assertions. Wasmtime, wasm-tools and Java are not
needed: the differential regression of this check runs inside one Blood
program, not across the BIR, Wasmtime and Endive engines.

The check assembles a disposable stage from `frontends/blood/generate.blood`
and `frontends/blood/shrink.blood`, builds two executables and returns zero
only when every expected result, including each negative control, matches.
All artifacts live in one isolated temporary directory; the checkout is not
modified.

## The seeded boundary defect

The budget-debit toy fixture approves one semantics: a debit within the
balance removes the cost and reports the remainder tagged with `4294967296`;
a debit above the balance is refused. The candidate seeds one fault: an
exact-budget debit of a funded wallet (`cost == available > 0`) returns the
untouched balance, so the debit is lost. The fault is the constant
`SEEDED_EXACT_BUDGET_FAULT` in `frontends/blood/generate.blood`, shipped
seeded (`true`). The corrected build is the same source with that constant
flipped to `false`; the check verifies both stages differ by exactly that
line before building.

## Generate with a fixed seed

```sh
vialcheck-generate generate --seed 20261231 --cases 24 --out report.json
```

The generator reuses the Blood seeded test generator (`std.Tape`) through a
version 1 scenario interface. One tape drives every case, so the same seed
reproduces the same cases on every supported run, on either build. The
generation domain restricts `available` to 0 through 10 and draws `cost`
inside 0 through `available` with `std.Tape.uint_span`, so no generated
input can sit outside the dependent bound.

The report records the seed, the domain, the generator identity, one
scenario per case and the tape draws that produced them. The fragment below
is an excerpt of the first scenario of an actual invocation of the command
above (seed `20261231`, 24 cases); the full report holds all 24 scenarios in
`scenarios` and 48 draw values in `draws`:

```json
{
  "version": 1,
  "interface": "vialcheck.generate.scenarios",
  "seed": 20261231,
  "domain": {"available_max": 10, "cost_rule": "cost <= available"},
  "generator": {"name": "budget-debit", "version": 1},
  "scenarios": [
    {
      "version": 1,
      "id": "generate-budget-001",
      "preconditions": ["available <= 10", "cost <= available"],
      "initial_state": {"value": 3},
      "steps": [{"input": [0], "replies": []}],
      "expected_value": 4294967299
    }
  ],
  "draws": [3, 0, 0, 0]
}
```

Case ids are `generate-budget-001` and onward. `expected_value` is the
approved result, bound to the approved semantics at generation time. A
scenario is a single debit step: the initial state is `available`, the step
input is `cost`, and the fixture has no recorded effect replies.

## Check the suite against a build

```sh
vialcheck-generate check --report report.json
```

The command validates the report against the versioned interface, replays
every scenario in order against the build's observed semantics and stops at
the first divergence. Exit 0 means every case matched. Exit 1 reports the
first failing assertion as one JSON envelope on stdout, for example:

```json
{
  "ok": false,
  "command": "check",
  "status": "divergence",
  "fault_seeded": true,
  "detail": {
    "case_id": "generate-budget-005",
    "step": 1,
    "path": "/result/value",
    "expected": 4294967296,
    "observed": 4294967297,
    "message": ""
  }
}
```

On the original build the suite exposes the seeded defect: the first funded
exact-budget case diverges by exactly `available`. On the corrected build
the same report passes. Exit 2 marks invalid input, with a distinct
`status` for unsupported versions, foreign interfaces, inputs outside the
dependent bound and expectations that are not the approved result.

## Shrink under the original failure predicate

```sh
vialcheck-generate shrink --report report.json --out reduced.json
vialcheck-generate shrink --report report.json --case generate-budget-011 --out reduced.json
```

Without `--case` the first failing scenario is reduced. The shrinker
evaluates the original failure predicate over the whole domain on the
running build, then accepts only reductions that retain the divergence:
first a smaller funded wallet with the cost clamped to its dependent bound,
then a smaller cost against the same wallet. Candidates outside the
dependent generator bound are never admitted, so the reduced witness stays
in domain. For the seeded fault every funded exact-budget case reduces to
`available == 1, cost == 1`: the smallest funded wallet whose exact debit
is lost. With seed 20261231 and 24 cases, reducing
`generate-budget-011` (`available == 7, cost == 7`) records six accepted
reductions down to that witness.

The saved reduced case is a version 1 regression artifact. The file below is
the complete output of `vialcheck-generate shrink --report report.json --case
generate-budget-011 --out reduced.json` on the original build with seed
`20261231` and 24 cases — the six accepted reductions from
`available == 7` down to the `available == 1, cost == 1` witness, verbatim:

```json
{
  "version": 1,
  "interface": "vialcheck.generate.regression",
  "predicate": "budget-debit-divergence-v1",
  "origin_seed": 20261231,
  "domain": {"available_max": 10, "cost_rule": "cost <= available"},
  "case": {
    "version": 1,
    "id": "generate-budget-011-reduced",
    "preconditions": ["available <= 10", "cost <= available"],
    "initial_state": {"value": 1},
    "steps": [{"input": [1], "replies": []}],
    "expected_value": 4294967296
  },
  "shrunk_from": {"available": 7, "cost": 7},
  "reductions": [
    {"available": 6, "cost": 6},
    {"available": 5, "cost": 5},
    {"available": 4, "cost": 4},
    {"available": 3, "cost": 3},
    {"available": 2, "cost": 2},
    {"available": 1, "cost": 1}
  ],
  "draws": [1, 1]
}
```

The artifact names the failure predicate it was reduced under, the seed it
came from, the case it started from and every accepted reduction. The two
draws are the canonical tape encoding of the reduced case: replaying them
through `std.Tape.uint_span` derives exactly the recorded `available` and
`cost`.

## Replay the reduced case

```sh
vialcheck-generate replay --case reduced.json
```

Replay is a separate process reading only the saved file. It validates the
interface, the predicate and the domain, re-derives the case from the
recorded draws and refuses an artifact whose draws do not reproduce it:
the draws are replayed strictly, so a draw outside its span width — for
example the draws `[0, 5]` against the case `available == 0, cost == 0`,
whose second draw can only ever be recorded as `0` — is refused with the
`draw_replay_mismatch` diagnostic (exit 2) instead of clamping.
Exit 0 means the case passed on this build; exit 1 reports the divergence
with the same envelope shape as `check`. The reduced witness fails on the
original build and passes on the corrected build, so replay after restart
demonstrates the repair.

## Limits

- The regression domain is the budget-debit toy fixture: one scalar state,
  one debit step, no effect replies. Scenarios with recorded replies, multi
  step programs or other domains need the capture pipeline of the import
  and replay reference.
- The differential comparison is observed versus approved semantics inside
  one build. BIR, Wasmtime and Endive equivalence for imported scenarios is
  covered by [import.md](import.md).
- Seeds are bounded to `2^63 - 1` and case counts to 512 so usage errors
  stay distinct from evaluation results.
- The corrected build exists only inside the check's disposable stage; the
  committed tree ships the fault seeded, because the seeded defect is the
  regression target this capability exposes, shrinks and saves.
