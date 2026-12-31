# Independent verification of a proof bundle

You received a VialCheck proof bundle (a `bundle.json` manifest and a
`members/` directory). This guide verifies it without trusting the producer:
you rebuild the checker from the sources documented here, obtain the tools
yourself and replay the kernel. No step uses the producer's binaries, and no
step produces or requires a policy decision — the bundle records evidence
with reserved attestation and policy fields that must be empty.

## What you need

- The bundle directory (`bundle.json` + `members/`).
- Any SHA-256 tool and a JSON parser (python 3 is enough).
- The Lean toolchain identified in the manifest's `external_tools` —
  obtained independently (the pinned release), never from the producer.

## Procedure

1. **Reject reserved fields that are filled.** Read `bundle.json`: it must
   be version 1 with interface `vialcheck.bundle.v1`, `attestations` must
   be `[]` and `policy_input` must be `""`. A bundle that carries a
   signature or a decision is not evidence anymore.

2. **Re-hash every member.** For each entry in `members`, compute the
   SHA-256 of `members/<stored>` and compare with the recorded `sha256`.
   Every stored path must match `members/[A-Za-z0-9._-]+`. One mismatch —
   the bundle is not the produced one; stop and name the member.

3. **Re-derive the trust bindings from the bundled graph.** Parse the
   `trust-graph` member. Find the root for the manifest's `property_id` and
   `target`; its `artifact_sha256` must equal the manifest's
   `root_artifact_sha256` and the root-artifact member's digest. For every
   node the graph selects (follow `depends_on` from the root), the node's
   `evidence_sha256` must equal the digest of the member bound to that node.

4. **Replay the kernel.** Take the `specification` member and the kernel
   replay source (the `check`-kind node's member, usually `Proof.lean`),
   and the proof receipt (the `proof-receipt` member). With your Lean:
   - the receipt must state `status: "proved"` with `goal.target_digest`
     equal to the root artifact digest and `specification_sha256` equal to
     the specification member's digest;
   - compile the specification and the proof source and check that the
     receipt's proof symbol proves the receipt's statement;
   - the axiom audit must only contain the standard Lean axioms
     (`propext`, `Classical.choice`, `Quot.sound`).

5. **Reproduce the target decisions — one per target.** Expect one bundle
   per target (`bir` and `wasm`), each replaying its own expected theorem;
   both must trace to the same specification and assumptions digests.
   Derive the six observations from evidence: measure the runtime outputs
   against the model, take the proof states from the kernel replays
   (rejected → rejected proof, no evidence for a required target →
   missing), obtain specification approval from `vialcheck spec
   check-approval` against the owner record (a missing owner or a drifted
   record stays provisional), derive coverage from the checked required
   roots (unknown when a root is absent), and read the contract status from
   the graph. Hand the observations to the policy CLI **outside the
   bundle** — the reserved `policy_input` stays empty; the decisions are
   yours, made from evidence.

6. **Mutation guarantees you can rely on.** A different valid artifact
   breaks step 2 (digest mismatch, member named). A removed proof breaks
   step 2 or 3 (member missing, node unbound). A weaker or kernel-rejected
   theorem passes the digest checks and is caught only by step 4 — always
   run the replay. A target with no verified proof evidence contributes a
   missing proof, and a kernel rejection contributes `rejected_proof` for
   that target. Without a matching owner record, the specification stays
   provisional even when its bytes are bound. Each case blocks certification.

## Reference

`tests/acceptance/bundle/verify.sh` in the VialCheck checkout executes this
procedure end to end, including the three mutation controls, and
[docs/reference/bundle.md](../reference/bundle.md) documents the producer
side.
