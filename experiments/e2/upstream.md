# E2 upstream notes

## Reduced stock capture capability request
Request only the capture capability needed for the study probe: an explicit
`BLOOD_CAPTURE_BIR` (or equivalent) request that emits a BIR artifact for the
requested build. Do not request broader stock capture behavior.

## Safe unsupported-capability behavior
When capture is requested but unavailable, the compiler must fail with a
nonzero exit code and a machine-readable unsupported diagnostic (e.g. JSON
`{"ok":false,"error":"unsupported_capability","capability":"capture_bir",...}`).
The observed legacy stock behavior returned zero with no BIR artifact, which
callers must reject. A zero return is not evidence that capture occurred.

## Metadata origins
Record metadata origins as observed in the verified checkout; do not invent
provenance. Type/effect metadata ownership must be explicit: the compiler
owns the emitted type/effect metadata, and the study records only what the
verified checkout emits.

## Byte-equivalence patch retirement checks
Retire the patch only after stock and instrumented WASM SHA-256 match within
each profile (minimal and production). New clean equivalence/capability
controls must be added before retirement.

## Verified observations
Acceptance checkout verified study probe on stock and instrumented Blood
0.0.26 store #3f21228b. Within each profile minimal and production, stock and
instrumented WASM SHA-256 equal. Stock with BLOOD_CAPTURE_BIR returned zero
but did not produce BIR; instrumented returned zero and produced a BIR in the
tested control.

## Recovery vs feature implementation
Recovery is not feature implementation. A zero return is not evidence that
capture occurred.

## Upstream pairing
Automatic upstream pairing is absent when capture is missing.
