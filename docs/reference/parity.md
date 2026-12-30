# Parity verification

Run the acceptance parity checks from a clean checkout. The product repository contains the corpus and runner, not only wrapper scripts; all external inputs are reviewed, pinned, and supplied by the operator. The stated path variables are obtained from the independently reviewed Phase 1 reference package and executables, not a hardcoded sibling checkout.

## Required external paths

### Capture / Wasmtime / Endive

- `CAPTURE_COMPILER` — absolute path to the pinned compiler binary.
- `CAPTURE_STD_STORE` — absolute path to the standard store used by capture.
- `CAPTURE_CLANG` — absolute path to the pinned clang used by capture.
- `CAPTURE_COMPILER_SHA256` — expected SHA-256 digest of `CAPTURE_COMPILER`.
- `WASMTIME` — absolute path to the Wasmtime executable.
- `ENDIVE_JARS` — absolute path to the Endive jars directory used by `runtimes/endive/build.sh`.

### Proofs

- `LEAN_BIR` — absolute path to the Lean executable/input used for BIR proof checking.
- `LEAN_WASM` — absolute path to the Lean executable/input used for WASM proof checking.
- `BIR_VERIFIER` — absolute path to the approved BIR proof verifier.
- `WASM_VERIFIER` — absolute path to the approved WASM proof verifier.
- `REFERENCE_LEAN` — absolute path to the reference Lean input.
- `REFERENCE_WASM` — absolute path to the reference WASM input.
- `TALOS_ROOT` — absolute path to the Talos root directory.

### Replay

- `REPLAY_TOOL` — absolute path to the replay tool.
- `PORTABLE_TOOL` — absolute path to the portable tool.
- `REPLAY_PACKAGE` — absolute path to the replay package directory.
- `REPLAY_DEP_ROOT` — absolute path to the replay dependency root directory.

## External artifacts needed by the external prover

The external prover requires: stock Blood, paired compiler/store, Clang, Python 3, Wasmtime, JDK, Cargo, jq, wasm-tools, and GNU coreutils.

## How to run

```bash
export CAPTURE_COMPILER=/path/to/compiler
export CAPTURE_STD_STORE=/path/to/std-store
export CAPTURE_CLANG=/path/to/clang
export CAPTURE_COMPILER_SHA256=$(shasum -a 256 /path/to/compiler | cut -d' ' -f1)
export WASMTIME=/path/to/wasmtime
export ENDIVE_JARS=/path/to/endive-jars
export LEAN_BIR=/path/to/lean-bir
export LEAN_WASM=/path/to/lean-wasm
export BIR_VERIFIER=/path/to/bir-verifier
export WASM_VERIFIER=/path/to/wasm-verifier
export REFERENCE_LEAN=/path/to/reference-lean
export REFERENCE_WASM=/path/to/reference-wasm
export TALOS_ROOT=/path/to/talos-root
export REPLAY_TOOL=/path/to/replay-tool
export PORTABLE_TOOL=/path/to/portable-tool
export REPLAY_PACKAGE=/path/to/replay-package
export REPLAY_DEP_ROOT=/path/to/replay-dep-root
bash tests/acceptance/parity/verify.sh
```

Verify the compiler digest with `shasum -a 256` before running. The wrapper checks the compiler digest, builds captures for `minimal` and `production`, validates them, builds Endive, and runs the migration numeric check. It expects 294 observations.

## Proofs

Proofs use reviewed external inputs and the approved external verifiers. The proof step checks baseline verifier success, then mutates copied verifier sources (same named property to `True`) and expects rejection with a `ProofContract` failure log. It does not prove compiler correctness.

## Replay

Replay uses reviewed external inputs and the portable/replay tools. It compares light and portable replay reports, then exports a limited bundle with `evaluator=local-only` withheld and expects exit code 2 with a diagnostic naming the missing evaluator and no published replay output.

## Outcomes and controls

- Numeric outcome: migration numeric check expects 294 observations.
- Runtime outcome: captures for `minimal` and `production` build and validate; Endive builds.
- Proof outcome: baseline verifier success, then changed-property mutation (same named property to `True`) must be rejected with a `ProofContract` failure log.
- Replay outcome: light vs portable replay reports compare; limited bundle export with `evaluator=local-only` withheld must exit 2 with a diagnostic naming the missing evaluator and no published replay output.
- Changed-property control: verifier source mutation must fail closed.
- Missing-evaluator control: bundle export without the required evaluator must fail closed.

## Platform notes

- Native Linux parity is exercised.
- macOS root/frontend hosted checks passed, but full parity qualification is still pending.
- Future integrated qualification is not claimed here.

## Reference pin and Phase 1 baseline

Approved reference SHA: `80897568600310f40634fe9ca7a974771ee54647`. Obtain each external artifact from the Phase 1 baseline, not from a hardcoded sibling checkout. See [Phase 1 exit report](https://github.com/maeste/HemoKaizen/blob/80897568600310f40634fe9ca7a974771ee54647/docs/qualification/phase-1-exit-report.md).

## Relative links

- [tests/acceptance/parity/verify.sh](../../tests/acceptance/parity/verify.sh)
- [frontends/blood/validate_capture.py](../../frontends/blood/validate_capture.py)
- [runtimes/endive/build.sh](../../runtimes/endive/build.sh)
- [tests/migration/numeric.py](../../tests/migration/numeric.py)
- [migration map](../contributors/migration.md)
