#!/usr/bin/env bash
# E10 study: emit and check a per-artifact translation certificate for ONE
# captured BIR debit mapping (the budget consume). Binds the artifact bytes,
# the compiler identity, the inspected debit operand order and the generated
# Lean model (experiments/e10/Certificate.lean); runs the operand-reversal
# and substituted-model controls; assesses the analogous WASM sequence; and
# writes the certificate plus the established/trusted report.
#
# Usage: check.sh OUTPUT_DIRECTORY
# Prerequisites: CAPTURE_COMPILER, CAPTURE_CLANG, CAPTURE_STD_STORE (paired
# capture toolchain), LEAN (default lean), wasm-tools on PATH, blood for the
# exporter build. See docs/reference/capture.md and docs/contributors/e10.md.
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
compiler=${CAPTURE_COMPILER:?set CAPTURE_COMPILER to the paired compiler}
clang=${CAPTURE_CLANG:?set CAPTURE_CLANG}
store=${CAPTURE_STD_STORE:?set CAPTURE_STD_STORE}
lean=${LEAN:-lean}
output=${1:?usage: check.sh OUTPUT_DIRECTORY}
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
command -v wasm-tools >/dev/null || { echo 'wasm-tools not found in PATH' >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

cp -R "$root/frontends/blood" "$work/frontend"
cp -R "$root/frontends/blood/examples/budget" "$work/source"
cp -R "$root/frontends/blood/examples/budget" "$work/reversed"
python3 - "$work/reversed/budget.blood" <<'PYTHON'
from pathlib import Path
import sys
p = Path(sys.argv[1])
source = p.read_text()
assert source.count("(available - cost)") == 1, "debit anchor drifted"
p.write_text(source.replace("(available - cost)", "(cost - available)", 1))
PYTHON

(cd "$work/frontend" && blood --all-errors build --dev capture_cli.main -o "$work/capture") >/dev/null
digest=$(shasum -a 256 "$compiler" | cut -d' ' -f1)
"$work/capture" "$compiler" "$clang" "$store" "$work/source" budget minimal "$output/bir" "$digest" "(u32,u32) to u64" > "$output/bir-capture.log"
"$work/capture" "$compiler" "$clang" "$store" "$work/reversed" budget minimal "$output/reversed" "$digest" "(u32,u32) to u64" > "$output/reversed-capture.log"

model() { "$lean" --run "$root/experiments/e10/Certificate.lean" "$@"; }

# --- 1. Bind the artifact and the compiler identity -------------------------
bir_sha=$(shasum -a 256 "$output/bir/consume.bir" | cut -d' ' -f1)
wasm_sha=$(shasum -a 256 "$output/bir/consume.wasm" | cut -d' ' -f1)
compiler_sha=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["compiler_sha256"])' "$output/bir/capture.json")
[ "$compiler_sha" = "$digest" ] || { echo 'compiler digest mismatch against the capture record' >&2; exit 1; }

# --- 2. Observe the debit operand order on the original artifact ------------
"$compiler" --vialcheck-bir-debit "$output/bir/consume.bir" consume > "$output/debit-operands.json"
python3 - "$output/debit-operands.json" <<'PYTHON'
import json, sys
observed = json.load(open(sys.argv[1]))
assert observed["version"] == 1 and observed["export_name"] == "consume", observed
# The approved operand order: the left slot is the balance (slot 0), the
# right slot is the cost (slot 1).
assert observed["left_slot"] == 0 and observed["right_slot"] == 1, observed
print("operand order: left slot = available (0), right slot = cost (1)")
PYTHON

# --- 3. Replay the sample points against the generated Lean model -----------
check_sample() {  # a c
    local expected actual
    expected=$(model debit "$1" "$2")
    actual=$("$compiler" --vialcheck-bir "$output/bir/consume.bir" consume "$1" "$2")
    [ "$expected" = "$actual" ] || {
        echo "sample ($1,$2): model=$expected artifact=$actual" >&2; exit 1; }
}
check_sample 10 3    # funded unequal: tagged remainder 4294967303
check_sample 7 2     # funded unequal: 4294967301
check_sample 10 10   # funded exact budget: 4294967296
check_sample 3 10    # refused: untouched balance 3
check_sample 0 0     # empty wallet: 4294967296

# --- 4. Controls: each substitution must be caught ---------------------------

# Control A: operand reversal in the SOURCE. The reversed artifact has a
# different digest (the certificate no longer binds), the inspector reports
# the swapped slots, and the evaluator traps on funded unequal operands.
reversed_sha=$(shasum -a 256 "$output/reversed/consume.bir" | cut -d' ' -f1)
[ "$reversed_sha" != "$bir_sha" ] || { echo 'reversal control: artifact digest did not change' >&2; exit 1; }
"$compiler" --vialcheck-bir-debit "$output/reversed/consume.bir" consume > "$output/reversed-operands.json"
python3 - "$output/reversed-operands.json" <<'PYTHON'
import json, sys
observed = json.load(open(sys.argv[1]))
assert observed["left_slot"] == 1 and observed["right_slot"] == 0, observed
print("reversal control: inspector reports the swapped slots (1, 0)")
PYTHON
status=0
"$compiler" --vialcheck-bir "$output/reversed/consume.bir" consume 10 3 \
    > "$output/reversed-result.txt" 2> "$output/reversed-error.txt" || status=$?
[ "$status" -eq 4 ] || { echo "reversal control: expected a trap, got $status" >&2; exit 1; }
grep -Fq 'trap:' "$output/reversed-error.txt" || { echo 'reversal control: no trap diagnostic' >&2; exit 1; }

# Control B: substituted MODEL. The operand-swapped and guard-swapped models
# (Certificate.lean, proven distinct by `swapped_detected` and
# `guard_swapped_detected`) disagree with the artifact at the separating
# samples, so the sample replay rejects both substitutions.
for kind in debit-swapped debit-guard-swapped; do
    case $kind in
        debit-swapped)        a=10; c=3 ;;
        debit-guard-swapped)  a=10; c=3 ;;
    esac
    expected=$(model "$kind" "$a" "$c")
    actual=$("$compiler" --vialcheck-bir "$output/bir/consume.bir" consume "$a" "$c")
    [ "$expected" != "$actual" ] || {
        echo "substituted model $kind was NOT caught at ($a,$c)" >&2; exit 1; }
done
echo "substituted-model control: operand-swapped and guard-swapped models both rejected by sample replay"

# --- 5. WASM assessment ------------------------------------------------------
wasm-tools print --fold-instructions "$output/bir/consume.wasm" > "$output/wasm-folded.wat"
python3 - "$output/wasm-folded.wat" "$output" <<'PYTHON'
import json, re, sys
from pathlib import Path
text = re.sub(r";;[^\n]*", "", open(sys.argv[1]).read())
compact = " ".join(text.split())
# Probe several textual forms of a parameters-level subtraction anchor.
probes = {
    "i64.sub of the two parameters (folded)": "(i64.sub (local.get 0) (local.get 1))",
    "i64.sub balance minus constant (folded)": "(i64.sub (local.get 0) (i64.const 3))",
    "i32.sub of the two parameters (folded)": "(i32.sub (local.get 0) (local.get 1))",
}
found = {label: needle in compact for label, needle in probes.items()}
(Path(sys.argv[2]) / "wasm-anchors.json").write_text(json.dumps(
    {"probes": found,
     "total_sub_instructions": compact.count("i32.sub") + compact.count("i64.sub"),
     "functions": compact.count("(func ")}))
for label, hit in found.items():
    print(f"wasm anchor probe [{label}]: {'found' if hit else 'not found'}")
print(f"wasm module: {compact.count('(func ')} functions, "
      f"{compact.count('i32.sub') + compact.count('i64.sub')} subtraction instructions")
PYTHON

# --- 6. Emit the certificate and the report ---------------------------------
python3 - "$output" "$bir_sha" "$wasm_sha" "$compiler_sha" "$root" <<'PY'
import hashlib, json, sys
from pathlib import Path
out, bir_sha, wasm_sha, compiler_sha, root = sys.argv[1:6]
out = Path(out)
operands = json.loads((out / "debit-operands.json").read_text())
model_sha = hashlib.sha256(Path(root, "experiments/e10/Certificate.lean").read_bytes()).hexdigest()
certificate = {
    "version": 1,
    "interface": "vialcheck.e10.translation-certificate",
    "artifact": {"path": "bir/consume.bir", "sha256": bir_sha,
                 "wasm_sha256": wasm_sha, "compiler_sha256": compiler_sha},
    "operation": {"export": "consume", "kind": "integer subtraction (debit)",
                  "left_slot": operands["left_slot"], "right_slot": operands["right_slot"],
                  "block": operands["block"],
                  "binding": "left slot = available (u32 param 0), right slot = cost (u32 param 1)"},
    "model": {"file": "experiments/e10/Certificate.lean", "sha256": model_sha,
              "function": "debit",
              "samples": [["10", "3", "4294967303"], ["7", "2", "4294967301"],
                          ["10", "10", "4294967296"], ["3", "10", "3"], ["0", "0", "4294967296"]]},
    "controls": {
        "operand_reversal": "caught: digest change + swapped inspector slots + evaluator trap",
        "substituted_model": "caught: sample replay separates operand-swapped and guard-swapped models"},
    "wasm_assessment": {
        "status": "assessed, not mechanized (concrete obstacle recorded)",
        "probe_results": json.loads((out / "wasm-anchors.json").read_text()),
        "finding": "the captured consume.wasm is a compiled module with runtime scaffolding "
                   "(memory guards, clz-based paths, many locals); the debit is not a textually "
                   "isolated subtraction of the two parameters, and the folded text is a "
                   "formatting-dependent rendering, not a proof surface",
        "additional_proof_required": "a verified WASM decoder (or a formally checked wasm-tools "
                                     "output contract) plus a Lean theorem relating the wasm-level "
                                     "instruction sequence to the BIR debit and the model direction; "
                                     "until both exist the WASM translation stays trusted"},
    "established": [
        "the artifact bytes and compiler identity are pinned by digest",
        "the debit operand order is observed on the artifact (slots 0,1) and matches the model direction available - cost",
        "the generated model agrees with the artifact on five samples including the refusal and exact-budget boundary",
        "operand reversal and model substitution are each caught by a distinct control"],
    "trusted": [
        "the paired compiler and its debit inspector",
        "the BIR decoder outside the checked debit anchor",
        "the memory model of the evaluator",
        "the u32-to-nat conversion of the approved mapping (#20)",
        "the WASM translation (assessed only; see wasm_assessment)"],
}
(out / "certificate.json").write_text(json.dumps(certificate, indent=2, sort_keys=True) + "\n")
print("certificate: " + json.dumps({"artifact": bir_sha[:16], "model": model_sha[:16],
                                    "left": operands["left_slot"], "right": operands["right_slot"]}))
PY

# Control C: a certificate re-bound to a different artifact (the reversed
# capture) must fail the digest check — the binding is load-bearing.
python3 - "$output" <<'PY'
import hashlib, json, sys
from pathlib import Path
out = Path(sys.argv[1])
cert = json.loads((out / "certificate.json").read_text())
cert["artifact"]["sha256"] = hashlib.sha256((out / "reversed" / "consume.bir").read_bytes()).hexdigest()
(out / "misbound-certificate.json").write_text(json.dumps(cert, indent=2, sort_keys=True) + "\n")
PY

# Re-verify the emitted certificate end to end (digest + operand binding).
python3 - "$output" <<'PY'
import hashlib, json, sys
from pathlib import Path
out = Path(sys.argv[1])
cert = json.loads((out / "certificate.json").read_text())
actual = hashlib.sha256((out / "bir" / "consume.bir").read_bytes()).hexdigest()
assert cert["artifact"]["sha256"] == actual, "certificate artifact digest mismatch"
operands = json.loads((out / "debit-operands.json").read_text())
assert cert["operation"]["left_slot"] == operands["left_slot"] == 0
assert cert["operation"]["right_slot"] == operands["right_slot"] == 1
# The misbound control from step 4 must fail this same check.
bad = json.loads((out / "misbound-certificate.json").read_text())
assert bad["artifact"]["sha256"] != actual, "misbound control unexpectedly bound"
print("certificate re-verification: artifact and operand bindings hold; misbound copy rejected")
PY

echo 'E10 CERTIFICATE CHECKED'
