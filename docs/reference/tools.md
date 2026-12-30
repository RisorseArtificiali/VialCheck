# Managed Blood toolchains

Use a native Blood executable and its matching sealed standard library store.
VialCheck checks both digests, the compiler version, the host target and
compatibility between the compiler and the store before activation.

## Commands

```sh
vialcheck toolchain fingerprint STD_STORE
vialcheck toolchain install PIN_JSON CANDIDATE STD_STORE PROJECT
vialcheck toolchain update PIN_JSON CANDIDATE STD_STORE PROJECT
vialcheck toolchain list PROJECT
vialcheck doctor PROJECT
```

Omit PROJECT to use the current directory. The [pin schema](../../schemas/toolchain-lock-v1.json)
defines the fields. Set digest to the compiler SHA-256 digest and store_digest
to the output of the fingerprint command. The target is linux-x86_64 or macos-arm64.

VialCheck records the active bundle in .vialcheck/active.json. The bundle directory
under .vialcheck/toolchains contains the Blood executable and a sibling std-store
directory. Clear any inherited BLOOD_STD_STORE value when invoking the managed
compiler to let it find that store. An explicit override must identify its
matching store. An unsuccessful activation preserves the previous selection.

## Checks

Build both matching toolchain inputs as described in the [capture guide](capture.md).
Set BLOOD_STD_STORE to the stock compiler's store and set BLOOD_CC to native Clang.
Use Blood, wasm-tools and Python 3 on PATH. Pass absolute paths to the public
acceptance script.

```sh
bash tests/acceptance/tools/verify.sh STOCK INSTRUMENTED INSTRUMENTED_STD_STORE
bash tools/blood/qualify.sh STOCK INSTRUMENTED INSTRUMENTED_STD_STORE
```

The first command checks install, update and rollback, then runs the second
command. The second compares stock and instrumented WASM for both qualification
profiles and checks that the instrumented build emits BIR. Final integrated
Apple Silicon qualification is tracked in issue #70.
