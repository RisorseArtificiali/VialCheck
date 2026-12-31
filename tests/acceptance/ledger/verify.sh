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

# The reference ledger model: copied flat so Terminal.lean and the mutated
# controls can import the compiled Ledger module through LEAN_PATH.
mkdir -p "$work/lean-src"
cp "$root/lean/Reference/Ledger.lean" "$work/lean-src/Ledger.lean"
cp "$root/lean/Reference/Terminal.lean" "$work/lean-src/Terminal.lean"
(cd "$work/lean-src" && "$lean" -o Ledger.olean Ledger.lean)
model() { "$lean" --run "$work/lean-src/Ledger.lean" "$@"; }

# --- positive relation to the BIR charge primitive -------------------------
expected=$(model charge 10 3)
actual=$("$evaluator" --vialcheck-bir "$output/bir/consume.bir" consume 10 3)
test "$expected" = "$actual"
expected=$(model charge 7 2)
actual=$("$evaluator" --vialcheck-bir "$output/bir/consume.bir" consume 7 2)
test "$expected" = "$actual"
# A retransmission retains identity and cost: the model keeps available = 7.
test "$(model retransmit 7)" = "7"

# --- positive relation to the WASM terminal dispatch -----------------------
wasm-tools parse "$root/tests/fixtures/ledger/Terminal.wat" -o "$output/terminal.wasm"

# expect_dispatch TAG OUTCOME AVAILABLE SPENT: model and artifact agree.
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
expect_dispatch 1 0 10 0   # charge 3 from the budget: available 7
expect_dispatch 2 0 7 3    # retransmission keeps available 7
expect_dispatch 3 0 7 5    # retry cost 2 from 7: available 5
expect_dispatch 4 0 5 5    # rollback keeps the charge: available 5
expect_dispatch 5 1 5 5    # success after a positive outcome
expect_dispatch 6 0 5 5    # rejection keeps the balance

# Success without a positive result traps on both paths.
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

# --- Lean terminal safety: every theorem and the audit must hold -----------
LEAN_PATH="$work/lean-src" "$lean" "$work/lean-src/Terminal.lean" > "$output/audit-lean.txt"

# --- targeted controls: mutated models must fail their targeted property ---
for control in refund-model double-debit-model success-model; do
    status=0
    LEAN_PATH="$work/lean-src" "$lean" "$root/tests/fixtures/ledger/controls/$control.lean" \
        > "$output/$control.log" 2>&1 || status=$?
    if [ "$status" -eq 0 ]; then
        echo "mutated model $control passed its targeted property" >&2
        exit 1
    fi
done

# --- targeted controls: artifact-level mutations must diverge --------------
# A rollback that refunds the charge.
python3 - "$root/tests/fixtures/ledger/Terminal.wat" "$work/Refund.wat" <<'PYTHON'
from pathlib import Path
import sys
text = Path(sys.argv[1]).read_text()
needle = "(i32.const 4))\n            (then (local.get $available))"
assert text.count(needle) == 1, "rollback anchor drifted"
replacement = needle.replace("(then (local.get $available))",
                             "(then (i64.add (local.get $available) (local.get $spent)))")
Path(sys.argv[2]).write_text(text.replace(needle, replacement))
PYTHON
wasm-tools parse "$work/Refund.wat" -o "$work/refund.wasm"
refund=$("$wasmtime" run --invoke dispatch "$work/refund.wasm" 4 0 5 5 2>/dev/null)
if [ "$refund" = "$(model dispatch 4 0 5 5)" ]; then
    echo 'refund on rollback was not detected' >&2
    exit 1
fi

# A success transition that skips the positive-outcome guard.
python3 - "$root/tests/fixtures/ledger/Terminal.wat" "$work/Unguarded.wat" <<'PYTHON'
from pathlib import Path
import sys
text = Path(sys.argv[1]).read_text()
needle = ("(i32.const 5))\n              (then\n"
          "                (if (result i64) (i32.eq (local.get $outcome) (i32.const 1))\n"
          "                  (then (local.get $available))\n"
          "                  (else (unreachable))))")
assert text.count(needle) == 1, "success guard anchor drifted"
Path(sys.argv[2]).write_text(text.replace(needle, "(i32.const 5))\n              (then (local.get $available))"))
PYTHON
wasm-tools parse "$work/Unguarded.wat" -o "$work/unguarded.wasm"
status=0
unguarded=$("$wasmtime" run --invoke dispatch "$work/unguarded.wasm" 5 0 5 5 2>/dev/null) || status=$?
if [ "$status" -ne 0 ] || [ "$unguarded" = "trap" ] || [ "$unguarded" = "$(model dispatch 5 0 5 5)" ]; then
    echo 'success without a positive result was not detected' >&2
    exit 1
fi

# A retransmission handler that charges again.
status=0
double=$("$evaluator" --vialcheck-bir "$output/bir/consume.bir" consume 7 3 2>"$work/double-err.txt") || status=$?
if [ "$status" -ne 0 ]; then
    echo 'the second debit trapped instead of exposing the double charge' >&2
    exit 1
fi
if [ "$((double - 4294967296))" = "$(model retransmit 7)" ]; then
    echo 'double debit on retransmission was not detected' >&2
    exit 1
fi

# --- audit ------------------------------------------------------------------
{
    echo "# Ledger reference audit"
    echo "revision: $(cd "$root" && git rev-parse HEAD)"
    echo "scenario: budget 10, initial charge 3, retry cost 2, retransmission retains identity and cost"
    echo "allowed transitions: charge(fresh id, cost <= available), retransmit(no new charge; identity not consulted in this model),"
    echo "  retry(fresh id, new cost), replyPositive, replyNegative, rollback(keeps charges, rejected),"
    echo "  succeed(requires positive outcome, success)"
    echo "bounds: available + spent = budget, 0 <= spent <= budget, outbox identities <= highest"
    echo "bir artifact: $output/bir/consume.bir sha256 $(shasum -a 256 "$output/bir/consume.bir" | cut -d' ' -f1)"
    echo "wasm artifact: $output/terminal.wasm sha256 $(shasum -a 256 "$output/terminal.wasm" | cut -d' ' -f1)"
    echo "compiler sha256: $(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["compiler_sha256"])' "$output/bir/capture.json")"
    echo "lean: $("$lean" --version)"
    echo "wasmtime: $("$wasmtime" --version)"
    echo
    cat "$output/audit-lean.txt"
} > "$output/audit.txt"

echo "LEDGER REFERENCE ACCEPTANCE VERIFIED"
