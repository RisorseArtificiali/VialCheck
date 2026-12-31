# Build and capture

## Prerequisites

- A managed native Blood compiler with paired BIR/WASM support.
- A matching sealed standard store.
- Python 3.
- An absolute Clang executable path in `BLOOD_CC`.

See [capture.md](capture.md) to prepare the compiler and [tools.md](tools.md)
to install an instrumented pin. This version supports one Blood package with
one source file for paired capture.

## Configuration

```toml
[blood]
package = "budget"
type_metadata = "(u32,u32) to u64"
effects = []
```

The caller supplies `type_metadata`; it is not inferred from the package.

## Build commands

```sh
vialcheck --project PROJECT
vialcheck build --project PROJECT
vialcheck build --rebuild --project PROJECT
vialcheck --no-build --project PROJECT
vialcheck --manifest PATH --project PROJECT
```

- `vialcheck --project PROJECT` uses native compilation when a native compiler
  is detected.
- `vialcheck build --project PROJECT` builds and validates the captured artifacts before publishing the receipt.
- `vialcheck build --rebuild --project PROJECT` forces a rebuild.
- `vialcheck --no-build --project PROJECT` skips the build step.
- `vialcheck --manifest PATH --project PROJECT` selects prebuilt validation with
  the explicitly supplied manifest.

The default is the development profile. `--release` selects the release profile.
The development and release profile choices also select their corresponding
capture profiles; the selected values are recorded in the report as `profile`
and `capture_profile`.

## Delegated build command

The `[build]` configuration delegates a build command. For example:

```toml
[build]
command = ["tool", "build", "--name", "name with spaces"]
```

The delegated command runs with the project directory as its working directory
and receives `VIALCHECK_CAPTURE_DIR`. The producer writes `manifest.json`,
`capture.json`, `consume.bir`, and `consume.wasm`, together with pinned compiler
and standard-store metadata. A malformed command fails on the delegated path. A
failed rebuild preserves the previous receipt; reuse checks input compatibility.

## JSON report

The report contains `schema_version`, `profile`, `capture_profile`, `mode`, `ok`,
`manifest`, `identity`, and `diagnostic`. `identity` is the SHA-256 digest of the
validated manifest bytes. `mode` is `native`, `prebuilt`, `delegated`, `reuse`,
or `cache`: `cache` marks a result re-served from the persistent run cache
after restarting; see [cache.md](cache.md) for the cached run and proof
storage and its report.

For each successful JSON output, Python 3 can print its identity:

```sh
vialcheck --project PROJECT | python3 -c 'import json, sys; print(json.load(sys.stdin)["identity"])'
```

Standalone `validate wasm` remains available; see [tools.md](tools.md) for its
usage. See [config.md](config.md) for the configuration reference.

## Run the build acceptance test

Run this test with absolute paths to the paired compiler, its store, and Clang.
Set BLOOD_CC to a native compiler wrapper if the local build requires one.

    tests/acceptance/build/verify.sh COMPILER STORE CLANG
