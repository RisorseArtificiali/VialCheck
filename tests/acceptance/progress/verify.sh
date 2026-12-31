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
# Resume -> Progress and the measure module can compile and the mutated
# controls can import through LEAN_PATH.
mkdir -p "$work/lean-src"
for module in Ledger Effects Resume Progress Termination; do
    cp "$root/lean/Reference/$module.lean" "$work/lean-src/$module.lean"
done
(cd "$work/lean-src" && "$lean" -o Ledger.olean Ledger.lean)
(cd "$work/lean-src" && LEAN_PATH="$work/lean-src" "$lean" -o Effects.olean Effects.lean)
(cd "$work/lean-src" && LEAN_PATH="$work/lean-src" "$lean" -o Resume.olean Resume.lean)
(cd "$work/lean-src" && LEAN_PATH="$work/lean-src" "$lean" -o Progress.olean Progress.lean)
model() { "$lean" --run "$work/lean-src/Ledger.lean" "$@"; }

# --- both artifact paths under the same premises ---------------------------
expected=$(model charge 10 3)
actual=$("$evaluator" --vialcheck-bir "$output/bir/consume.bir" consume 10 3)
test "$expected" = "$actual"
expected=$(model charge 7 2)
actual=$("$evaluator" --vialcheck-bir "$output/bir/consume.bir" consume 7 2)
test "$expected" = "$actual"
# The timeout retry path consumes the same positive measure on the artifact.
expected=$(model charge 5 2)
actual=$("$evaluator" --vialcheck-bir "$output/bir/consume.bir" consume 5 2)
test "$expected" = "$actual"

wasm-tools parse "$root/tests/fixtures/progress/Terminal.wat" -o "$output/terminal.wasm"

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
expect_dispatch 1 0 10 0   # charge from the budget: measure drops to 7
expect_dispatch 3 0 7 5    # retry with positive cost: measure drops to 5
expect_dispatch 3 0 5 5    # timeout retry path: measure drops to 3
expect_dispatch 4 0 3 7    # rollback keeps the charges (measure unchanged)
expect_dispatch 5 1 3 7    # resumed branch reaches success after the reply

# A success without a positive result traps on both paths.
status=0
expected=$(model dispatch 5 0 3 7) || status=$?
if [ "$status" -ne 4 ] || [ "$expected" != "trap" ]; then
    echo 'the model did not refuse a success without a positive outcome' >&2
    exit 1
fi
status=0
actual=$("$wasmtime" run --invoke dispatch "$output/terminal.wasm" 5 0 3 7 2>"$work/success-err.txt") || status=$?
if [ "$status" -eq 0 ]; then
    echo 'wasm success did not require a positive outcome' >&2
    exit 1
fi
grep -Fq 'trap' "$work/success-err.txt"

# --- Lean progress and termination theorems --------------------------------
LEAN_PATH="$work/lean-src" "$lean" "$work/lean-src/Progress.lean" > "$output/audit-progress.txt"
(cd "$work/lean-src" && LEAN_PATH="$work/lean-src" "$lean" -o Termination.olean Termination.lean)
LEAN_PATH="$work/lean-src" "$lean" "$work/lean-src/Termination.lean" > "$output/audit-termination.txt"

# --- targeted controls: mutated models must fail their targeted property ---
for control in autoresume-model endless-rollback-model zero-cost-model; do
    status=0
    LEAN_PATH="$work/lean-src" "$lean" "$root/tests/fixtures/progress/controls/$control.lean" \
        > "$output/$control.log" 2>&1 || status=$?
    if [ "$status" -eq 0 ]; then
        echo "mutated model $control passed its targeted property" >&2
        exit 1
    fi
done

# --- audit ------------------------------------------------------------------
{
    echo "# Conditional progress and termination audit"
    echo "revision: $(cd "$root" && git rev-parse HEAD)"
    echo "original combined predecessor: 175b4a1803702d762c5ec8de2ca6863f68defd39 (tree"
    echo "  b7e97620548c0a821caa969cd93ed3a2c81d3f75, parents ca318bf (#30) and 8fd1a7f (#31) above 88b7a7d)"
    echo "scenario: suspended branch with one pending effect, a fair reply or timeout, and a"
    echo "  retry of positive cost; the reply and the timeout are removed together for the"
    echo "  stalled counter-trace"
    echo "premise -> property -> bound -> negative example:"
    echo "  fairness (a pending effect eventually receives a reply or a timeout) ->"
    echo "    progress_by_reply / progress_by_timeout -> one environmental event for a reply"
    echo "    resume, one retry cycle for an open branch with an active pending effect and"
    echo "    RetryCost <= available -> endless stale deliveries keep the outcome pending"
    echo "    (fairness premise exposed)"
    echo "  positive retry cost (RetryCost = 2 > 0) -> emission_measure_decreases -> the spent"
    echo "    total rises strictly within the budget bound, so positive-cost emissions are"
    echo "    bounded by the budget -> zero-cost-model control re-emits at zero cost and fails"
    echo "  absorbing rollback domain (rollback is terminal and absorbing) ->"
    echo "    rejected_absorbs_every_request (Terminal.lean) -> no measure movement without"
    echo "    progress -> endless-rollback-model control reopens the terminal and falls"
    echo "    outside the declared domain"
    echo "observed parts: BIR evaluator trace 4294967303, 4294967301, 4294967299;"
    echo "  wasmtime dispatch traces on the same request identifiers"
    echo "proved parts: progress_by_reply, progress_by_timeout, stalled_trace_exposes_premise,"
    echo "  emission_measure_decreases, retry_cost_positive, scenario termination and bound,"
    echo "  both-path ranking relations"
    echo "bir artifact: $output/bir/consume.bir sha256 $(shasum -a 256 "$output/bir/consume.bir" | cut -d' ' -f1)"
    echo "wasm artifact: $output/terminal.wasm sha256 $(shasum -a 256 "$output/terminal.wasm" | cut -d' ' -f1)"
    echo "compiler sha256: $(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["compiler_sha256"])' "$output/bir/capture.json")"
    echo "lean: $("$lean" --version)"
    echo "wasmtime: $("$wasmtime" --version)"
    echo
    cat "$output/audit-progress.txt"
    cat "$output/audit-termination.txt"
} > "$output/audit.txt"

echo "PROGRESS REFERENCE ACCEPTANCE VERIFIED"
