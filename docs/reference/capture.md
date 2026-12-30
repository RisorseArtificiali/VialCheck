VialCheck #9 capture guide (public)

Pinned compatible Blood compiler source commit: 73ee570cb60ec9e75c1a8ac42b35076f7a96a8bd

Prerequisites (user-provided): upstream Blood checkout, stock bootstrapping compiler, Python3, Clang, wasm-tools.

From repo root:
- set BLOOD_SOURCE to the upstream checkout
- set OUTPUT_EXECUTABLE="$out/paired-blood"
- set OUTPUT_STD_STORE="$out/std-store"
- run: bash runtimes/bir/build-evaluator.sh

`out` is an already existing absolute isolated temp root. The script builds the compiler and a fresh matching std store from the pinned staged source.

Then set:
- CAPTURE_COMPILER and BIR_EVALUATOR both to paired-blood
- CAPTURE_STD_STORE to the generated matching directory
- CAPTURE_CLANG to an absolute Clang path
- CAPTURE_COMPILER_SHA256 to the pinned expected digest

Run: bash tests/acceptance/capture/verify.sh

Evaluator command (use the original capture directory):
"$BIR_EVALUATOR" --vialcheck-bir "$dest/consume.bir" consume 10 3

Low-level exporter (built from frontends/blood):
blood --all-errors build --dev capture_cli.main -o "$out/capture"

The exporter takes: compiler, clang, store, source dir, package, profile, new dest, expected compiler digest, mandatory type data and any effect strings; positional, no option flags. It records one invocation per pair. Metadata is supplied by the caller, not inferred; the engine binary and compiler share one tool, but the BIR interpreter computes the actual independently from the WASM runtime.

Public reference budget: consume(10,3) returns 4294967303 on both profiles and Wasmtime. Negative CCall on an imported fixture exits 8 and names the function.

Guard against stale/mixed pairs with Python from the repo root; an independent byte digest verifies records and assumes trusted inputs provenance. Record limits: one export, u32 x2 and i64/u64, no inference claim. Mark native macOS pending.

Observed receipt (do not repeat private /tmp paths):
- compiler_sha256=b04680fde507c5e01b9ee773943af8b470eabaec4bcd53a3f91037e2112e4c77
- receipt_path=<isolated temp root>/run.fdKior
- ok: built capture_cli.main -> <receipt>/capture
- OK
- profile=minimal BIR=4294967303 WASM=4294967303
- minimal consume.bir sha256=0c02cad0a07e97f3b873c6b8080851a2986837663cc3c58a01150cab878829fd
- minimal consume.wasm sha256=5386813d7df1846089b53712e0b72f4ae2967f7e77c47b796f4478c26be987e3
- OK
- profile=production BIR=4294967303 WASM=4294967303
- production consume.bir sha256=0c02cad0a07e97f3b873c6b8080851a2986837663cc3c58a01150cab878829fd
- production consume.wasm sha256=ea3b2a43f6ba5e75e46e11847bb48edc9f945ac9bc4a5a3f04b92979936ce776
- PASS exact linked pairs

Warnings observed: --invoke with arguments/returns is experimental and may break in the future.

Native macOS remains pending.

## Replay a retained pair

Assume `CAPTURE_COMPILER`, `CAPTURE_CLANG`, `CAPTURE_STD_STORE`, `CAPTURE_COMPILER_SHA256` and `BIR_EVALUATOR` are already set, and run from the repo root.

```bash
fixture="$PWD/frontends/blood/examples/budget"
out="$(mktemp -d)"
(cd frontends/blood && blood --all-errors build --dev capture_cli.main -o "$out/capture")
dest="$out/minimal"
"$CAPTURE_COMPILER" "$CAPTURE_CLANG" "$CAPTURE_STD_STORE" "$fixture" budget minimal "$dest" "$CAPTURE_COMPILER_SHA256" "(u32,u32) to u64"
python3 frontends/blood/validate_capture.py "$dest" "$CAPTURE_COMPILER" "$fixture"
"$BIR_EVALUATOR" --vialcheck-bir "$dest/consume.bir" consume 10 3
wasmtime run --invoke consume "$dest/consume.wasm" 10 3
```

Both the evaluator and wasmtime return `4294967303` when qualified. The retained pair under `dest` is the minimal capture produced for the fixture; public acceptance uses a scratch directory rather than the retained pair.
