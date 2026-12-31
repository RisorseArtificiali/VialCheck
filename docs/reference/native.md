# Native release packaging

`packaging/native/build.sh` builds a versioned native archive of the vialcheck
CLI with its inventory, checksums, license and third-party notices. The
archive runs the README example on a clean host after the documented external
prerequisites are obtained. The decision on what ships stays with
[the policy decision table](policy.md); packaging never promotes evidence.

## Build

```sh
bash packaging/native/build.sh VERSION PLATFORM OUT_DIR
# e.g. bash packaging/native/build.sh 0.1.0 linux-x86_64 ./dist
```

- `linux-x86_64` builds the CLI on this host through the standard `build.sh`.
- `darwin-arm64` assembles the supported macOS package from
  `VIALCHECK_DARWIN_BIN`, a CLI binary built on a macOS arm64 host. Without
  it the builder exits 3 and identifies the required binary. A package
  assembled from a supplied binary records its provenance in
  `share/doc/DARWIN-PROVENANCE.txt`.

The acceptance verifier uses the actual host platform and checks the manifest
platform and binary format. It runs on x86_64 Linux and Apple Silicon macOS.
The macOS run needs `VIALCHECK_DARWIN_BIN` and `VIALCHECK_DARWIN_WASMTOOLS`,
a macOS arm64 `wasm-tools` binary for the README example.

```sh
VIALCHECK_DARWIN_BIN=/path/to/vialcheck-darwin-arm64 \
VIALCHECK_DARWIN_WASMTOOLS=/path/to/wasm-tools-darwin-arm64 \
    bash tests/acceptance/native/verify.sh OUT
```

On macOS the inventory inspects the Mach-O linked libraries with the native
`otool -L`; on Linux it uses `ldd`. The checksum, unlisted-file,
missing-notice and clean-install checks run in both paths.

The archive `vialcheck-VERSION-PLATFORM.tar.gz` and its `.sha256` checksum
land in `OUT_DIR`. The package contains `bin/vialcheck`, the README example
fixture (`share/vialcheck/examples/empty.wasm`), `LICENSE`,
`THIRD-PARTY-NOTICES.md`, `VERSION`, the install guide
(`share/doc/INSTALL.md`) and `inventory/` (`manifest.json` + `SHA256SUMS`).

## Install and run the README example

On a clean host, after obtaining the external prerequisites listed in
`share/doc/INSTALL.md` (the validate example itself needs none of them beyond
`wasm-tools`), extract the archive and run:

```sh
vialcheck-VERSION-PLATFORM/bin/vialcheck validate wasm \
    vialcheck-VERSION-PLATFORM/share/vialcheck/examples/empty.wasm
```

The validator prints `"verdict":"valid"` and exits zero.

## Inventory, checksums and notices

`packaging/notices.py inventory` hashes every package file into
`inventory/SHA256SUMS`, records the components (the CLI with its embedded
Lean, capture and policy assets; the blood `toml` dependency per
`package.lock`; the example fixture), the linked runtime libraries and the
required external components with their obtaining instructions.
`packaging/notices.py audit` re-verifies inside the extracted package:

- every file must be listed and match its recorded digest;
- `THIRD-PARTY-NOTICES.md` must be present and must name every required
  component;
- an unlisted file, a digest mismatch or a missing notice blocks the archive
  check with a distinct diagnostic.

## Acceptance

```sh
bash tests/acceptance/native/verify.sh OUT
```

The verifier builds the archive, audits it, installs it into a fresh
environment and runs the README example. It checks that the audit refuses a
changed digest, a missing notice, an unlisted library, a missing VERSION
file and a missing install guide.

## Qualification

The native packaging verifier passed for
`cf7ccd4a58c9c713d780af4b5a3d711a235a2580` on fresh hosted Ubuntu x86_64
and Apple Silicon machines. Both jobs built the archive, verified its
inventory and ran the installed README example. [Ubuntu run](https://github.com/maeste/VialCheck/actions/runs/53030317955/job/164204849912) · [Apple Silicon run](https://github.com/maeste/VialCheck/actions/runs/53030062873/job/164204006917)

## Limits

The inventory describes the files in the release archive and the libraries
linked by the packaged CLI. A compiler build-time SBOM and native capture
qualification are separate work.
