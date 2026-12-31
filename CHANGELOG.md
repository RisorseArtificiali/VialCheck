# Changelog

## Unreleased

- Initial product foundation: build, install, and WASM validation CLI.
- Watch mode: `vialcheck watch` streams versioned ordered JSONL events —
  run IDs group rapid edits, superseded slow runs complete late with
  `current: false`, broken inputs recover on the next valid edit, and the
  final verdict matches a standalone one-shot run.
