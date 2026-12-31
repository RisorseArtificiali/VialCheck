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

# The reference modules, copied flat so the import chain Ledger -> History ->
# Rollback can compile and the mutated controls can import through LEAN_PATH.
mkdir -p "$work/lean-src"
for module in Ledger History Rollback; do
    cp "$root/lean/Reference/$module.lean" "$work/lean-src/$module.lean"
done
(cd "$work/lean-src" && "$lean" -o Ledger.olean Ledger.lean)
(cd "$work/lean-src" && LEAN_PATH="$work/lean-src" "$lean" -o History.olean History.lean)
model() { "$lean" --run "$work/lean-src/Ledger.lean" "$@"; }

# --- positive relation to the BIR charge primitive -------------------------
expected=$(model charge 10 3)
actual=$("$evaluator" --vialcheck-bir "$output/bir/consume.bir" consume 10 3)
test "$expected" = "$actual"
expected=$(model charge 7 2)
actual=$("$evaluator" --vialcheck-bir "$output/bir/consume.bir" consume 7 2)
test "$expected" = "$actual"
# Replaying the recorded charge keeps the balance: reconstruction reverses nothing.
test "$(model retransmit 7)" = "7"

# --- positive relation to the WASM terminal dispatch -----------------------
wasm-tools parse "$root/tests/fixtures/replay/Terminal.wat" -o "$output/terminal.wasm"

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
expect_dispatch 1 0 10 0   # recorded charge from the budget: checkpoint available 7
expect_dispatch 2 0 7 3    # restore path keeps available 7
expect_dispatch 3 0 7 5    # continuation retry on the restored branch: available 5
expect_dispatch 4 0 5 5    # rollback keeps the charge
expect_dispatch 5 1 5 5    # success after a positive outcome
expect_dispatch 6 0 5 5    # rejection keeps the balance

# A success without a positive result traps on both paths.
status=0
expected=$(model dispatch 5 0 5 5) || status=$?
if [ "$status" -ne 4 ] || [ "$expected" != "trap" ]; then
    echo 'the model did not refuse a success without a positive outcome' >&2
    exit 1
fi
status=0
actual=$("$wasmtime" run --invoke dispatch "$output/terminal.wasm" 5 0 5 5 2>"$work/success-err.txt") || status=$?
if [ "$status" -eq 0 ]; then
    echo 'wasm success did not require a positive outcome' >&2
    exit 1
fi
grep -Fq 'trap' "$work/success-err.txt"

# --- Lean reconstruction and branch safety theorems ------------------------
LEAN_PATH="$work/lean-src" "$lean" "$work/lean-src/History.lean" > "$output/audit-history.txt"
LEAN_PATH="$work/lean-src" "$lean" "$work/lean-src/Rollback.lean" > "$output/audit-rollback.txt"

# --- targeted controls: mutated models must fail their targeted property ---
for control in duplicate-model abandoned-restore-model refund-restore-model; do
    status=0
    LEAN_PATH="$work/lean-src" "$lean" "$root/tests/fixtures/replay/controls/$control.lean" \
        > "$output/$control.log" 2>&1 || status=$?
    if [ "$status" -eq 0 ]; then
        echo "mutated model $control passed its targeted property" >&2
        exit 1
    fi
done

# --- targeted controls: artifact-level mutations must diverge --------------
# A duplicate emission seeded on the restored branch: the debit applies again.
status=0
double=$("$evaluator" --vialcheck-bir "$output/bir/consume.bir" consume 7 3 2>"$work/double-err.txt") || status=$?
if [ "$status" -ne 0 ]; then
    echo 'the duplicate debit trapped instead of exposing the double charge' >&2
    exit 1
fi
if [ "$((double - 4294967296))" = "$(model retransmit 7)" ]; then
    echo 'a duplicate emission seeded on the restored branch was not detected' >&2
    exit 1
fi

# A restore path that pays the recorded charge back.
python3 - "$root/tests/fixtures/replay/Terminal.wat" "$work/RestoreRefund.wat" <<'PYTHON'
from pathlib import Path
import sys
text = Path(sys.argv[1]).read_text()
needle = "(i32.const 2))\n        (then (local.get $available))"
assert text.count(needle) == 1, "restore anchor drifted"
replacement = needle.replace("(then (local.get $available))",
                             "(then (i64.add (local.get $available) (local.get $spent)))")
Path(sys.argv[2]).write_text(text.replace(needle, replacement))
PYTHON
wasm-tools parse "$work/RestoreRefund.wat" -o "$work/restore-refund.wasm"
refund=$("$wasmtime" run --invoke dispatch "$work/restore-refund.wasm" 2 0 7 3 2>/dev/null)
if [ "$refund" = "$(model dispatch 2 0 7 3)" ]; then
    echo 'a restore that reverses the recorded charge was not detected' >&2
    exit 1
fi

# --- audit ------------------------------------------------------------------
{
    echo "# Prefix reconstruction and branch safety audit"
    echo "revision: $(cd "$root" && git rev-parse HEAD)"
    echo "scenario: checkpoint after one charge (identity 1, cost 3), suspend, abandon a later"
    echo "  request (identity 2), branch restore with a failed cancellation"
    echo "checkpoint assumption: the checkpoint is the recorded state after the committed"
    echo "  prefix; reconstruction replays recorded results only and emits no external action"
    echo "branch assumption: the restored branch holds the checkpoint state unchanged whether"
    echo "  cancellation fails or succeeds; abandoned identities stay recorded for audit and are"
    echo "  never re-emitted (they are distinct from committed identities)"
    echo "history assumption: every recorded result is the step the approved revision prescribes"
    echo "  (wellRecorded); recorded prefixes preserve the ledger invariants by induction"
    echo "bir path: recorded charge 4294967303, restored-branch retry 4294967301, duplicate debit 4294967300 rejected by the model"
    echo "wasm path: tags 1..6 on the scenario states, restore keeps 7, continuation retry 5, unguarded success traps"
    echo "bir artifact: $output/bir/consume.bir sha256 $(shasum -a 256 "$output/bir/consume.bir" | cut -d' ' -f1)"
    echo "wasm artifact: $output/terminal.wasm sha256 $(shasum -a 256 "$output/terminal.wasm" | cut -d' ' -f1)"
    echo "compiler sha256: $(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["compiler_sha256"])' "$output/bir/capture.json")"
    echo "lean: $("$lean" --version)"
    echo "wasmtime: $("$wasmtime" --version)"
    echo
    cat "$output/audit-history.txt"
    cat "$output/audit-rollback.txt"
} > "$output/audit.txt"

echo "REPLAY REFERENCE ACCEPTANCE VERIFIED"
