# Foundation

## Procedure

1. `make setup`
2. `make build`
3. `make test`
4. `make install` (or `make install PREFIX=/path/to/prefix` for an unprivileged install)
5. `vialcheck validate wasm <module.wasm>`

## Limits

- Only WASM validation is implemented (intake-only; no formal proofs wired in yet).
- Requires `wasm-tools` on PATH.
- Linux x86_64 is the qualified target; macOS Apple Silicon is a target but not yet qualified.
- Default install prefix is `/usr/local`; use `PREFIX=` for unprivileged installs.

## Examples

- Valid: `tests/acceptance/foundation/empty.wasm`
- Invalid: `tests/acceptance/foundation/truncated.wasm`

## Output contract

Single JSON envelope on stdout with `schema_version`, `input_kind`, `ok`, `verdict`, `available_checks`, `bir_available`, `details`. Exit codes: 0 valid, 1 invalid, 2 usage/unusable/unavailable.
