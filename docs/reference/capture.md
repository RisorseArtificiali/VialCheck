# Blood artifact capture

This guide covers one supported public fixture: the Blood package budget. The caller supplies the type and effect metadata; the tool does not infer it.

## Prepare the capture tools

Set `BLOOD_SOURCE` and `CAPTURE_CLANG` to absolute paths, then:

```sh
export BLOOD_SOURCE CAPTURE_CLANG
out="$(mktemp -d)"
export OUTPUT_EXECUTABLE="$out/paired-blood"
export OUTPUT_STD_STORE="$out/std-store"
bash runtimes/bir/build-evaluator.sh
```

Then set:

```sh
export CAPTURE_COMPILER="$OUTPUT_EXECUTABLE"
export BIR_EVALUATOR="$OUTPUT_EXECUTABLE"
export CAPTURE_STD_STORE="$OUTPUT_STD_STORE"
export CAPTURE_COMPILER_SHA256="$(shasum -a 256 "$CAPTURE_COMPILER" | cut -d' ' -f1)"
bash tests/acceptance/capture/verify.sh
```

Prerequisites: Python 3, bootstrap Blood, Clang, wasm-tools, Wasmtime, shasum, and pinned Blood source commit `73ee570cb60ec9e75c1a8ac42b35076f7a96a8bd`.

The exporter builds inside a clean environment (`env -i`) whose `PATH` is only
`<directory of CAPTURE_CLANG>:/usr/bin:/bin`. Blood starts `wasm-ld` by name
during the WASM link, so `wasm-ld` must resolve inside that PATH. Check it the
same way before capturing:

```sh
env -i PATH="$(dirname -- "$CAPTURE_CLANG"):/usr/bin:/bin" sh -c 'command -v wasm-ld'
```

If Clang and `wasm-ld` are installed separately (for example an `lld` build
that also needs `LD_LIBRARY_PATH`), create a directory containing `clang` and
either a `wasm-ld` copy or a wrapper script that exports the loader path, and
point `CAPTURE_CLANG` at the `clang` in that directory. A missing `wasm-ld`
surfaces as capture exit 10 with no compiler output.

## Measured results

Both profiles produce `4294967303` on Linux x86_64.

- compiler_sha256=`b04680fde507c5e01b9ee773943af8b470eabaec4bcd53a3f91037e2112e4c77`
- minimal consume.bir sha256=`0c02cad0a07e97f3b873c6b8080851a2986837663cc3c58a01150cab878829fd`
- minimal consume.wasm sha256=`5386813d7df1846089b53712e0b72f4ae2967f7e77c47b796f4478c26be987e3`
- production consume.bir sha256=`0c02cad0a07e97f3b873c6b8080851a2986837663cc3c58a01150cab878829fd`
- production consume.wasm sha256=`ea3b2a43f6ba5e75e46e11847bb48edc9f945ac9bc4a5a3f04b92979936ce776`

Unsupported `op=CCall function=imported:budget.consume` exits with status 8 and names the function.

Native Apple Silicon capture is pending.

## Replay a retained pair

Assume `CAPTURE_COMPILER`, `CAPTURE_CLANG`, `CAPTURE_STD_STORE`, `CAPTURE_COMPILER_SHA256` and `BIR_EVALUATOR` are already set, and run from the repo root.

```bash
fixture="$PWD/frontends/blood/examples/budget"
out="$(mktemp -d)"
(cd frontends/blood && blood --all-errors build --dev capture_cli.main -o "$out/capture")
dest="$out/minimal"
"$out/capture" "$CAPTURE_COMPILER" "$CAPTURE_CLANG" "$CAPTURE_STD_STORE" "$fixture" budget minimal "$dest" "$CAPTURE_COMPILER_SHA256" "(u32,u32) to u64"
python3 frontends/blood/validate_capture.py "$dest" "$CAPTURE_COMPILER" "$fixture" minimal
"$BIR_EVALUATOR" --vialcheck-bir "$dest/consume.bir" consume 10 3
wasmtime run --invoke consume "$dest/consume.wasm" 10 3
```

Both the evaluator and wasmtime return `4294967303` when qualified. The retained pair under `dest` is the minimal capture produced for the fixture; public acceptance uses a scratch directory rather than the retained pair.

To switch profile, set `dest="$out/production"` and pass `production` as the profile argument to the exporter and validator.
