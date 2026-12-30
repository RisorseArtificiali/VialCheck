# VialCheck Backend Verification

This guide describes how to run the VialCheck backend verification path. The versioned schema is [`schemas/wasm-proof-backend-v1.json`](../../schemas/wasm-proof-backend-v1.json). The replay adapter is [`tools/talos/replay.sh`](../../tools/talos/replay.sh), a user-invoked external adapter.

## External tools and trust boundary

The external executable and tools are supplied by the user. Do not assume they are bundled.

- Talos revision: `33d92eb2ce0c90786dfc58ee9e590e3c74079024`
- Lean: `4.36.0`
- wasm-tools: `1.251.0`

The trust boundary is explicit:

- Proof result: the verification result is a proof-level statement about the checked artifact and assumptions.
- Runtime observations: any runtime behavior is separate and is not implied by the proof result.

Do not treat a successful proof as evidence of runtime correctness, and do not treat runtime observations as proof.

## Reference artifacts and assumptions

- Reference artifact digest: `3f92c880244f9dfc5b2e3c0edbc11466ef68bafd183b0a8f39d0c8ed37ef748a`
- Approved Lean SHA: `97d13ed3f11e3e0c9fedbab81664275eb74dc11d678b4719776d4b0c597e6a52`
- Property: `rollback_cannot_refund`
- Assumptions: `no_imports`, `manual_wat_layout`

## Environment variables

- `VIALCHECK_TALOS_ROOT`: path to the Talos checkout/root used by the adapter.
- `VIALCHECK_TALOS_VERIFIER`: path to the Talos verifier executable used by the adapter.

## Commands

Set the environment variables and provide one JSON request as a single positional argument:

```sh
export VIALCHECK_TALOS_ROOT=/path/to/talos
export VIALCHECK_TALOS_VERIFIER=/path/to/talos-verifier

./tools/talos/replay.sh request.json
```

The adapter takes ONE positional path (the request JSON file). Do not pass `--request`.

Example request shape:

```json
{
  "kind": "request",
  "version": 1,
  "artifact": {
    "path": "path/to/artifact.wasm",
    "sha256": "3f92c880244f9dfc5b2e3c0edbc11466ef68bafd183b0a8f39d0c8ed37ef748a"
  },
  "specification": {
    "path": "path/to/specification.lean",
    "sha256": "97d13ed3f11e3e0c9fedbab81664275eb74dc11d678b4719776d4b0c597e6a52"
  },
  "assumptions": [
    { "name": "no_imports" },
    { "name": "manual_wat_layout" }
  ],
  "property": {
    "id": "rollback_cannot_refund"
  }
}
```

## Statuses

The result envelope reports one of:

- `checked`: the artifact and specification were checked against the stated assumptions and property.
- `rejected`: the check ran and the artifact/specification did not satisfy the request.
- `missing_tool`: a required external tool was not available.
- `unsupported_input`: the input was not supported by the backend.
- `error`: the backend encountered an error.

## Direct acceptance test

Run the backend acceptance test directly with the caller-supplied backend and proof sources:

```sh
BACKEND_REAL_REQUEST=request.json bash tests/acceptance/backend/verify.sh
```

## Caller-supplied backend and proof sources

The backend and proof sources are caller-supplied. This guide does not bundle or approve them.

## Packaging and licensing

Packaging and licensing are a separate decision, not resolved by this guide. This guide does not approve bundling Talos code, proofs importing Talos, or `.olean` modules. No bundled Talos code is included here.

## Assumption boundary

The proof result is a statement about the checked artifact and the stated assumptions only. It does not extend to runtime behavior, packaging, or licensing.

## Notes

- Do not claim a native macOS run.
- Use relative links only.
- Do not reference private sample project paths.
