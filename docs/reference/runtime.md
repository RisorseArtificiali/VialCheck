# Runtime integration guide

Run the full runtime integration check with:

    bash tests/acceptance/runtime/verify.sh

## Prerequisites

- Blood and Clang
- Python 3
- jq and shasum
- Rust/cargo
- Java 21 and Endive 1.3.1 jars: runtime-1.3.1.jar and wasm-1.3.1.jar
- wasmtime and wasm-tools on PATH

## Required environment

Set these inputs before running the verifier. Use absolute paths for the binaries and directories. Supply the expected compiler SHA-256 digest in CAPTURE_COMPILER_SHA256.

- CAPTURE_COMPILER
- CAPTURE_CLANG
- CAPTURE_STD_STORE
- CAPTURE_COMPILER_SHA256
- ENDIVE_JARS
- WASMTIME

To build the paired input, follow the [Blood capture guide](capture.md).

## What the check does

The verifier builds the comparator with cargo (locked, manifest-path src/comparison/equivalence/Cargo.toml, target-dir $d/comparator) and runs python3 src/comparison/equivalence/verify.py against the built binary for explicit rules controls.

For each profile (minimal and production) it compares the actual plain budget result consume 10 3 against exact 4294967303 on CAPTURE_COMPILER --vialcheck-bir "$d/budget-$profile/consume.bir" consume 10 3, WASMTIME run --invoke consume "$d/budget-$profile/consume.wasm" 10 3, and "$d/endive/endive-call" "$d/budget-$profile/consume.wasm" consume 10 3.

It then compares replay through python3 src/comparison/replay/compare-replay.py "$d/reference.json" "$d/$profile/report.json" "$d/comparator/debug/vialcheck-equivalence" "$d/comparison-$profile", and invokes sh tests/acceptance/runtime/coverage-controls.sh "$ROOT" "$d/pair-$profile/consume.wasm" "$d/$profile/report.json" "$d/coverage-$profile".

Only after all checks pass does it print: PASS runtime integration

## Comparison semantics

By default the comparison is exact and ordered. User-provided optional rules may be supplied as the fifth adapter argument. The comparison uses an independent reference and three cursors. Raw receipts are preserved. A coverage gap is reported distinctly from a mismatch. The budget fixtures use two u32 arguments and one packed u64 result. The bridge fixtures cover retained instances, explicit state and restart.
