# Frontend reference

- L0 validates the WebAssembly module.
- L1 checks runtime behavior.
- L2 links a captured intermediate representation to the executable artifact.
- L3 proves properties over the intermediate representation.
- L4 compares formal obligations on both paths.

The descriptor gives the highest level the frontend claims and the highest level it has observed. The command checks those declarations. To examine the artifacts, use the capture guide. The validator rejects unknown mandatory capabilities, unsupported schema versions, and observations above the declared level. The manifest reference must name an existing file relative to the descriptor.

## Commands

- `vialcheck validate frontend tests/frontends/minimal.json`
- `vialcheck validate wasm tests/acceptance/foundation/empty.wasm` reports `bir_available: false`. This command runs with wasm-tools in PATH and works without Blood.
- `bash tests/acceptance/frontend/verify.sh` runs the contract suite with Blood, Clang, wasm-tools, Python 3, and jsonschema 4.19.2.

See [frontend schema](../../schemas/frontend-v1.json) and [Blood capture guide](capture.md).
