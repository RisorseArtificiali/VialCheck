# Editable Lean drafts

Use `vialcheck spec generate` to create an editable Lean draft. Use `vialcheck spec load` to check a saved draft.

Run these commands from the project directory.

```sh
vialcheck spec generate --project . --source budget.blood --symbol budget.consume --effect budget.ReplayTape.delivery --out draft --assumption "checked input"
vialcheck spec load --project . --source draft/Spec.lean
vialcheck spec load --project . --source Manual.lean
```

The optional `--state` flag accepts a qualified enum name. Use `--compiler` to select an installed compiler and `--lean` to select Lean wrappers. The output parent directory must already exist.

The input supports scalar integer widths `u8`, `u16`, `u32`, and `u64`, as well as `bool`. It also supports simple enums with scalar fields. For typed effects, named signature types come from the selected source module. If a separate state declaration uses the same short name, supply the matching qualified type. When the input is unsupported, the tool reports the source location with its path, line, and column.

Generation saves two files in the output directory.

- `Spec.lean` is the editable Lean draft.
- `draft.json` is the machine-readable draft data. It records the source path, line, and column, the selected compiler, the symbol names and hashes, and the explicit assumptions.

Repeated generation preserves edits to the saved draft. Generate to another output path when you need a fresh draft.

A successful `vialcheck spec load` reports `draft_checked`. Manual approval remains required for certification.

Run the [public acceptance check](../../tests/acceptance/spec/verify.sh).
