# VialCheck

VialCheck validates WebAssembly modules and reports a structured verdict. It is a small CLI built with Blood.

## Why VialCheck

VialCheck links behavioral and formal checks: the current intake path validates a WASM module with `wasm-tools` and emits a machine-readable JSON envelope. The broader design pairs this behavioral intake with Blood/BIR compilation, Lean 4 proofs, and Anneal research precedent, targeting WASM distribution. Wasmtime and Endive are downstream consumers; external Talos is a separate reference. Today only the intake-only WASM validation path is implemented — no formal proofs are wired in yet, and no macOS qualification is claimed.

## Requirements

- Linux x86_64 (macOS Apple Silicon is a target but not yet qualified)
- `blood` 0.0.26 (store vintage #33f2e756) — pinned compiler; obtain from the official Blood release (https://github.com/anomalyco/blood/releases/tag/v0.0.26). The release archive includes the extracted std-store used by the VialCheck pipeline.
- `wasm-tools` 1.251.0 — obtain from https://github.com/bytecodealliance/wasm-tools (releases)
- `make`
- Native Clang/LLD and GCC development runtime (crtbeginS.o/crtendS.o, libgcc, libgcc_s) discoverable by Clang on Linux
- Optional: `BLOOD_CC` pointing to a compatible Clang wrapper for non-system toolchains (e.g. `--gcc-install-dir`)

Setup: add the Blood release directory to `PATH` and set `BLOOD_STD_STORE` to the adjacent `std-store` directory, e.g.:

```sh
export PATH="/path/to/blood-release:$PATH"
export BLOOD_STD_STORE="/path/to/blood-release/std-store"
```


## Build and install

```sh
git clone https://github.com/RisorseArtificiali/VialCheck.git vialcheck
cd vialcheck
make setup
make build
make install            # installs to /usr/local/bin by default
```

Unprivileged install (no root):

```sh
make install PREFIX="$HOME/.local"
export PATH="$HOME/.local/bin:$PATH"
```

## Use

```sh
vialcheck validate wasm <path-to-module.wasm>
```

Output is a single JSON envelope on stdout:

- `ok: true`, `verdict: "valid"` — module passed `wasm-tools validate` (exit 0)
- `ok: false`, `verdict: "invalid"` — module failed validation (exit 1)
- `ok: false`, `verdict: "unusable_input"` — path missing or not a regular file (exit 2)
- `ok: false`, `verdict: "validator_unavailable"` — wasm-tools missing or failed to run (exit 2)
- `ok: false`, `verdict: "usage_error"` — wrong arguments (exit 2)

## Example

```sh
vialcheck validate wasm tests/acceptance/foundation/empty.wasm
```

## Development

```sh
make test
bash tests/acceptance/foundation/verify.sh
```

See [docs/reference/foundation.md](docs/reference/foundation.md) for the procedure, limits and examples, and [docs/contributors/runtime-verification.md](docs/contributors/runtime-verification.md) for runtime verification.

docs/reference/capture.md

## Governance

- Contributing: [CONTRIBUTING.md](CONTRIBUTING.md)
- Security: [SECURITY.md](SECURITY.md)
- Code of conduct: [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)
- Agent conventions: [AGENTS.md](AGENTS.md)
- Changelog: [CHANGELOG.md](CHANGELOG.md)

## License

See LICENSE.
