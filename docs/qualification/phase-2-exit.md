# Phase 2 exit audit — preparation state (issue #58)

This document is the audit clarification for the Phase 2 exit evidence
index. It records what the audit counts as evidence, what it deliberately
never counts, and the exact coverage of the assembly carried in the tree
at the time of writing. It is a **preparation** record: the final
candidate is not designated (#57 pending), the owner has not authorized
publication, and nothing here claims readiness.

## Authoritative inputs

- **Approved criteria catalogue** —
  `docs/qualification/approved-criteria-catalogue.json`, a byte-identical
  copy of the approved Phase 2 map, pinned by SHA-256
  `dc848e5af84c242bea886c1e3ce4f3ea5ce281fccd291563d51dfb8b003f51b7`.
  It carries **174 criteria** (132 `feature` + 42 `study`) across **eight
  milestones** and **14 unique investigations**, and records its own
  provenance (`approved_source`): derived from the tracked approved PRD at
  `maeste/VialCheck` commit `c7ff02d5885d485ff935d9c8238da9055ce03302`,
  path `docs/prd/2026-12-30-phase-2-vialcheck.md`, source SHA-256
  `155cf0fb1213fee8e3a4390d7c824666df6f775b22f822613003b7e42013373a`
  (verified against that commit). A non-synthetic index can reach `ready`
  only when the criteria file presented to the validator is exactly this
  pinned digest and this approved shape; counts of a submitter-provided
  subset are insufficient.
- **Evidence index** — `docs/qualification/phase-2-evidence.json` with the
  receipt files under `docs/qualification/receipts/`. The index binds
  itself to the catalogue copy by path and pinned digest. It is real
  (not synthetic): every carried receipt is a genuine, digest-verified
  record of a public command run at an exact tested commit.

## Audit semantics (what counts, and what never does)

The validator (`tools/qualification/exit-check.py`, interface and
diagnostics in `docs/reference/exit.md`) reconciles every approved
criterion ID against the evidence index exactly once:

- A **feature** criterion is satisfied only by a *mandatory receipt*: a
  real file inside the evidence scope whose SHA-256 matches the recorded
  digest, whose own content binds to the same criterion ID, tested
  revision and evidence kind, and which records an actual pass
  (`status: "pass"`) with a successful check result (`check_exit: 0`) of a
  public command at that exact `tested_sha`.
- A **study** criterion is satisfied only by a *study record* with an
  outcome (`supported`, `supported-with-gaps` or `blocked`) and a
  validated report file under the same digest/content-binding rules.
- **Study outcomes are findings, not production requirements.** A study
  that reports `supported-with-gaps` or `blocked` is recorded as exactly
  that; it can never be relabeled to satisfy a feature criterion
  (`study substituted for required feature`), and a feature receipt can
  never stand in for a study record.

The audit **never** counts any of the following as coverage:

- **Issue or PR closure** — a closed issue says nothing about a criterion;
  only the receipt does. No criterion in this index is inferred from
  closure.
- **Private coordination state** — mapping worksheets, gate logs, pane or
  host paths are inputs to the assembly process only; none is copied into
  the index or the receipts. Receipt bodies carry public-safe metadata
  only.
- **Deferrals and unresolved markers** — `owner_deferred` entries
  (#109, #110, #113, #70) and the eight `unresolved_criteria` entries are
  evidence *distinct from a pass*; every one of them still appears as a
  missing-receipt cause and keeps readiness gated.
- **Synthetic content** — receipt bodies marked synthetic are rejected in
  a non-synthetic index, and an explicitly synthetic or incomplete index
  can never report unconditional readiness.

Readiness semantics: `blocked` (integrity/coverage causes, or a stale
owner authorization — an owner-side defect that blocks publication while
`technical_readiness` stays `complete`), `pending` (causes clean but
identity, authorization or deferrals outstanding) and `ready` (all of
the above resolved, non-synthetic, against the pinned authoritative
catalogue). `publish` is always `false`; publication stays
gated on the owner's separate decision. Technical readiness and owner
authorization are reported as separate fields and never collapsed
(criterion 2.7-12).

## Current assembly (preparation while #57 is pending)

**167 criteria carry validated receipts** (125 feature, 42 study), each
bound to an evidence basis that PROVABLY EXECUTED the named criterion
gate; all are inspectable and none is inferred from issue closure:

1. **Preserved acceptance evidence at the exact SHA** (60 criteria; #25,
   #26, #27, #29–#36, #40, #42, #44–#50) — the
   coordinator-preserved acceptance gate records name the exact tested
   commit, the public verifier command and the PASS verdict; the
   receipts carry that public-safe metadata; the #53 release-rehearsal
   receipts carry that public-safe metadata; the #40 E12 study receipts
   (2.4-16..18) bind the reviewed coordinator handoff for PR #119
   (merged `bc1b300`, tree identical to the tested tree `f49325cb`):
   matched-input measurement at `222dc92`, final acceptance at
   `4965f89`, all fourteen hashed provenance sources digest-verified,
   outcome `supported` with the host/qualification boundary stated. Study outcomes
   (`supported`) are read from the acceptance verdicts; each study
   receipt's scope note records the study's own honest limits (e.g. the
   E9 capture gap, the E13 packaging-gap blocker, the E10 WASM
   obstacle).
2. **Green hosted CI on the exact merged head** (54 criteria; #10–#24,
   #28, #41, #43) — for issues merged after CI existed, the receipts
   cite the successful hosted `PR` workflow run on the exact PR head
   that merged, plus the tracked acceptance verifier that PR carries.
   Issue #14's final head additionally records that only the Linux
   check job passed while the macOS arm64 matrix leg was cancelled
   (Apple qualification is owner-tracked in #70/#113). These receipts
   are PR-level checks of the merged source, not per-criterion local
   reruns; a per-criterion rerun can be added at final integration.
3. **Tracked study reports at merged commits** (18 criteria; #2–#7,
   studies E1–E6) — the early investigations predate CI; the receipts
   cite the tracked `docs/contributors/eN.md` report at the merged
   commit as a public git object and record the outcome read from it,
   with the report's recorded limits carried in the scope note (E1's
   explicitly-unresolved WASM layout, E6's pending macOS runtime
   qualification).
4. **Exact-SHA local reruns** (9 criteria; #1, #8, #9) — the early
   feature issues predate CI; their tracked verifiers were rerun in
   fresh extractions at the exact merge commits for this assembly
   (foundation `exit 0` in 3.1 s; ci `exit 0` in 0.9 s; capture
   `PASS capture acceptance, exit 0` in 68 s with the paired capture
   toolchain), plus the 16 receipts of the prior assembly (#37, #38,
   #39, #51, #52, #54) from independently reviewed acceptance runs.

**7 criteria remain explicitly unresolved** (still uncovered, never
counted as passes):

- `2.4-11` — measurement owner-deferred to #109 (quiet reference host);
  limits confirmed as thresholds, not results.
- `2.7-07/08/09` — await #57 complete user-journey reproduction
  (open); the final candidate receipt binds here.
- `2.7-10/11/12` — this audit's own criteria; final receipts are
  recorded at the #58 integration rerun on the integrated revision.

Owner-deferred follow-ups carried by the index (all distinct from
passes): #109 (reference-host performance measurements, criterion
2.4-11), #110 (actual blind agent executions), #113 (Apple Silicon
onboarding qualification, macOS leg of 2.6-13), and #70 (final native
release PR-check rehearsal, moved out of the Phase 2 milestone by the
owner; a final release PR gate).

## Coverage

`criteria_checked: 174`. **167** criteria carry validated receipts;
**7** are explicitly unresolved as above. The release-candidate
identity (commit, tag, license inventory digest) and the owner
authorization to publish are both pending and are reported as
`outstanding`, not assumed. Final integration must receipt the 7 open
criteria against the designated candidate, bind the identity and the
same-identity owner authorization, and rerun the audit on the
integrated revision.

## Reproduction

```sh
bash tests/acceptance/exit/verify.sh OUT
```

runs the synthetic structural controls of
`docs/reference/exit.md` and, in addition, the real-index stage over
`docs/qualification/`: the in-tree catalogue must hash to the pinned
digest; the index must carry exactly its pinned 167 receipt rows and
validate as `blocked` with exactly 7 `no evidence entry` causes and
**zero** integrity causes (every carried receipt validates); removing a
carried receipt row, tampering with a receipt file, substituting a study
for a feature criterion, or presenting a wrong catalogue digest each
adds its own specific cause and keeps the index blocked. The expected
state before final integration is exit 1 (`blocked`) with
`publish: false`.

## Final assembly procedure (staged, no observation filled)

The mechanics are staged and machine-checked in the coordination
ledger; every missing observation stays missing until its real handoff
arrives:

1. Bind the reviewed receipt for each remaining criterion: validate the
   body shape (feature: status pass with check_exit 0; study: a valid
   outcome), copy it beside the index, insert the digest-bound row and
   drop the unresolved entry. Already-covered criteria are refused, and
   a body marked synthetic can never complete the real index — the
   validator rejects synthetic content in a non-synthetic index.
2. Record the designated candidate: exactly the three identity fields,
   with their sourcing fixed by the identity contract — `commit` is the
   designated integrated candidate; `tag` is the exact rehearsal
   version from the actual release output, recorded as the INTENDED
   local tag only (no tag is created or published); `inventory_sha256`
   is the SHA-256 of the freshly produced top-level distribution
   `inventory.json`, binding the entire artifact set and transitively
   the separately recorded native dependency/license inventory hash.
   Re-designation is a deliberate manual edit, never an assembly step.
3. Leave the publication authorization honestly ABSENT unless the owner
   issues an explicit release approval outside this audit: the approved
   end state asserts `owner_authorization: not-recorded` with its
   distinct outstanding line (merge-only authorization; the release
   decision blocks on approval absent). Should a genuine approval ever
   be recorded, it must bind the SAME three fields — one bound to a
   different candidate is stale by construction and blocks publication
   while the technical side stays complete.
4. Update the two pinned constants in `tests/acceptance/exit/verify.sh`
   to the resulting carried/uncovered counts and adjust the status
   assertion to the expected final state.

One mechanical fact the staging surfaced: with the in-scope receipts
bound and the identity recorded, the uncovered out-of-scope 2.4-11, the
absent publication authorization and the four recorded owner deferrals
(#109, #110, #113, #70) each independently keep the report from `ready`
— the final audit therefore closes the in-scope issue while remaining
blocked by design, with the authorization honestly absent.

## Final audit assertions (staged)

The approved end state of this audit is pinned by staged assertions in
`tests/acceptance/exit/verify.sh`, inactive until final assembly is run
with `FINAL_AUDIT=1 FINAL_COMMIT=… FINAL_TAG=… FINAL_INVENTORY=…`:

- exactly ONE criterion remains uncovered — 2.4-11, the measurement
  criterion the owner moved out of scope to follow-up #109, carried
  with its reason referencing #109 and never receipted by the audit;
- every carried receipt still validates (zero integrity causes) against
  the pinned catalogue;
- the exact designated identity is recorded (commit, tag, inventory
  digest per the identity contract), and the publication authorization
  is honestly NOT-RECORDED, its absence asserted distinctly: the owner
  authorized Phase 2 merge work only and no separate release approval
  exists — the #53/#57 release decision itself deliberately blocks on
  `approval: absent`. The audit never manufactures an approval, and the
  recorded/stale semantics stay exercised only by the synthetic
  controls;
- the report is `blocked` BY DESIGN on the single uncovered criterion
  with `publish: false` — publication stays the owner's separate
  decision, and the #109 deferral stays outstanding;
- closing #109 (or any other owner decision changing the end state) is
  a deliberate re-parameterization of these assertions, never silent.

The staged block was validated on a private throwaway final-shape copy
(positive: all assertions hold and the final marker prints; negative:
on today's index it fails loudly with "exactly one criterion may remain
uncovered") and the default verifier behavior is unchanged.

## Non-claims

- No readiness, technical or otherwise, is claimed: the index is blocked
  on coverage and the candidate identity is not designated.
- Nothing is published and no publication is prepared; `publish` stays
  `false` by construction.
- This preparation does not close #58: final integration must record the
  designated candidate identity, the owner authorization bound to it, the
  receipts for the seven open criteria (#57 and this audit's own rerun), and must repeat the audit on the
  integrated revision.
