# VialCheck

VialCheck is a verification CLI built with Blood. The product goal is to check a program's intermediate representation and its final WebAssembly against the same approved specification.

## Why check both layers

Blood's intermediate representation (BIR) retains typed operations and effects. A check at this layer can test invariants before lowering and help locate the first divergence. A separate check on the final WASM exercises the artifact that users receive, including the behavior introduced by lowering and the runtime. Lean 4 expresses the approved properties for formal verification.

## What you can run today

The quickstart validates WASM structure. The Blood capture procedure emits BIR and WASM from one compilation per profile. It compares their results on the public budget fixture using the BIR evaluator and Wasmtime. This is behavioral evidence for that fixture. Cross-engine replay with Wasmtime and Endive and proof work are in progress. Native Apple Silicon capture qualification is pending.

The Rust feasibility study examined MIR capture and Lean proof obligations through Anneal. The Anneal replay stopped before Lean elaboration. The full Rust/MIR frontend is planned for Phase 4.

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

[Capture and compare Blood BIR and WASM](docs/reference/capture.md)

[Frontend contract and levels](docs/reference/frontend.md)

[Check a reference WASM proof with external Talos](docs/reference/backend.md)

[Inspect scope and contract coverage](docs/reference/scope.md)

- [Generate and check editable Lean drafts](docs/reference/spec.md)
- [Import and replay Blood unit tests](docs/reference/import.md)
- [Generate, shrink and save differential regressions](docs/reference/generate.md)
- [Check Lean ledger mappings](docs/reference/map.md)
- [Inspect artifact correspondence](docs/reference/infer.md)
- [Qualify a user project](docs/reference/userproof.md)
- [Read agent diagnostics](docs/reference/agent.md)
- [Prepare independent agent repair trials](docs/reference/qualify-agents.md)
- [Inspect the trust graph](docs/reference/trust.md)
- [Review and approve a Lean specification](docs/reference/approval.md)
- [Follow the portable agent workflows](docs/reference/skills.md)
- [Generate proof obligations](docs/reference/goals.md)
- [Check a proof obligation](docs/reference/tactics.md)
- [Reuse cached runs and proofs](docs/reference/cache.md)
- [Invalidate transitive dependencies](docs/reference/invalidate.md)

## Governance

- Contributing: [CONTRIBUTING.md](CONTRIBUTING.md)
- Security: [SECURITY.md](SECURITY.md)
- Code of conduct: [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md)
- Agent conventions: [AGENTS.md](AGENTS.md)
- Changelog: [CHANGELOG.md](CHANGELOG.md)

## License

See LICENSE.
