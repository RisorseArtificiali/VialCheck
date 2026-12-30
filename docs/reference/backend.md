# VialCheck Backend Verification

This guide describes the VialCheck backend verification path. The versioned schema is [`schemas/wasm-proof-backend-v1.json`](../../schemas/wasm-proof-backend-v1.json). The replay adapter is [`tools/talos/replay.sh`](../../tools/talos/replay.sh), a user-invoked external adapter.

## Primary command

Run the primary CLI command from the repository root:

```sh
vialcheck validate wasm-proof ./tools/talos/replay.sh request.json
```

The final argument is the path to one JSON request. The CLI invokes the external adapter with exactly one positional request path. Do not pass `--request` to the adapter.

The adapter must write exactly one versioned result JSON object to standard output and exit zero after writing it. The status field in the result determines the CLI verdict and exit value.

| Result JSON `status` | Product envelope verdict | CLI exit value |
| --- | --- | ---: |
| `checked` | checked | 0 |
| `rejected` | rejected | 1 |
| `error` | error | 2 |
| `missing_tool` | missing_tool | 2 |
| `unsupported_input` | unsupported_input | 2 |

Runtime validation is independent of proof validation. A proof result does not establish runtime correctness, and runtime observations do not establish a proof result.

Paths embedded in a request resolve from the invocation working directory. Use absolute paths in the example request so that the example does not depend on the caller's working directory.

## External tools and trust boundary

Supply a built Talos checkout at revision
33d92eb2ce0c90786dfc58ee9e590e3c74079024. Use Lean 4.36.0 and wasm-tools
1.251.0. The adapter needs Bash, Python 3 and Git. The reference verifier
also needs the GNU coreutils timeout command and SHA-256 tooling.

## Reference artifacts and assumptions

- Reference artifact digest: `3f92c880244f9dfc5b2e3c0edbc11466ef68bafd183b0a8f39d0c8ed37ef748a`
- Approved Lean SHA: `97d13ed3f11e3e0c9fedbab81664275eb74dc11d678b4719776d4b0c597e6a52`
- Property: `rollback_cannot_refund`
- Assumptions: `no_imports`, `manual_wat_layout`

The operator supplies the pinned external WASM artifact and Lean reference, the pinned built Talos interpreter and its Lean dependency caches, and a compatible verifier script with its adjacent proof sources. The adapter invokes:

```sh
bash VERIFIER WASM TALOS_ROOT SPEC
```

Here `VERIFIER` is the compatible verifier script, `WASM` is the external WASM artifact, `TALOS_ROOT` is the pinned built Talos root, and `SPEC` is the Lean specification. Exit 0 means `checked`. Explicit exit 10 means `rejected`. The pinned legacy Lean diagnostic may confirm a rejected result; it is not a general substitute for the verifier's exit status. Other failures are operational failures and must not be reported as a proof rejection.

## Environment variables

- `VIALCHECK_TALOS_ROOT`: path to the Talos checkout/root used by the adapter.
- `VIALCHECK_TALOS_VERIFIER`: path to the Talos verifier executable used by the adapter.

Set both variables for the Talos proof check.

```sh
export VIALCHECK_TALOS_ROOT=/absolute/path/to/talos
export VIALCHECK_TALOS_VERIFIER=/absolute/path/to/verify-talos.sh

vialcheck validate wasm-proof ./tools/talos/replay.sh request.json
```

Example request shape, using absolute paths:

```json
{
  "kind": "request",
  "version": 1,
  "artifact": {
    "path": "/absolute/path/to/artifact.wasm",
    "sha256": "3f92c880244f9dfc5b2e3c0edbc11466ef68bafd183b0a8f39d0c8ed37ef748a"
  },
  "specification": {
    "path": "/absolute/path/to/specification.lean",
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

## Direct acceptance test

Run the backend acceptance test directly with the caller-supplied backend and proof sources:

```sh
BACKEND_REAL_REQUEST=request.json WASMTIME=/absolute/path/to/wasmtime \
  bash tests/acceptance/backend/verify.sh
```

Use the Talos environment variables from the preceding example. Install
the product build tools listed in the [README](../../README.md).

For an explicit fixture-only check of the exchange with a second backend, use `--fixture-only`:

```sh
bash tests/acceptance/backend/verify.sh --fixture-only
```

This mode checks the request and result exchange with the second backend.
The full run checks the pinned Talos proof and records separate runtime
observations before and after the proof backend is hidden.

## Packaging and licensing

The checkout provides the adapter and the exchange schema. The operator
supplies Talos, the proof sources that import it and the compiled Lean
modules. Review the license and distribution requirements separately before
bundling any of those components.
