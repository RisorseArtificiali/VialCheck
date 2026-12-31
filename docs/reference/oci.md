# OCI distribution

`packaging/oci/Containerfile` builds the vialcheck OCI image from the
qualified Linux-native package (the archive inputs of
[native release packaging](native.md)), so the image identity is the native
package identity. The image carries only the declared release contents: the
CLI, the README example fixture, the license, the third-party notices, the
version, the install guide with the toolchain instructions and the
inventory. External tools are deliberately not in the image; they are
discovered from the mounted tool cache at `/cache/bin`, so a missing tool
surfaces as the specific `validator_unavailable` diagnostic instead of
failing silently.

## Build

```sh
bash packaging/native/build.sh VERSION linux-x86_64 OUT
tar -xzf OUT/vialcheck-VERSION-linux-x86_64.tar.gz -C STAGE
docker build \
    --build-arg VERSION=VERSION \
    --build-arg REVISION=$(git rev-parse HEAD) \
    --build-arg NATIVE_BINARY_SHA256=<the inventory vialcheck digest> \
    -f packaging/oci/Containerfile -t vialcheck:VERSION STAGE/vialcheck-VERSION-linux-x86_64
```

The base is pinned by digest
(`debian@sha256:8fc23199…4b7329fe2c`, bookworm-slim), so the recipe is
repeatable; the image labels carry the version, the source revision and the
native binary digest, tying the image identity to the native package.

## Run the documented command

`packaging/oci/smoke.sh` mounts a clean project and the external-tool cache
and runs the example:

```sh
bash packaging/oci/smoke.sh docker vialcheck:VERSION PROJECT_DIR TOOLCACHE_DIR
```

With an empty tool cache the run reports
`"verdict":"validator_unavailable"` and exits 2 — the missing required tool
is visible. After the cache is populated (for example with `wasm-tools`
1.251.0 obtained per `THIRD-PARTY-NOTICES.md`), the same command reports
`"ok":true,"verdict":"valid"` and exits zero.

## Acceptance

```sh
bash tests/acceptance/oci/verify.sh OUT
```

builds the native package, builds the image from it, verifies the identity
(labels versus the native inventory), records the host and container
architectures, inspects the layer count and the declared contents (only the
reviewed release files; no private checkout paths, no unapproved components),
and exercises both cache states. It writes `OUT/audit.txt` with the premise
and identity records plus `image-labels.json`, `image-layers.json`,
`image-contents.txt` and the two smoke logs.

## Limits

- The image ships the CLI and its declared documents only; the external
  components (blood, wasm-tools, Lean, clang/lld, wasmtime) are obtained per
  `THIRD-PARTY-NOTICES.md` and discovered from `/cache/bin` at run time.
- The smoke mounts the project and the cache as runtime-populated named
  volumes: a sandboxed daemon in its own mount namespace cannot see pane-side
  bind-mount sources, while the API copies the bytes into daemon-side
  volumes. On a standard host the same command works with plain bind mounts.
- Measured on Linux x86_64 (host and container amd64/linux); no other
  container architecture is claimed.
