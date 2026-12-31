#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
compiler=${CAPTURE_COMPILER:?set CAPTURE_COMPILER to the paired compiler}
clang=${CAPTURE_CLANG:?set CAPTURE_CLANG}
store=${CAPTURE_STD_STORE:?set CAPTURE_STD_STORE}
lean=${LEAN:-lean}
wasmtime=${WASMTIME:-wasmtime}
output=${1:-$(mktemp -d)}
unset PYTHONOPTIMIZE
mkdir -p "$output"
output=$(cd -- "$output" && pwd)
# The capture build runs under "env -i PATH=<CAPTURE_CLANG dir>:/usr/bin:/bin";
# wasm-ld must resolve there or the inner build fails silently with exit 10.
if ! env -i PATH="$(dirname -- "$clang"):/usr/bin:/bin" sh -c 'command -v wasm-ld >/dev/null 2>&1'; then
    echo 'wasm-ld is not visible to the capture clean environment (PATH=<CAPTURE_CLANG dir>:/usr/bin:/bin).' >&2
    echo 'Put wasm-ld beside CAPTURE_CLANG or on /usr/bin; see docs/reference/capture.md for split installations.' >&2
    exit 10
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

cp -R "$root/frontends/blood" "$work/frontend"
cp -R "$root/frontends/blood/examples/budget" "$work/source"
(cd "$work/frontend" && blood --all-errors build --dev capture_cli.main -o "$work/capture")
digest=$(shasum -a 256 "$compiler" | cut -d' ' -f1)
"$work/capture" "$compiler" "$clang" "$store" "$work/source" budget minimal "$output/bir" "$digest" "(u32,u32) to u64" > "$output/bir-capture.log"
evaluator=$compiler

# The reference modules, copied flat so the import chain Ledger -> Effects ->
# Resume can compile and the mutated controls can import through LEAN_PATH.
mkdir -p "$work/lean-src"
for module in Ledger Effects Resume; do
    cp "$root/lean/Reference/$module.lean" "$work/lean-src/$module.lean"
done
(cd "$work/lean-src" && "$lean" -o Ledger.olean Ledger.lean)
(cd "$work/lean-src" && LEAN_PATH="$work/lean-src" "$lean" -o Effects.olean Effects.lean)
model() { "$lean" --run "$work/lean-src/Ledger.lean" "$@"; }

# --- ordered emission traces on the BIR path -------------------------------
expected=$(model charge 10 3)
ordered_first=$("$evaluator" --vialcheck-bir "$output/bir/consume.bir" consume 10 3)
test "$expected" = "$ordered_first"
expected=$(model charge 7 2)
ordered_second=$("$evaluator" --vialcheck-bir "$output/bir/consume.bir" consume 7 2)
test "$expected" = "$ordered_second"
# Swapping two distinct requests keeps the final value on the artifact path.
expected=$(model charge 10 2)
swapped_first=$("$evaluator" --vialcheck-bir "$output/bir/consume.bir" consume 10 2)
test "$expected" = "$swapped_first"
expected=$(model charge 8 3)
swapped_second=$("$evaluator" --vialcheck-bir "$output/bir/consume.bir" consume 8 3)
test "$expected" = "$swapped_second"

# --- ordered emission traces on the WASM path ------------------------------
wasm-tools parse "$root/tests/fixtures/effects/Terminal.wat" -o "$output/terminal.wasm"

expect_dispatch() {
    local expected status=0
    expected=$(model dispatch "$1" "$2" "$3" "$4") || status=$?
    if [ "$status" -ne 0 ]; then
        echo "model dispatch $* unexpectedly refused (exit $status)" >&2
        exit 1
    fi
    actual=$("$wasmtime" run --invoke dispatch "$output/terminal.wasm" "$1" "$2" "$3" "$4" 2>"$work/dispatch-err.txt")
    test "$expected" = "$actual"
}
expect_dispatch 1 0 10 0   # recorded charge 3 from the budget: available 7
expect_dispatch 3 0 7 5    # second recorded request (cost 2): available 5
expect_dispatch 3 0 10 0   # swapped trace, first request: available 8
expect_dispatch 1 0 8 3    # swapped trace, second request: available 5
expect_dispatch 2 0 7 3    # restore keeps the checkpoint on the resumed branch

# --- Lean effect ordering, suspension and response identity ----------------
LEAN_PATH="$work/lean-src" "$lean" "$work/lean-src/Effects.lean" > "$output/audit-effects.txt"
LEAN_PATH="$work/lean-src" "$lean" "$work/lean-src/Resume.lean" > "$output/audit-resume.txt"

# --- targeted controls: mutated models must fail their targeted property ---
for control in stale-model duplicate-model reorder-model; do
    status=0
    LEAN_PATH="$work/lean-src" "$lean" "$root/tests/fixtures/effects/controls/$control.lean" \
        > "$output/$control.log" 2>&1 || status=$?
    if [ "$status" -eq 0 ]; then
        echo "mutated model $control passed its targeted property" >&2
        exit 1
    fi
done

# --- audit ------------------------------------------------------------------
{
    echo "# Effect order, suspension and response identity audit"
    echo "revision: $(cd "$root" && git rev-parse HEAD)"
    echo "scenario: branch 1 emits the charge (identity 1, cost 3, sequence 1), branch 1 is"
    echo "  abandoned, branch 2 becomes active while suspended and emits the retry request"
    echo "  (identity 2, cost 2, sequence 2), the late reply of branch 1 arrives and is refused,"
    echo "  the protocol restarts, the active reply is delivered twice and accepted once"
    echo "environmental premises: reply delivery timing and order come from the environment;"
    echo "  the durable record is the whole effect state (ledger, active branch, next sequence,"
    echo "  pending relation); abandoned branches keep their recorded emissions"
    echo "observed parts: BIR evaluator trace $ordered_first then $ordered_second, swapped trace"
    echo "  $swapped_first then $swapped_second, wasmtime dispatch traces on the same request ids"
    echo "proved parts: pending relation carries branch and sequence identifiers, ordered"
    echo "  emission appends, unmatched replies change nothing, acceptance resumes exactly"
    echo "  once, swapping two distinct requests keeps the final value, restart preserves"
    echo "  delivery, ordered traces match both artifact paths"
    echo "bir artifact: $output/bir/consume.bir sha256 $(shasum -a 256 "$output/bir/consume.bir" | cut -d' ' -f1)"
    echo "wasm artifact: $output/terminal.wasm sha256 $(shasum -a 256 "$output/terminal.wasm" | cut -d' ' -f1)"
    echo "compiler sha256: $(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["compiler_sha256"])' "$output/bir/capture.json")"
    echo "lean: $("$lean" --version)"
    echo "wasmtime: $("$wasmtime" --version)"
    echo
    cat "$output/audit-effects.txt"
    cat "$output/audit-resume.txt"
} > "$output/audit.txt"

echo "EFFECTS REFERENCE ACCEPTANCE VERIFIED"
