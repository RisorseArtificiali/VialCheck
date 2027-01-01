# Incremental correctness and daily latency (#38)

Status: **correctness, failure controls, pilot/observability and the
fail-closed reference preflight complete on this base.** The quiet
reference-host measurement itself is deferred by the owner to
[#109](https://github.com/RisorseArtificiali/VialCheck/issues/109) —
**criterion 2.4-11 qualification is deferred by owner decision**, and this
issue claims **no confirmed limit as measured or met**: the seven
end-to-end limits are owner-confirmed as LIMITS, not as results.

## Harness

`benchmarks/performance/incremental.sh` drives the actual #36 cache through
the built CLI on the public tactics proof project (the same toy-ledger
semantics the E5 workload objects use). Three modes:

- **correctness** — cold / unchanged / localized-edit / unrelated pairs.
  Every cached-flow verdict is compared with a clean `--no-cache` run of the
  same sample; the count of invalid reuses must be zero. The localized edit
  (a changed specification) must invalidate; the disjoint goal must stay
  served. Failed samples are preserved in the emitted rows.
- **controls** — a seeded invalid reuse: the cached payload of a proved goal
  is rewritten to a divergent verdict *with an internally consistent payload
  digest*, so only the clean-versus-incremental comparison can catch it; and
  a divergent-verdict scenario through a changed specification. Both must be
  detected; a blocking outcome fails qualification regardless of latency.
- **latency** — a pilot: raw wall times (3 samples, medians) for cold,
  unchanged (cache hit) and clean (`--no-cache`) runs, the cache and CLI
  bundle sizes, and the exact resource identity (CPU, memory, arch, kernel).
  Every report carries the environment blocker and the PILOT ONLY scope.

## Observed (this host, single-run medians)

- cold ≈ 3.3–3.6 s (a full Lean driver run), unchanged ≈ 3–4 ms (a served
  cache hit — a ~1000× reduction on this workload), clean ≈ 3.3 s,
  localized ≈ 1.0 s (invalidation + one recomputation). Cache ≈ 3 KB per
  entry; CLI bundle ≈ 4.2 MB. Resources recorded in `latency.json`.
- The tampered-entry control: clean `proved` vs cached-after-tamper `open`
  — **detected**, invalid reuse blocked. The changed-spec pair agrees
  (`invalid`/`invalid`) — no divergent verdict from the cache itself.

## Blocker (recorded, per the deviation protocol)

- Expected: latency, reuse, time reduction and automation measured against
  owner-confirmed limits on the declared workloads under the calibration
  protocol (reference workstation, quiet resource bounds, P95 from a stable
  sample protocol).
- Observed: this execution environment is a shared loaded host (load
  average ≈ 8–40 during the session); the reference workstation and quiet
  bounds are unavailable. The pilot records raw single-run medians and the
  resource identity instead.
- Smallest required decision: schedule the calibrated measurement on the
  reference workstation (or a quiet equal) to turn the pilot numbers into a
  qualification; the correctness legs are already machine-independent and
  green.

## Procedure

Prerequisites: blood 0.0.26 (with `BLOOD_STD_STORE`), Lean 4 (`LEAN`,
default `lean`).

```sh
bash tests/acceptance/performance/verify.sh
```

## Limits

- The latency leg is pilot scope only; reuse/time-reduction figures are
  workload-specific single-run observations, not P95 qualifications.
- The automation split (deterministic vs assisted completions) has no
  assisted samples on this workload: every recorded completion is
  deterministic (manual proof, kernel-checked).
- End-to-end verification latency remains unavailable upstream (the E5
  workload declares it under development).

## Calibrated input replay (checkpoint)

`benchmarks/performance/replay_baseline.py` (no measurement run) verifies the
E5 calibration inputs and replays the raw percentiles: fixture digests
(Workloads.lean, workloads.json), the five-sample Lean-only workload
contract with end_to_end declared unavailable, the toolchain identity (Lean
4.36.0 commit 611c117b), the reference-host resources (AMD Ryzen AI Max+
395 reference workstation; hosted ubuntu-24.04 profile), a recomputation of
the nearest-rank P95 from the raw samples (exactly the recorded values),
verbatim preservation of unavailable and invalid samples, and the seven
thresholds the owner confirmed after E5. The report retains the historical
E5 decision separately. The quiet-host measurements remain in
[follow-up #109](https://github.com/RisorseArtificiali/VialCheck/issues/109).
The public verifier runs this replay and the synthetic reference-host
refusal tests before the pilot.

## Reference-workstation run readiness

`benchmarks/performance/reference_run.sh MODE ROOT OUTDIR [--force-host]`
makes the reference run turnkey, refusal-safe and — once every gate passes —
orchestrated:

- **Hard gates, each a refusal (exit 2 with the reason)**: a fixture digest
  mismatch (`workloads.json`, `Workloads.lean`), a missing Lean, a wrong
  Lean version (not 4.36.0) or commit (not `611c117b…`), an unsupported
  arch/OS (not x86_64 Linux), a host CPU that is neither the pinned E5
  receipt reference (`AMD Ryzen AI Max+ 395`, exactly as recorded) nor an
  APPROVED entry in `benchmarks/performance/equivalents.json`, or a
  non-quiet load average — **including when an equivalent is selected**.
- **Modes**: `check` verifies and records readiness; `commands` additionally
  prints the exact runnable command list (hidden on any refusal); `run`
  actually orchestrates the measurement legs in order (measure.py into
  `OUT/reference.json`, then the raw-percentile replay) — only after every
  gate passes; **`selftest` runs the SYNTHETIC refusal suite only** (crafted
  observations trip each gate: bad digest, wrong version, wrong commit, no
  Lean, bad arch, undeclared CPU, non-quiet reference, non-quiet
  equivalent — plus the clean reference-and-quiet case that must pass).
  Synthetic tests touch no product input persistently and run no timing.
- Equivalents are owner-approved only: the recorded E5 `ubuntu-24.04`
  profile (`AMD EPYC 9V45`) is listed but marked **not yet approved**.

Readiness on the current shared host: all digests and the Lean identity
match; the host (`i9-13950HX`) is neither the reference nor an approved
equivalent — measurements refused. The single missing prerequisite remains
**access to the declared reference host (quiet at run time), plus the
owner's approval of the seven provisional end-to-end limits and of any
equivalent**. No shared-host timing samples exist; calibration and latency
claims stay pending.

## Scope closure and deferral

- **2.4-10 (correctness + zero invalid reuses)** — complete and verified by
  the public verifier on this base: every incremental verdict equals the
  clean `--no-cache` one across cold/unchanged/localized/unrelated pairs;
  the seeded invalid-reuse and divergent-verdict controls are detected and
  blocking.
- **2.4-11 (limits on the declared workloads)** — the limits are
  **owner-confirmed as thresholds**; the measurement that would qualify
  against them is **deferred by the owner to #109** (quiet reference host).
  Nothing here asserts any limit was measured or met; the pilot numbers
  below are explicitly non-qualifying observations from a shared host.
- **2.4-12 (resources, cache/bundle sizes, interventions, failures, sample
  identities)** — recorded by the pilot report and the readiness reports:
  exact host identity, cache and CLI bundle sizes, the environment
  blocker, preserved failed samples and per-stage sample identities.
- **Failure controls** — the invalid-reuse seed (a divergent verdict under a
  consistent payload digest) and the changed-spec divergent-verdict case
  are separate blocking controls in the public verifier.
- **Reproducible pilot/observability** — `incremental.sh` emits per-case
  receipts and machine-readable JSON per leg; `replay_baseline.py` replays
  the recorded raw percentiles exactly.
- **Fail-closed reference preflight** — `reference_run.sh` refuses on
  invalid digest, wrong/missing Lean version or commit, unsupported
  arch/OS, undeclared host, or non-quiet load (including a forced
  equivalent); commands print only after every gate passes; `run`
  orchestrates the approved legs; the `selftest` synthetic suite covers
  every refusal without timing.
