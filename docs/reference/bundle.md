# Minimal proof bundles

`vialcheck bundle create PROJECT GRAPH PROPERTY TARGET OUT` packages one
property's evidence into an exact-byte bundle: the
[trust graph](trust.md) itself, the root artifact, every selected node's
evidence file (specification, proof receipts, kernel-replay sources, tool
records) and the identified external tools, each bound by SHA-256. The
manifest follows [proof-bundle-v1.json](../../schemas/proof-bundle-v1.json).

```sh
vialcheck bundle create ./project trust.json ledger-transitions wasm ./bundle-wasm
vialcheck bundle create ./project trust.json ledger-transitions bir ./bundle-bir
vialcheck bundle check ./bundle-wasm
vialcheck bundle check ./bundle-bir
```

`bundle check` re-verifies the binding from the bundle alone: every stored
member matches its recorded digest, the bundled trust graph still satisfies
the version 1 interface, the root and every node's evidence bind to members,
and each proof receipt is still a checked receipt for the bundled property,
artifact and specification. The producer-side project is only consulted to
record whether the source files still agree (`source_ok`); the recipient
does not need it.

## Reserved fields

- `attestations` — always `[]` from this tool. Signing is a separate step
  by an authority this tool does not hold.
- `policy_input` — always `""`. The bundle records evidence, not a decision:
  the policy evaluator (issue 47) consumes observations, and a policy cannot
  promote a missing proof. Nothing in the bundle claims certification.

## External tools

The producer identifies external tools in `PROJECT/bundle-tools.json`
(`{"tools": [{"name": ..., "path": ..., "note": ...}]}`). Their digests are
recorded in the manifest; their bytes are never copied. The note states how
the recipient obtains the tool independently (for example the pinned Lean
release).

## Recipient verification

The recipient does not trust the producer's binaries. The independent
procedure — rebuild the checker from these documented sources, re-hash the
members, re-derive the trust bindings, replay the kernel with an
independently obtained Lean, then hand the observations to the policy CLI
out of band — is documented in
[independent-verification.md](../user-guide/independent-verification.md),
and `tests/acceptance/bundle/verify.sh` executes exactly that procedure for
BOTH targets plus the mutation controls.

## Both target decisions

One bundle is produced **per target** (`bir` and `wasm`): each carries its own
artifact, receipts and graph slice, both trace to the same approved
specification and assumptions digests. The recipient replays each bundle and
feeds the replayed observations to the policy CLI **outside the bundle** —
the reserved `policy_input` field stays empty, and the two decisions (one per
target) are reproduced from evidence alone. The acceptance check exercises
exactly this: capture the BIR artifact with the paired toolchain, build both
bundles, replay both, and decide both with `vialcheck policy decide` — plus
the negative observation controls: a target whose bundle cannot be verified
(rejected proof) and a target with no bound specification both block under
every policy.

## Limits

- One property and target per bundle; a release packages one bundle per
  certified claim and one per target, decided separately.
- `bundle check` verifies bytes and receipt structure; the semantic step —
  that the bundled proof sources prove the bundled specification — belongs
  to the independent kernel replay, which the recipient runs.
- A different valid artifact, a removed proof member and a kernel-rejected
  theorem each prevent certification (the acceptance check exercises all
  three); the theorem leg is caught by the replay, not by digest binding
  alone.
- No attestation and no policy decision is produced here.
