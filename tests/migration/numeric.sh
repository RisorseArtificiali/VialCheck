#!/bin/bash

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$repo_root"

: "${CAPTURE_COMPILER:?CAPTURE_COMPILER is required}"
: "${CAPTURE_STD_STORE:?CAPTURE_STD_STORE is required}"
: "${CAPTURE_CLANG:?CAPTURE_CLANG is required}"
: "${CAPTURE_COMPILER_SHA256:?CAPTURE_COMPILER_SHA256 is required}"
: "${WASMTIME:?WASMTIME is required}"
: "${ENDIVE_JARS:?ENDIVE_JARS is required}"

compiler="$CAPTURE_COMPILER"
store="$CAPTURE_STD_STORE"
clang="$CAPTURE_CLANG"
digest="$CAPTURE_COMPILER_SHA256"
wasmtime="$WASMTIME"
jars="$ENDIVE_JARS"

actual_digest="$(shasum -a 256 "$compiler" | cut -d' ' -f1)"
if [[ "$actual_digest" != "$digest" ]]; then
  echo "compiler digest mismatch: expected $digest, got $actual_digest" >&2
  exit 1
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT



mkdir "$work/captures"
(cd frontends/blood && blood --all-errors build --dev capture_cli.main -o "$work/exporter")
source="$repo_root/frontends/blood/examples/budget"
for profile in minimal production; do
  "$work/exporter" "$compiler" "$clang" "$store" "$source" budget "$profile" "$work/captures/$profile" "$digest" '(u32,u32) to u64'
  python3 frontends/blood/validate_capture.py "$work/captures/$profile" "$compiler" "$source" "$profile"
done
sh runtimes/endive/build.sh "$work/endive" "$jars"
python3 tests/migration/numeric.py "tests/fixtures/migration/case-index.json" "$work/captures" "$compiler" "$wasmtime" "$work/endive/endive-call"
