# VialCheck pinned Blood toolchains

VialCheck pins a native Blood executable for a project. A pin is a JSON document supplied before install; the candidate is a user-provided native Blood executable. The software verifies the version, native host and bytes. Capability observations come from qualification, not certification.

Commands:
- vialcheck doctor [PROJECT]
- vialcheck toolchain list [PROJECT]
- vialcheck toolchain install PIN_JSON CANDIDATE [PROJECT]
- vialcheck toolchain update PIN_JSON CANDIDATE [PROJECT]

Records active selection in .vialcheck/active.json and binaries under .vialcheck/toolchains/DIGEST/blood. On interrupted stage or wrong digest the old working installation remains.

Run: bash tools/blood/qualify.sh STOCK INSTRUMENTED INSTRUMENTED_STD_STORE to verify byte equivalence during both minimal and production builds. Use environment BLOOD_STD_STORE for stock and BLOOD_CC for bootstrap Clang. Both profiles matched in Linux with only isolated instrumented tool producing BIR. Use existing runtimes/bir/build-evaluator.sh to produce matching compiler and store for new toolchain (already on main, avoid copying duplicate patch).

Native Apple Silicon qualification is tracked separately.

Example:
  vialcheck doctor .
  vialcheck toolchain list .
  vialcheck toolchain install pin.json ./blood .
  vialcheck toolchain update pin.json ./blood .

Schema: https://vialcheck.dev/schemas/toolchain-lock-v1.json
