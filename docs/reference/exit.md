# Phase 2 exit audit

`tools/qualification/exit-check.py` validates an exit evidence index
against the approved criteria index and emits the readiness report. It is
reusable: the same validator serves the synthetic structural checkpoint
and the final audit (the real criteria map, receipts and candidate
identity).

## Inputs

- **Criteria index** — one entry per approved criterion: `id`, `milestone`,
  `section`, `kind` (`feature` or `study`), `statement`, plus the issue
  links, with declared `criteria_count` / `milestones_count` /
  `studies_count` totals that must match the carried rows, and — for the
  authoritative form — an `investigations` list naming the fourteen
  unique investigations and the study criteria each covers. The approved
  Phase 2 map — 174 criteria, eight milestones, fourteen studies — is
  carried as a byte-identical, digest-pinned public copy at
  `docs/qualification/approved-criteria-catalogue.json` (see
  `docs/qualification/phase-2-exit.md`); the public fixture
  `tests/fixtures/exit/synthetic-criteria.json` mirrors the schema and is
  explicitly synthetic.
- **Evidence index** — one entry per criterion ID: for a `feature`, the
  mandatory receipt fields `issue`, `tested_sha`, `command` plus a
  **validated receipt reference**: `receipt` (a path relative to the
  evidence index), `receipt_sha256` and `receipt_kind`
  (`feature-receipt`); for a `study`, `issue`, `outcome` (one of
  `supported`, `supported-with-gaps`, `blocked`) and a validated `report`
  reference with `report_sha256` / `report_kind` (`study-report`). The
  index also records the exact `release_candidate` (`commit`, `tag`,
  `inventory_sha256` — or an explicit `pending_reason`), the separate
  `owner_authorization` (`approved`, `decision_ref`, and the SAME
  `commit`/`tag`/`inventory_sha256` it authorizes), and
  `owner_deferred` follow-up records (each with `issue`, `scope`,
  `link`).

## Procedure

```sh
python3 tools/qualification/exit-check.py \
    --criteria CRITERIA.json --evidence EVIDENCE.json \
    --expect-commit SHA --expect-tag TAG --expect-inventory DIGEST \
    --out report.json
```

The expected commit, tag and inventory digest come from the release
candidate under audit, not from the evidence: the recorded identity must
match them exactly, and the owner authorization must be bound to that same
identity. The inventory digest is the SHA-256 of the freshly produced
top-level distribution `inventory.json` — it binds the whole artifact set
and, transitively, the separately recorded native dependency/license
inventory hash; the tag is the exact rehearsal version, recorded as the
intended local tag (never created or published by the audit). The candidate comparison covers exactly those three fields;
the catalogue digest never participates in it. `--expect-catalogue-digest`
pins the authoritative criteria catalogue: a NON-SYNTHETIC index can
reach `ready` only when the criteria
file's own SHA-256 equals that pin AND it carries exactly the approved
shape — 174 criterion IDs and kinds, eight milestones, fourteen unique
investigations (each study criterion in exactly one, no feature inside
any) — so counts of a submitter-provided subset are insufficient.

Exit codes: `0` only when every receipt validates, the identity matches
the expected candidate exactly, the owner authorization is bound to it,
no owner-deferred follow-up is open and the index is NOT synthetic
(`ready`); `1` when the result is `blocked` (findings) or `pending`
(identity, authorization or deferred items outstanding) — the expected
state before final integration; `2` for usage or input errors, each with a
distinct diagnostic (unreadable file, invalid JSON, duplicate criterion ID
or inconsistent declared counts in the criteria index, unknown kind).

## What blocks readiness, and how (2.7-11)

- `missing mandatory receipt: <id>: <field> is empty` / `... : no evidence
  entry`; `missing study record: <id>: ...` for absent or incomplete
  studies (unknown outcome values are rejected).
- `receipt file missing: <id>: <path>` — the referenced file does not
  exist or cannot be read.
- `receipt digest mismatch: <id>: <path>` — the file's SHA-256 differs
  from the recorded one: the receipt is validated for real file identity.
- `receipt kind mismatch: <id>: expected feature-receipt, got ...` — the
  declared evidence kind must match the criterion kind.
- `out-of-scope receipt path: <id>: <path>` — absolute paths or `..`
  escape the evidence scope.
- `receipt content unreadable: <id>` / `receipt content mismatch: <id>:
  ...` — the file's OWN content must bind to the row's criterion ID,
  tested revision (or study outcome) and evidence kind; a matching digest
  on a relabeled file is not enough.
- `synthetic receipt content in a non-synthetic index: <id>` — receipt
  bodies marked synthetic are rejected once the index claims to be real.
- `out-of-scope receipt path: <id>: <ref> (resolves outside the evidence
  root)` — receipt references are resolved: a symlink (or any path) whose
  regular resolved location leaves the evidence root is rejected before
  any content is read.
- `receipt result mismatch: <id>: feature receipt must record a pass with
  a successful check result` — naming the criterion and revision is not
  enough: the receipt body must actually say pass with a matching
  successful check result.
- `malformed investigation entry N: ...` — investigation entries that are
  not objects, lack a name or carry a non-list criteria field fail
  deterministically with their own diagnostics.
- `malformed owner-deferred record: expected a list` / `... entry N lacks
  issue, scope and link` — deferrals are validated in one pass; malformed
  entries are specific errors and never silently dropped or re-inspected.
- `authoritative catalogue required for readiness: ...` — a non-synthetic
  index that is not the pinned 174/8/14 catalogue cannot be ready.
- `duplicate criterion id in evidence: <id> (N entries)`.
- `study substituted for required feature: <id>` — a study report can
  never satisfy a feature criterion.
- `unknown criterion id: <id>`.
- `release candidate mismatch: <field> (expected X, recorded Y)` — the
  recorded identity is compared against the exact expected candidate.
- `owner authorization is bound to a different candidate: <field>` — a
  stale approval for an older candidate is an OWNER-side defect: it
  blocks publication (`status: "blocked"`, `publish: false`) while
  `technical_readiness` stays `complete`, is reported as `stale` in the
  `owner_authorization` field, and is carried as an outstanding
  condition rather than a technical cause.
- Every invalid copy reports `status: "blocked"` with `publish: false`.

## Readiness is non-qualifying (2.7-12)

The report separates `technical_readiness` from `owner_authorization`
(`not-recorded`, `recorded`, or `stale`): a technically complete index
with a stale authorization reports `technical_readiness: "complete"`
together with `status: "blocked"` and `publish: false` — the technical
side is done, publication is not authorized,
records the exact release candidate, and lists `outstanding` decisions
including every owner-deferred follow-up (`owner-deferred: #109 ...`),
which is evidence distinct from a pass and keeps qualification pending. A
synthetic or incomplete index adds
`synthetic index: unconditional readiness is disabled by construction`
and can never reach `ready`. `publish` is always `false` — publication
stays gated on the owner's separate action. Open follow-ups at the time of
writing: #109 reference-host performance measurements, #110 actual blind
agent executions, #113 Apple Silicon onboarding qualification, and the
#70 final PR-check gate; final qualification additionally waits on #57.

## Final assembly

The index is completed at final integration under coordination: the
reviewed receipts for the remaining criteria are bound with their
digests, the designated candidate identity (exactly the three fields)
is recorded, and the acceptance verifier's pinned carried/uncovered
constants are updated to the resulting counts. The publication
authorization stays honestly NOT-RECORDED — the owner authorized Phase 2
merge work only — and its absence is asserted distinctly; the
recorded/stale semantics remain exercised only by the synthetic
controls. The public tree deliberately carries
only this validator and its acceptance — the assembly helper and the
bulk stand-in rehearsal that exercise those mechanics stay in the
private coordination ledger.

## Acceptance

```sh
bash tests/acceptance/exit/verify.sh OUT
```

runs the validator over the synthetic fixtures: the complete baseline
(pending identity/authorization, owner-deferred follow-ups recorded), the
**synthetic-ready attempt** (complete, matching identity and
authorization, still synthetic → never ready), the **stale candidate
approval** control, the identity-mismatch control, the receipt-file
controls (tampered digest, missing file, wrong declared kind), the
criteria-counts input error, and the original reason-specific
missing-receipt, duplicate, substitution and unknown-ID controls — every
invalid copy blocks unconditional readiness. It then runs the **real
partial index** stage over `docs/qualification/`: the in-tree catalogue
must hash to the pinned digest, the real index must be `blocked` with
exactly the uncovered criteria as `no evidence entry` causes and zero
integrity causes, and removing a carried row, tampering with a real
receipt, substituting a study for a feature criterion or pinning a wrong
catalogue digest each adds its own specific cause. It exits zero only
when every control behaves exactly as expected.

## Limits

- The synthetic fixtures and their receipt files remain explicitly
  synthetic structural data; the real partial index under
  `docs/qualification/` is preparation only — the final criterion
  receipts and the release-candidate identity are pending (#57 and final
  integration). Nothing here qualifies the release, and the validator is
  never run against private coordination logs.
- The validator checks structure, coverage, receipt file identity and
  binding; it does not re-execute the recorded commands or re-verify the
  receipts' semantic contents — that remains the acceptance gates' work.
- `docs/qualification/phase-2-exit.md`, `phase-2-evidence.json` and the
  pinned `approved-criteria-catalogue.json` carry the public-safe
  preparation state (audit semantics, sixteen validated receipts,
  distinctly-marked unresolved criteria and owner deferrals). Final
  integration completes the coverage, records the designated candidate
  identity and the owner authorization bound to it, and repeats the audit
  on the integrated revision.
