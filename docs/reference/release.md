# Release rehearsal

The rehearsal builds and inspects a versioned candidate without publishing
anything. The source revision and archive version are separate inputs.
The decision records checked artifacts, failed gates, outstanding evidence
and the owner approval for that exact revision and version.

## Rehearse a candidate

Use a clean Linux x86_64 checkout, Python 3.12 or newer, the pinned Blood and
wasm-tools releases, and the optional tools documented by each gate.
For local OCI and offline checks use the authorized Docker runtime. Use
[the paired capture prerequisites](capture.md) and [the toolchain
qualification inputs](tools.md) for proof replay and differential checks.

```sh
revision=$(git rev-parse HEAD)
version=0.9.0-rehearsal
python3 packaging/release/rehearsal.py rehearse OUT "$revision" "$version"
```

Choose an empty output directory. The tool verifies that the checkout
matches the requested full Git SHA. It runs the available gates through
their public verifiers and preserves the exact argument vector, exit code,
log and log digest in `OUT/deep-checks/report.json`. A tool that is absent
produces an unavailable record with its prerequisite. A tool that ran and
found a problem produces a failed record. The toolchain gate receives the
actual absolute stock compiler, instrumented compiler and instrumented
standard-store paths. For a separately staged matched pair, set
`TOOLCHAIN_STOCK_COMPILER` to an executable named `blood` and
`TOOLCHAIN_STOCK_STD_STORE` to its matching store. Set
`TOOLCHAIN_INSTRUMENTED_COMPILER` and `TOOLCHAIN_INSTRUMENTED_STD_STORE`
when the instrumented inputs differ from the capture toolchain. These
overrides apply only to the tools gate. The differential gate uses the
paired capture tools, Wasmtime and Endive when provided.

The versioned inventory records the Linux native archive and its shipped
inventory, a local OCI image export, a portable WASM proof bundle and
release notes. A missing artifact gets an unavailable record and reason.
Available artifacts are hashed and carry adjacent checksum files. The
decision also reads the embedded native version and OCI candidate identity.
The OCI image is built from the rehearsal's exact native archive with
candidate version, revision and binary identity labels. Nothing is pushed to a
registry. Native packaging evidence on Apple Silicon is maintained in
[the native packaging guide](native.md).

## Inspect and reproduce the decision

```sh
bash packaging/release/verify.sh OUT "$revision" "$version"
```

The decision tool checks the inventory and receipt files without changing
them and writes `OUT/decision.json`. It exits zero when it writes a
decision. Inspect `status`, `causes`, `outstanding` and
`qualification_complete` to distinguish a blocked decision, an incomplete
dry run and complete rehearsal evidence. Missing or malformed evidence,
a changed digest, a wrong revision or version, and a failed mandatory
check prevent an unblocked decision. An unavailable gate appears explicitly
in `outstanding`.

The owner approval, when supplied, is a separate
`OUT/approval/release-approval.json` record with `approver`, `decision`,
`revision` and `version` fields. The decision must be `approved` and both
identity fields must match the candidate. A rehearsal does not create that
record. `publish` is always false, including when qualification is
complete.

The performance pilot, baseline and watch checks, and agent repair protocol
run as available. Quiet-host performance qualification remains in
[follow-up #109](https://github.com/RisorseArtificiali/VialCheck/issues/109);
the actual blind agent executions remain in
[follow-up #110](https://github.com/RisorseArtificiali/VialCheck/issues/110).
Their unavailable results keep qualification incomplete.

## Acceptance and CI drafts

```sh
bash tests/acceptance/release/verify.sh OUT
```

The entry point exercises the decision controls and performs a measured
rehearsal, with each gate keeping its own receipt. Append `decision-only`
for the synthetic controls without building artifacts or starting Docker.

Both workflow drafts use an explicit revision and version, check out the
same revision passed to the shared report producer, and stay
dispatch-only. Schedules are commented out. The release rehearsal records
its artifacts and decision together. The deep-check rehearsal records the
same check-report contract without assembling release artifacts. The
`release-approval` environment remains separate, and its publication step
is inert. No workflow creates a tag, pushes an image, or publishes a release.
