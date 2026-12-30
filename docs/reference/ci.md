# CI checks

Each pull request runs the checks below on native Linux x86_64 and macOS arm64.

## Prerequisites

- Blood v0.0.26 (with its bundled BLOOD_STD_STORE)
- wasm-tools 1.251.0
- A clean checkout of VialCheck

## Commands

```sh
sh build.sh build
bash tools/ci/check.sh
```

Or the public acceptance entry point:

```sh
bash tests/acceptance/ci/verify.sh [output-dir]
```

## What runs

- Smoke: build, validate the empty fixture (must pass), validate the truncated fixture (must fail).
- README example: the fenced `sh` block in README.md must run and succeed.
- Schema: the JSON envelope must contain schema_version, input_kind, ok, verdict, available_checks, bir_available, details, with ok=true and verdict=valid.
- Negative controls: a broken README example and an invalid schema must each fail their check.

## Output contract

`tests/acceptance/ci/verify.sh` prints `verify: PASS` and the architecture, OS, blood and wasm-tools versions, and exits zero only when every expected result, including each negative control, matches. It uses an isolated output directory (default: a fresh mktemp dir).

## Known limits

- The workflow provisions Blood and wasm-tools from upstream releases; it does not vendor them.
- The README check extracts the first fenced `sh` block containing `vialcheck validate wasm`.
- The schema check greps the envelope for keys; it does not validate full JSON semantics.
