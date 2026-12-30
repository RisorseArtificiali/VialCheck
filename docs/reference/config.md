# VialCheck Configuration Reference

Links: [user guide](../user-guide/configuration.md) and [schema](../../schemas/project-v1.json).

## Fields

- `profile`: string. Selects a named profile.
- `frontend`: enum `blood` or `rust`.
- `profiles`: object. Named table children.

Fields are optional. Extension keys are accepted.

## Commands

- `vialcheck`
- `vialcheck verify`
- `vialcheck config show`
- `vialcheck config show --config alt.toml`
- `vialcheck config show --release`
- `vialcheck init --project DIR --preview`
- `vialcheck init --project DIR --yes`
- `vialcheck validate wasm PATH`

## Origins

- `config_origin`: file path or `default`.
- `profile_origin`: `cli`, `config`, or `default`.
- `frontend_origin`: `config` for a declared frontend, `discovery` for one project marker, or `default` with no detected frontend.
- Markers: `package.blood` and `Cargo.toml`.

## Discovery limits

Discovery uses `package.blood` or `Cargo.toml`.
If both exist and no explicit frontend is given, discovery is ambiguous.

## Precedence

Config options override file settings.
File settings override discovery.

## Exit statuses

Exit statuses are reported by the CLI for each command.
Do not rely on undocumented exit codes.

## Validation

Legacy validation uses `wasm-tools`.
Runtime replay and proof are not part of this work.

## Init

Existing files are retained during init.

## Dependency note

The first online build can populate the locked official Blood TOML dependency.
The same pinned cache can be used offline.
