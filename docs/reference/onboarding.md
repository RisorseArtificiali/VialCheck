# Onboarding verifier

Run from a clean checkout with Git, make, Python 3 and the pinned native Blood and wasm-tools prerequisites in the [root README](../../README.md#requirements).

```sh
bash tests/acceptance/onboarding/verify.sh
```

Pass a separate output directory as the first argument to retain the logs in a chosen location. The verifier records the revision, native platform and exact tool versions. It executes the marked README install, example and replay blocks from a tracked source copy with a fresh HOME. It checks the local file links in the README and onboarding guides.

The valid module returns exit 0. The truncated module returns exit 1 before the example restores the valid bytes and replays the same command. With a PATH that contains the installed CLI alone, validation returns `validator_unavailable` and exit 2. Adding the pinned wasm-tools back to that PATH restores exit 0.

The output directory contains the README transcript, the missing-tool and recovered JSON envelopes, and the revision and platform record. A successful run qualifies this exercise on the host recorded by the verifier. The [native package](native.md) and [release rehearsal](release.md) guides
cover the separate distribution checks for contributors ready to rehearse a
candidate. Onboarding verifies the README workflow, while the rehearsal
records the artifact inventory, check receipts and approval status.

## Platform evidence

The README workflow passed independent Linux x86_64 review, including the
unprivileged installation, all documented validation verdicts, a missing
validator and its recovery, and a successful replay after replacing the
invalid module. Both ordinary and symlinked temporary roots passed.

After four attempts, successful source onboarding on Apple Silicon remains
unmeasured and the owner moved it to [follow-up #113](https://github.com/RisorseArtificiali/VialCheck/issues/113). The
source-root fix was verified on Linux. Native release packaging has
separate platform evidence in [Native release packaging](native.md).
