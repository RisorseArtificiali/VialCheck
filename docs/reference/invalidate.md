# Transitive invalidation and reuse explanations

The obligation cache binds every cached proof to the digest of its
dependency closure: the goal's own fragment plus the fragments of every
goal it transitively depends on. Changing an indirect premise changes the
edited goal's fragment, which changes every dependent goal's scope digest
and invalidates its cached proof, while a disjoint verified function stays
valid. Unknown dependencies force conservative recomputation. The CLI
reports cache status, explains each invalidation chain, and can run
without the cache.

## Fixture vocabulary

The dependency graph is built from the obligation report: each goal
carries its `dependencies` list, and a `goal:<stable-id>` entry is an edge
to another goal. Other dependency forms (such as the `function:` callee
references the generator emits) are treated as **unknown scope**: the
closure cannot resolve them, so every affected goal recomputes
conservatively. The report also carries the approved specification and
assumption digests, which are bound into every cache claim.

## What invalidates what

- The goal's own fragment (id, statement, premises, dependencies and every
  other field of the generated goal): changes the goal's scope digest.
- A transitive dependency's fragment: changes every dependent goal's scope
  digest through the closure — the diamond example below.
- The approved specification digest or the assumptions digest: changes
  every claim.
- The Lean tool identity: changes every claim.
- An unresolvable dependency (a `goal:` reference to an absent goal, or
  any non-`goal:` dependency): the closure is unknown, and the cache
  refuses to serve the affected goal — it recomputes conservatively.

A clean rerun (or `vialcheck proof check --no-cache`) recomputes
everything and agrees with the cached flow on all regression verdicts.

## The diamond example

With goals `root` (no dependencies), `left` and `right` (each depending on
`root`), `top` (depending on both), and `disjoint` (no dependencies):

- Editing the shared root premise invalidates `root`, `left`, `right` and
  `top`, and preserves `disjoint`.
- Editing only the leaf (left) invalidates `left` and `top`; `right`,
  `root` and `disjoint` stay valid.
- Changing the Lean binary invalidates everything.

`vialcheck cache explain` names each chain through the graph — the diamond
reports both branches, for example
`top/combine <- left/step <- root/premise` and
`top/combine <- right/step <- root/premise`, with the edited fragment as
the changed node.

## CLI commands

```sh
vialcheck cache report --project PROJECT
vialcheck cache status --project PROJECT --report OBLIGATIONS.json [--lean PATH]
vialcheck cache explain --project PROJECT --report OBLIGATIONS.json --goal GOAL [--lean PATH]
vialcheck proof check --no-cache ...   # run without reading or writing the cache
```

The status report contains `schema_version`, `report`, `entries` and
`counts`. Each entry row carries `key`, `kind`, `goal_id`, `status`
(`valid`, `invalidated`, `unknown`, `unresolved` or `recorded` for
artifact rows), `reasons`, `changed` (the fragment ids whose digests
differ from the stored scope) and `chains` (the graph paths from the goal
to each changed fragment). The explain report carries `schema_version`,
`goal` and the same entry rows filtered to the named goal. Superseded
entries stay retained with their explanations; every goal must have at
least one serving entry at the current inputs.

## Stored closure

Each cached obligation entry records its scope (the claim the key was
derived from) and a separate `closure` array: the sorted
`{id, digest}` fragment digests of the goal's dependency closure at
publish time. The status and explain commands compare that stored closure
with the current graph to name the changed fragments and their chains;
the stored claim's `scope_sha256` gates the lookup itself.

## Limits

- Only `goal:` edges are resolved; other dependency forms are unknown
  scope and recompute conservatively.
- The status and explain commands read the obligation report and the Lean
  tool from the caller; the artifact cache rows are reported as `recorded`
  without invalidation analysis (the artifact keys already bind the
  toolchain and compatibility digests).
- The closure digests bind the report's goal fragments; a change that
  keeps every fragment identical (for example, a comment edit in a file
  the descriptor does not digest) does not invalidate anything.
- Superseded entries are never evicted by this issue; clearing
  `PROJECT/.vialcheck/cache` yields a clean rerun.

## Run the invalidation acceptance test

Prerequisites: blood, wasm-tools, Lean 4 (`LEAN`, default `lean`; the
pinned tool is 4.36.0), python3. No paired capture tools are needed.

```sh
bash tests/acceptance/invalidate/verify.sh
```

The test builds the CLI, generates the diamond fixture's obligations,
runs the cold cache, verifies reuse after restart, applies the indirect
premise edit, the leaf edit and the tool identity edit with their exact
expected invalidation sets, checks the chain explanations, exercises the
unknown-scope control, and compares cached, no-cache and edge-removed
runs.
