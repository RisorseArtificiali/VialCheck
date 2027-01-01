# Changelog

## Unreleased

- Initial product foundation: build, install, and WASM validation CLI.
- Watch mode: `vialcheck watch` streams versioned ordered JSONL events —
  run IDs group rapid edits, superseded slow runs complete late with
  `current: false`, broken inputs recover on the next valid edit, and the
  final verdict matches a standalone one-shot run. Every run checks a frozen
  verified snapshot of the project, wrong-revision and undecodable result
  documents are rejected before any per-goal result, and completions can
  carry the affected goals and chains declared by the bound result document
  (sourced from the cache invalidation contract).
- Baseline regression comparison: immutable content-addressed baselines block
  newly open proofs, new unapproved assumptions, removed properties, changed
  targets and behavioral regressions, with named causes
  (`vialcheck baseline capture|compare`).
