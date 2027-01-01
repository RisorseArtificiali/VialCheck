# Dogfooding policy and certification safety

VialCheck checks its own policy and certification machinery before release:
the #47 decision table is modeled in Lean, the model's safety theorems are
kernel-checked, and the model is bound to the actual engine bytes by full
grid enumeration. This is dogfood: the safety argument is exactly the kind
VialCheck asks its users to make.

## What is checked

- **The model** (`lean/Dogfood/Policy.lean`) mirrors
  `src/policy/evaluate.blood` branch for branch: the same observation
  domains, the same blocking conditions, the same per-policy verdict and
  certification rules, the same cause order.
- **Safety theorems, kernel-checked over every observation** — not sample
  rows:
  - `no_full_certification_when_obstructed` — a refutation, a missing or
    kernel-rejected proof, or a provisional specification blocks full
    certification under every policy (2.7-01);
  - `development_preserves_unresolved` — a permissive policy never closes
    an open goal: with an unresolved or timed-out WASM goal the
    certification is never complete, and exactly incomplete when nothing
    else obstructs (2.7-02);
  - `mutated_promotion_detected` — a decision-mutant that promotes an open
    goal into the release-pass set is refuted (2.7-02 control);
  - `runtime_mismatch_never_passes` — an artifact-identity mismatch fails
    every policy (2.7-01 identity control);
  - `invalid_cache_cannot_promote` (`lean/Dogfood/Certification.lean`) — an
    observation that is not exactly `proved` can never reach a complete
    release certification: the model side of the invalid-cache concern;
  - `residual_trust_names_the_limit` — the audit names its own residual
    circular trust assumptions (2.7-03).
- **The binding to the engine** (`tests/dogfood/verify.sh`): the engine is
  compiled from the tree (source and runner digests recorded in the audit),
  the full observation grid — every proof-state combination × runtime ×
  approval × contract × coverage × policy — is decided by BOTH the engine
  and the Lean model, and all verdicts and certifications must agree.
- **Engine controls**:
  - a corrupted cache entry is re-checked, never reused — proven by
    corrupting the entry and pointing `--lean` at a non-executable copy: a
    stale hit would succeed, the re-check cannot start;
  - unresolved-goal, provisional-specification, rejected-proof and
    artifact-identity observations run through the real `policy decide`
    with the documented verdicts, certifications, exit statuses and causes.

## Run

```sh
bash tests/acceptance/dogfood/verify.sh
```

Prerequisites: blood on PATH with `BLOOD_STD_STORE`, Lean 4 (`LEAN`, default
`lean`), python3, `wasm-tools` and `wasmtime` (`WASMTIME`), plus the capture
toolchain for the bundle replay leg (`CAPTURE_COMPILER`, `CAPTURE_CLANG`,
`CAPTURE_STD_STORE`, `CAPTURE_COMPILER_SHA256`).

## The real bundle replay leg (merged #49)

`tests/dogfood/bundle-replay.sh` exercises the actual merged bundle
machinery: one bundle per target is created from a real captured BIR debit
and a compiled WASM rollback module, both are re-verified by `bundle check`
and replayed by the reconstructed recipient checker (kernel-accepted per
target, own theorem per target), the runtime outputs are MEASURED against
the model, owner approval is obtained from `spec check-approval` against a
fixture owner record, and the decision runs through the normal compiled
`vialcheck policy decide`. Two evidence-to-decision controls run through
real input paths, each derived from its OWN compared evidence so neither
can pass because of the other: the invalid-cache control — a corrupted
obligation whose re-check cannot start — is asserted by its real
`infrastructure_error` receipt, decoded, and derives a `missing` BIR
proof observation reaching fail/blocked; the changed-artifact control is
derived from different evidence — the valid INDEPENDENT BIR kernel replay
(`proved`, not the corrupted cache), the refused WASM artifact (the
substituted bytes carry no proof evidence, so the replayed proved result
is NOT reused for different bytes: `missing`), and coverage taken from
the refused check — so its blocked decision names runtime-mismatch,
wasm-goal:missing and coverage-unavailable and never bir-proof:missing.
The
finite grid itself runs through the compiled CLI entry point with the
CLI binary, engine source, runner, MODEL SOURCE and Lean checker (source
+ compiled executable) digests, architecture and tool versions recorded
in `binding.json`. Lean
claims (the theorems), compiled observations (the grid, the replays, the
measured runtimes) and the unverified engine-to-model correspondence (the
trusted bridge) are recorded as three distinct kinds of statement.

## The real #48 baseline leg (merged)

`tests/dogfood/baseline-leg.sh` carries REAL baseline outcomes with exact
identities: a baseline is captured through `vialcheck baseline capture`
from a snapshot derived from the bundle evidence of the replay leg (the
actual artifact digests, the replay-derived proof states, the approved
owner-record assumption), and three runs go through `vialcheck baseline
compare` — the unchanged run (clean, exit 0), a newly open WASM proof
(blocked, the cause names the property and target) and a changed artifact
digest taken from the identity control's substituted module (blocked, the
cause names the old→new digests even though the goal stays proved). The
captured baseline identity and the exact evidence identities are recorded
in `baseline-identity.json`: both artifact digests, the specification and
assumption digests bound by the approved owner record, each bundle's
kernel-checked proof-receipt member, and the approval receipt itself. No
proof result is inferred from retained rows: a target not observed in the
replays is simply not claimed in the snapshot.

## Residual circular trust assumptions

The audit names them; they are the limits of this dogfood argument:

1. the Lean kernel and toolchain that check the theorems;
2. the Blood compiler and standard library that compile the engine;
3. grid agreement is evidence, not proof — a complete formal equivalence
   between the Blood engine and the model is not claimed;
4. the observation derivers (runtime measurement, replays, approval checks,
   cache validity): the table decides correctly only if what it is fed is
   honest;
5. the #48 baseline outcomes are carried above as compiled facts; what
   remains trusted is that the snapshot fed to the comparator honestly
   represents the run — the comparator itself is a pure function of the
   two documents.

## Limits

- The model covers the six observation dimensions of decision version 1;
  new dimensions require extending the model and the grid.
- The certification values describe this table only; packaging and
  distribution consume the decision and stay separate.
- Dogfood certifies nothing about VialCheck itself; it is the release gate's
  own safety argument, held to VialCheck's standard of evidence.
