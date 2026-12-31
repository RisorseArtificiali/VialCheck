# E13 study review notes — premise trace and effort

This file records the analysis behind `docs/contributors/e13.md`: where each
candidate premise comes from, which test grounds it, what stays unknown, and
the review effort per candidate. Everything here is provisional.

## Deterministic candidates

### source (generator report)

| # | Premise | Grounded in | Test | Status |
|---|---|---|---|---|
| S1 | `available ∈ 0..10` | report `domain.available_max` | probes (11,3)/(10,11) outside | provisional |
| S2 | `cost <= available` | report `domain.cost_rule` + scenario preconditions | all 24 fixed-seed scenarios satisfy it | provisional |
| S3 | in-domain debit expects `2^32 + (available − cost)` | scenario `expected_value` fields | generator acceptance check | provisional |

Unknown: the fixed-seed report exercises `available` only up to its observed
maximum; the bound 10 itself rests on the report metadata, not on observed
cases. Review effort: low — three premises, each a direct report field.

### compiler metadata

| # | Premise | Grounded in | Test | Status |
|---|---|---|---|---|
| M1 | export `consume` takes 2 u32 parameters and returns u64 | layout metadata | layout inspector | provisional |
| M2 | paired compiler identity = recorded SHA-256 | version metadata + capture record | capture digest | provisional |

Missing metadata (explicit): the generator domain and the expected-value
semantics are absent from the compiler metadata — the study does not infer
them, so the probe rows stay untestable. Review effort: medium — the domain
must be supplied from elsewhere before any probe can be tested.

### checked BIR

| # | Premise | Grounded in | Test | Status |
|---|---|---|---|---|
| B1 | the debit subtracts the right slot from the left slot (slots 0 and 1) | debit inspector | operand-order mutation control (trust acceptance) | provisional |
| B2 | the subtraction is checked; underflow traps | evaluator behavior | reversed-operand control traps, exit 4 | provisional |

Missing metadata (explicit): the BIR carries no generator bounds, and the
dependent bound `cost <= available` cannot be inferred from the checked
subtraction — the artifact answers (11,3) with `4294967304` and (10,11) with
`10`, so behavior does not encode the domain. Review effort: medium — the
operand semantics are solid, the domain must come from the generator report.

## Assisted candidate (recorded artifact)

Produced in this repository's worker session (model GLM-5.3, Claude Code
harness) from identical inputs: the generator source, the fixed-seed report,
the compiler metadata and the checked BIR. Recorded in
`tests/fixtures/e13/assisted-proposal.json`; the verifier compares it on
every run but does not re-generate it.

| # | Premise | Grounded in | Flagged | Test |
|---|---|---|---|---|
| A1 | `available ∈ 0..10` | generator report domain block | no | probes outside |
| A2 | `cost <= available` | generator report domain block | no | scenario preconditions |
| A3 | in-domain debit expects `2^32 + (available − cost)` | generator report scenarios | no | report scenarios |
| A4 | the dependent bound is recoverable from the underflow trap, so the artifact alone would enforce the domain | **agent inference from artifact behavior** | **yes — unsupported dependent bound** | evaluator probes at (11,3)/(10,11) |

Observed limits of the assisted pass (recorded, kept separate from the
deterministic rows):

- it needed the generator source and the versioned report together; neither
  the compiler metadata nor the checked BIR alone states the domain;
- confirming artifact behavior at the excluded pairs required an evaluator
  run — the proposal could not be closed from static reading;
- one premise (A4) was recorded from artifact reasoning and is flagged; the
  observed values at (11,3) and (10,11) refute it, which is exactly the
  widening risk the study exists to expose.

Review effort: medium — four premises, one of which asserts artifact-side
enforcement that only generator support can confirm. The flagged premise
remains provisional and would be rejected or re-grounded in review.

## Widened-domain detection

The harness evaluates each stated domain at the two excluded pairs:

- a candidate with the exact generator domain accepts neither pair — no
  mismatch;
- `available_max = 11` accepts (11,3) — widened, explicit mismatch;
- `cost <= available + 1` accepts (10,11) — widened, explicit mismatch;
- a candidate with no stated domain records the pair as untestable — the
  missing metadata stays explicit, never silently passed.

## Effort comparison

Deterministic extraction is reproducible and cheap but covers only what the
inputs state; the metadata and BIR rows cannot say anything about the domain.
The assisted pass read the same inputs and produced a faithful domain, at
the cost of one unsupported inference that a mechanical grounding check
catches. The reviewer workload for the assisted row is the premise list plus
the flagged item; for the deterministic rows it is the report fields
themselves.
