# Inspect the trust graph

Run `vialcheck trust PROJECT GRAPH PROPERTY TARGET` to see which evidence,
tools and assumptions apply to one property and artifact. Use a
[version 1 graph](../../schemas/trust-v1.json) with named roots and
dependency edges. Store the artifact and each evidence file inside the
project. Give their project-relative paths and exact SHA-256 digests.

The response contains the selected root, its direct dependencies and the
dependencies reached through other nodes. Each node keeps its evidence
status. The CLI checks the current artifact and the evidence files before
it emits a successful result. A proved node requires a Lean receipt for
the same property and artifact digest, and exactly one `specification`
node in the selected graph whose evidence digest equals the
`specification_sha256` recorded in the receipt: editing the specification
file after the proofs fails the check. The response derives its
`actual_axioms` from the receipt's audit.

The reference procedure previously trusted these two translations. The public fixture now checks each translation with a separate control.

- The BIR inspector identifies the left and right slots in the debit
  operation. An independent Lean computation gives the expected result
  for unequal operands. Reversing the operands changes the observed slots
  and produces a trap.
- The WASM decoder checks that tag 7 preserves the available value.
  Wasmtime checks that branch against the executable Lean model.
  Substituting the tag 4 reply path changes the observed result and fails
  the decoded branch check.

Decoder behavior outside the checked anchors, the memory model and the
indirect provider contract remain assumptions. The report lists each
manual correspondence between the reference model and an artifact.
Certification uses a separate policy step. The graph check binds digests
and receipt fields: a `checked` node is a digest-pinned claim the CLI
does not re-verify, and matching a receipt says the proof was kernel
checked against that specification, not that the specification is
approved.

Use the toolchain in the [Blood capture guide](capture.md) and build the
current paired compiler with its debit inspector. Set `CAPTURE_COMPILER`,
`CAPTURE_CLANG` and `CAPTURE_STD_STORE`. Put Lean, Wasmtime and WASM tooling
on PATH, and make `wasm-ld` visible to the capture clean environment as the
capture guide requires.

```sh
bash tests/trust/check.sh ./trust-evidence
vialcheck trust ./trust-evidence trust.json ledger-transitions bir
vialcheck trust ./trust-evidence trust.json ledger-transitions wasm
bash tests/acceptance/trust/verify.sh
```
