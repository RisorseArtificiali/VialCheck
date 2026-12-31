# CI checks

Each pull request runs the checks below on native Linux x86_64.

## Prerequisites

- Python 3
- Blood v0.0.26 (with its bundled BLOOD_STD_STORE)
- wasm-tools 1.251.0
- A clean checkout of VialCheck

## Commands

From the repository root, run the contributor checks. The command builds the CLI and runs the full shell example from the README.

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
- Schema: the JSON envelope must be parsed strictly and contain schema_version, input_kind, ok, verdict, available_checks, bir_available, details, with ok=true and verdict=valid.
- Negative controls: a broken README example and an invalid schema must each fail their check, with targeted diagnostics.

## Output contract

`tests/acceptance/ci/verify.sh` prints `verify: PASS` and the architecture, OS, blood and wasm-tools versions, and exits zero only when every expected result, including each negative control, matches. It uses an isolated output directory (default: a fresh mktemp dir).

## Runners

The workflow runs on `ubuntu-24.04` (x86_64). [Issue #70](https://github.com/RisorseArtificiali/VialCheck/issues/70) tracks native Apple Silicon qualification and restoration of its automatic PR job.

## Known limits

- The workflow provisions Blood and wasm-tools from upstream releases; it does not vendor them.
- The GitHub workflow sets BLOOD_STD_STORE to the std-store directory next to the official Blood executable and fails setup if it is missing.
- The schema check parses the envelope strictly and validates the required keys and values; it does not validate full JSON semantics beyond that.
