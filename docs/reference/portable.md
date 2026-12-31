# Portable proof bundles

A portable bundle is a directory that carries an issue 49 evidence bundle —
`bundle.json` and its `members/` — plus `portable.json` (the portable
inventory), `SHA256SUMS` (the digest inventory) and the exclusion records.
It can be copied anywhere and verified with the normal CLI, outside the
producer checkout. `src/bundle/portable.blood` implements the layer; the
evidence semantics stay in the [bundle](../user-guide/independent-verification.md)
command.

## Pack

```sh
vialcheck bundle create PROJECT GRAPH PROPERTY TARGET BUNDLE_DIR
vialcheck bundle portable pack BUNDLE_DIR BUNDLE_DIR/bundle-excludes.json PORTABLE_DIR REVISION
```

Pack copies every bundle member with an exact-byte re-digest, writes
`portable.json` (the included files with roles and digests, the explicit
exclusions with their reasons, the declared external inputs and the notices
reference), and writes `SHA256SUMS`. The exclusion list is explicit: a
restricted file is recorded with its reason and never copied. External tools
stay externally resolved — their digests are recorded, their bytes are not.

The source manifest paths are validated at pack time: an absolute path or a
`..` segment refuses the pack.

## Check and replay

```sh
vialcheck bundle portable check PORTABLE_DIR
vialcheck bundle check PORTABLE_DIR
```

`portable check` refuses, with exit 2 and a distinct diagnostic, a missing
mandatory file (`portable.json`, `bundle.json`, any member, `SHA256SUMS`),
an incomplete digest or member inventory, a digest mismatch, an unsafe manifest
path (absolute or containing `..`), or a portable `external_inputs` list that differs from the source bundle's
`external_tools`. Each declaration keeps its name, digest, obtaining note
and source order. The included entries match the source manifest and every
source member in order. `SHA256SUMS` records every included entry.
`bundle check` on the portable directory then reproduces the minimal bundle
verdict: the recipient replay needs only the copied bundle and the declared
external inputs, obtained separately.

## Input classes (2.6-12)

- **included**: the manifest, the trust graph, the root artifact and every
  selected node's evidence — carried with exact digests.
- **excluded**: recorded with a reason, never copied.
- **externally resolved**: the declared tools (`external_inputs`) — digest
  and obtaining note recorded, bytes obtained by the recipient per
  `THIRD-PARTY-NOTICES.md` of the distribution.

## Acceptance

```sh
bash tests/acceptance/portable/verify.sh OUT
```

runs the focused regression (`tests/bundle/portable.sh`: missing mandatory
file, incomplete inventory, digest mismatch and unsafe path each refuse; the restricted snapshot
stays outside), then packs a bundle, copies it outside the producer checkout,
reproduces the minimal verdict field for field and checks the inventory
classes.

## The recipient checker procedure

The replay runs ONE checker procedure for every case:

1. The checker command is resolved: a bare name (for example `lean`) is
   resolved from `PATH` to its installed location, retaining the installed
   runtime layout; a path is used as supplied.
2. The resolved executable is hashed and compared against the digest
   recorded for the Lean checker in the inventory's external inputs. A
   missing declaration or a digest mismatch refuses the replay with exit 3
   and the exact diagnostic (`external input missing: ...` or
   `external input digest mismatch: ...`) — no replay runs.
3. Only then does the kernel replay compile the bundled specification with
   the bundled replay source and check the receipt's statement against its
   proof symbol, recording `kernel_replay: accepted|rejected` as evidence.

The same procedure checks the matching executable and the refusal cases.
The verifier exercises removal, digest changes, and duplicate replacement
on separate copies of the manifest. It also checks that a different
executable is refused against the intact bundle before replay.

## Limits

- The digest inventory covers the included files; enumerating arbitrary
  extra files inside a bundle directory is a packaging-side concern and is
  covered by the explicit exclusion list and the shell fixture.
- The portable layer verifies bytes and bindings; it does not re-run proofs.
  The recipient obtains the declared tools and follows
  `docs/user-guide/independent-verification.md` for the full replay.
- One specification digest and one target per bundle, as in issue 49.
