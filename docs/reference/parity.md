# Parity verification

## Status and scope

Issue #11 is a documentation handoff. The implemented Linux integrated suite passed 294 exact observations. It also passed both approved public examples, runtime capture and replay, the original and changed rollback proof controls, both lightweight and portable replay forms, and the withheld-evaluator control.

Native Apple Silicon CI builds and tests the root product. This is not full parity with operator-supplied external artifacts. Full parity remains a separate qualification gate.

D2 remains partial and provisional as accepted. Local evidence uses separately supplied, reviewed source and dependency bundles. These bundles are external prerequisites. VialCheck does not distribute them in this change.

## Guides and prerequisites

Use these public guides as authoritative for their respective build prerequisites:

- [Capture guide](capture.md) for building paired Blood from pinned public source.
- [Contributor CI guide](ci.md) for the root build and platform gates.
- [Backend guide](backend.md) for backend build prerequisites.

Start from a clean checkout of the product repository on the target host. The repository contains the corpus and runner, not only wrapper scripts. All external inputs are reviewed, pinned, and supplied by the operator. The path variables below come from the independently reviewed Phase 1 reference package and executables. They are not hardcoded sibling-checkout paths.

### Native Linux x86_64

Follow the contributor CI guide for the root build and platform gates. Follow the capture guide to build paired Blood from pinned public source. Use host-compatible external proof and replay artifacts.

### Native macOS arm64

Follow the contributor CI guide for the root build and platform gates. Follow the capture guide to build paired Blood from pinned public source. Do not copy a Linux binary to macOS. A Linux package's evaluator or runtimes cannot be reused as native Apple binaries. External replay tools, the reviewed replay package, and its separate dependency tree must be compatible with the host.

Native Apple Silicon CI root builds and tests do not qualify the external full-parity suite. Full parity on macOS arm64 remains pending until the operator supplies compatible artifacts and runs the complete procedure.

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

The external prover requires stock Blood, paired compiler/store, Clang, Python 3, Wasmtime, JDK, Cargo, jq, wasm-tools, and GNU coreutils.

Operators supply verifier scripts alongside the matching proof modules. The verifiers require Bash, GNU `timeout`, and SHA tools. Use Lean 4.35.0 for BIR and Lean 4.36.0 for Talos. These are distinct Lean versions; do not substitute one for the other.

The reference pins are:

- Lean SHA: `97d13ed3f11e3e0c9fedbab81664275eb74dc11d678b4719776d4b0c597e6a52`.
- Reference WASM SHA: `3f92c880244f9dfc5b2e3c0edbc11466ef68bafd183b0a8f39d0c8ed37ef748a`.
- Talos revision: `33d92eb2ce0c90786dfc58ee9e590e3c74079024`.

Pin replay package contents through the existing replay package manifest. Keep the replay dependency tree separate from the product checkout.

## Public examples and comparator controls

- [Protocol launcher](../../tests/migration/protocol.sh): fixtures are under `../../tests/fixtures/migration/protocol`. For each `minimal` and `production` profile, it compares actual BIR, Wasmtime, and Endive observations for 15 selectors with the approved Lean projections. Its control changes one BIR value in a disposable copy.
- [Sequence launcher](../../tests/migration/sequence.sh): fixtures are under `../../tests/fixtures/migration/sequence`. Both Wasmtime and Endive run the standard symbols, mapped symbols, and project adapter. Each path must match five states `[1,0,0,1,1]` and typed increment effects with arguments `[2,1,2]` at steps `[0,1,3]`. Its control changes an expected state and requires the same comparator to reject.

## How to run

Set every required path variable. Replace the placeholders with absolute paths on the target host.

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

The expected local success marker is `PASS MIGRATION PARITY`.

## Proofs

Proofs use reviewed external inputs and the approved external verifiers. The proof step checks baseline verifier success. It then mutates copied verifier sources, changing the same named property to `True`, and expects rejection with a `ProofContract` failure log.

The original rollback proof control must pass. The changed rollback proof control must fail closed. This procedure does not prove compiler correctness.

## Replay

Replay uses reviewed external inputs and the portable/replay tools. It compares light and portable replay reports. It then exports a limited bundle with `evaluator=local-only` withheld.

The withheld-evaluator control must exit with code 2. It must emit a diagnostic naming the missing evaluator. It must not publish replay output. A missing evaluator therefore fails closed; it is not a successful replay.

## Outcomes and controls

- Numeric outcome: the migration numeric check expects 294 observations.
- Public examples: both approved examples pass with their exact row and trace expectations.
- Runtime outcome: captures for `minimal` and `production` build and validate; Endive builds.
- Proof outcome: baseline verifier success, then changed-property mutation must be rejected with a `ProofContract` failure log.
- Replay outcome: light and portable replay reports compare.
- Limited bundle outcome: export with `evaluator=local-only` withheld exits 2, names the missing evaluator, and publishes no replay output.
- Changed-property control: verifier source mutation must fail closed.
- Missing-evaluator control: bundle export without the required evaluator must fail closed.

## Platform qualification limits

- Native Linux parity is exercised on Linux x86_64.
- Native Apple Silicon CI builds and tests the root product on macOS arm64.
- macOS root/frontend hosted checks do not establish full external parity.
- Full parity with operator-supplied external artifacts is a different gate.
- Future integrated qualification is not claimed here.

## Relative links

- [tests/acceptance/parity/verify.sh](../../tests/acceptance/parity/verify.sh)
- [frontends/blood/validate_capture.py](../../frontends/blood/validate_capture.py)
- [runtimes/endive/build.sh](../../runtimes/endive/build.sh)
- [tests/migration/numeric.py](../../tests/migration/numeric.py)
- [migration map](../contributors/migration.md)
