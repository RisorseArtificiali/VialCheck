#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
compiler=${CAPTURE_COMPILER:?set CAPTURE_COMPILER to the paired compiler with the debit inspector}
clang=${CAPTURE_CLANG:?set CAPTURE_CLANG}
store=${CAPTURE_STD_STORE:?set CAPTURE_STD_STORE}
lean=${LEAN:-lean}
wasmtime=${WASMTIME:-wasmtime}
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
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cp "$root/tests/fixtures/trust/"* "$output/"
cp -R "$root/frontends/blood" "$work/frontend"
cp -R "$root/frontends/blood/examples/budget" "$work/source"
cp -R "$root/frontends/blood/examples/budget" "$work/reversed"
python3 - "$work/reversed/budget.blood" <<'PYTHON'
from pathlib import Path
import sys
p = Path(sys.argv[1])
source = p.read_text()
assert source.count("(available - cost)") == 1
p.write_text(source.replace("(available - cost)", "(cost - available)", 1))
PYTHON
(cd "$work/frontend" && blood --all-errors build --dev capture_cli.main -o "$work/capture")
sh "$root/build.sh" "$work/bin"
cli="$work/bin/vialcheck"
digest=$(shasum -a 256 "$compiler" | cut -d' ' -f1)
"$work/capture" "$compiler" "$clang" "$store" "$work/source" budget minimal "$output/bir" "$digest" "(u32,u32) to u64"
"$work/capture" "$compiler" "$clang" "$store" "$work/reversed" budget minimal "$output/reversed" "$digest" "(u32,u32) to u64"
"$compiler" --vialcheck-bir-debit "$output/bir/consume.bir" consume > "$output/bir-operands.json"
"$compiler" --vialcheck-bir-debit "$output/reversed/consume.bir" consume > "$output/reversed-operands.json"
expected=$("$lean" --run "$output/Model.lean" debit 10 3)
actual=$("$compiler" --vialcheck-bir "$output/bir/consume.bir" consume 10 3)
test "$expected" = "$actual"
status=0
"$compiler" --vialcheck-bir "$output/reversed/consume.bir" consume 10 3 > "$output/reversed-result.txt" 2> "$output/reversed-error.txt" || status=$?
test "$status" -eq 4
grep -Fq 'trap:' "$output/reversed-error.txt"
python3 - "$output" "$actual" <<'PYTHON'
import json
from pathlib import Path
import sys
d=Path(sys.argv[1])
original=json.loads((d/"bir-operands.json").read_text())
reversed=json.loads((d/"reversed-operands.json").read_text())
assert [original["left_slot"],original["right_slot"]]==[0,1],original
assert [reversed["left_slot"],reversed["right_slot"]]==[1,0],reversed
(d/"bir-control.json").write_text(json.dumps({
    "status":"checked","checked_operand_order":[0,1],"expected_result":int(sys.argv[2]),
    "negative":{"operand_order":[1,0],"outcome":"trap"}
}))
PYTHON

python3 - "$output/Rollback.wat" "$output/ChangedRollback.wat" <<'PYTHON'
from pathlib import Path
import sys
original = Path(sys.argv[1]).read_text()
needle = "(then (local.get $available))"
assert original.count(needle) == 1
Path(sys.argv[2]).write_text(original.replace(needle, "(then (i32.add (local.get $available) (i32.const 1)))", 1))
PYTHON
wasm-tools parse "$output/Rollback.wat" -o "$output/rollback.wasm"
wasm-tools parse "$output/ChangedRollback.wat" -o "$output/changed-rollback.wasm"
wasm-tools print --fold-instructions "$output/rollback.wasm" > "$output/decoded-rollback.wat"
wasm-tools print --fold-instructions "$output/changed-rollback.wasm" > "$output/decoded-changed.wat"
python3 "$root/tests/trust/decode.py" "$output/decoded-rollback.wat"
status=0
python3 "$root/tests/trust/decode.py" "$output/decoded-changed.wat" > "$output/changed-wasm.log" 2>&1 || status=$?
test "$status" -eq 1
grep -Fq 'rollback tag 7 does not preserve the available value' "$output/changed-wasm.log"
expected=$("$lean" --run "$output/Model.lean" dispatch 7 10)
actual=$("$wasmtime" run --invoke dispatch "$output/rollback.wasm" 7 10)
changed=$("$wasmtime" run --invoke dispatch "$output/changed-rollback.wasm" 7 10)
reply=$("$lean" --run "$output/Model.lean" dispatch 4 10)
test "$actual" = "$expected"
test "$changed" = "$reply"
test "$changed" != "$expected"
python3 - "$output" "$actual" "$changed" <<'PYTHON'
import json
from pathlib import Path
import sys
d=Path(sys.argv[1])
(d/"wasm-control.json").write_text(json.dumps({
    "status":"checked","rollback_tag":7,"expected_result":int(sys.argv[2]),
    "negative":{"replacement":"reply","observed":int(sys.argv[3]),"decoder":"rejected"}
}))
PYTHON

"$lean" --version > "$output/lean-version.txt"
"$compiler" --version > "$output/bir-version.txt"
wasm-tools --version > "$output/wasm-version.txt"
"$wasmtime" --version >> "$output/wasm-version.txt"
python3 "$root/tests/trust/prepare.py" "$output" proofs
for target in bir wasm; do
    "$lean" --run "$root/lean/Obligations/Generate.lean" "$output/$target-descriptor.json" > "$output/$target-goals.json"
    if [ "$target" = bir ]; then
        operation=debit
        statement=debitOrder
        symbol=debit_projection
    else
        operation=rollback
        statement=rollbackKeeps
        symbol=rollback_projection
    fi
    "$cli" proof check --lean "$lean" --project "$output" --report "$target-goals.json" \
      --goal "ledger-transitions/$target/$operation/anchor/arithmetic" --statement "$statement" \
      --specification Model.lean --mode manual --assistance agent --proof Proof.lean --proof-symbol "$symbol" \
      > "$output/$target-proof.json"
done
python3 "$root/tests/trust/prepare.py" "$output" graph
for target in bir wasm; do
    "$cli" trust "$output" trust.json ledger-transitions "$target" > "$output/$target-trust.json"
done

python3 - "$output" <<'PYTHON'
import hashlib
import json
from pathlib import Path
import sys
directory = Path(sys.argv[1])
graph = json.loads((directory / "trust.json").read_text())
wrong = next(node for node in graph["nodes"] if node["id"] == "bir.proof")
wrong["evidence"] = "wasm-proof.json"
wrong["evidence_sha256"] = hashlib.sha256((directory / "wasm-proof.json").read_bytes()).hexdigest()
(directory / "misbound-trust.json").write_text(json.dumps(graph))
PYTHON
status=0
"$cli" trust "$output" misbound-trust.json ledger-transitions bir > "$output/misbound-proof.json" || status=$?
if [ "$status" -ne 2 ]; then
    cat "$output/misbound-proof.json" >&2
    echo 'cross-target proof was accepted' >&2
    exit 1
fi
grep -Fq 'proof receipt is not a checked proof for this property and artifact' "$output/misbound-proof.json"

python3 - "$output" "$digest" <<'PYTHON'
import hashlib
import json
from pathlib import Path
import sys
directory = Path(sys.argv[1])
# the BIR tool node must carry the capture record, which names the exact compiler
report = json.loads((directory / "bir-trust.json").read_text())
tool = next(entry["node"] for entry in report["nodes"] if entry["node"]["id"] == "bir.tool")
assert tool["evidence"] == "bir/capture.json", tool
assert tool["evidence_sha256"] == hashlib.sha256((directory / "bir/capture.json").read_bytes()).hexdigest(), tool
record = json.loads((directory / "bir/capture.json").read_text())
assert record["compiler_sha256"] == sys.argv[2], record["compiler_sha256"]
# target-binding control: same property and artifact digest, only the receipt target differs
graph = json.loads((directory / "trust.json").read_text())
bir_digest = next(root["artifact_sha256"] for root in graph["roots"] if root["target"] == "bir")
receipt = json.loads((directory / "wasm-proof.json").read_text())
assert receipt["goal"]["target"] == "wasm", receipt["goal"]
receipt["goal"]["target_digest"] = bir_digest
text = json.dumps(receipt, indent=2, sort_keys=True) + "\n"
(directory / "target-mutant-receipt.json").write_text(text)
node = next(item for item in graph["nodes"] if item["id"] == "bir.proof")
node["evidence"] = "target-mutant-receipt.json"
node["evidence_sha256"] = hashlib.sha256(text.encode()).hexdigest()
(directory / "target-mutant-trust.json").write_text(json.dumps(graph, indent=2, sort_keys=True) + "\n")
PYTHON
status=0
"$cli" trust "$output" target-mutant-trust.json ledger-transitions bir > "$output/target-mutant.json" || status=$?
if [ "$status" -ne 2 ]; then
    cat "$output/target-mutant.json" >&2
    echo 'proof receipt with a mismatched target but matching artifact digest was accepted' >&2
    exit 1
fi
grep -Fq 'proof receipt is not a checked proof for this property and artifact' "$output/target-mutant.json"

python3 - "$output" <<'PYTHON'
import hashlib
import json
from pathlib import Path
import sys
directory = Path(sys.argv[1])
# stale specification controls: drift Model.lean after the receipts were checked
tampered = (directory / "Model.lean").read_text() + "\n-- specification drift after the proofs\n"
(directory / "Model.lean").write_text(tampered)
graph = json.loads((directory / "trust.json").read_text())
# control A keeps the bound graph: the specification evidence digest no longer matches the file
(directory / "stale-spec-trust.json").write_text(json.dumps(graph, indent=2, sort_keys=True) + "\n")
# control B re-pins the graph to the drifted file: the receipt binding must still refuse
spec = next(item for item in graph["nodes"] if item["kind"] == "specification")
spec["evidence_sha256"] = hashlib.sha256((directory / "Model.lean").read_bytes()).hexdigest()
(directory / "repinned-spec-trust.json").write_text(json.dumps(graph, indent=2, sort_keys=True) + "\n")
PYTHON
status=0
"$cli" trust "$output" stale-spec-trust.json ledger-transitions bir > "$output/stale-spec.json" || status=$?
if [ "$status" -ne 2 ]; then
    cat "$output/stale-spec.json" >&2
    echo 'a drifted specification file was accepted against the bound graph' >&2
    exit 1
fi
grep -Fq 'trust evidence digest differs for specification' "$output/stale-spec.json"
status=0
"$cli" trust "$output" repinned-spec-trust.json ledger-transitions bir > "$output/repinned-spec.json" || status=$?
if [ "$status" -ne 2 ]; then
    cat "$output/repinned-spec.json" >&2
    echo 'a proof receipt was accepted against a re-pinned drifted specification' >&2
    exit 1
fi
grep -Fq 'proof receipt specification does not match the bound specification' "$output/repinned-spec.json"
