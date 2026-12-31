#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
cd "$ROOT"

: "${CAPTURE_COMPILER:?CAPTURE_COMPILER is required}"
: "${CAPTURE_CLANG:?CAPTURE_CLANG is required}"
: "${CAPTURE_STD_STORE:?CAPTURE_STD_STORE is required}"
: "${CAPTURE_COMPILER_SHA256:?CAPTURE_COMPILER_SHA256 is required}"
: "${ENDIVE_JARS:?ENDIVE_JARS is required}"
: "${WASMTIME:?WASMTIME is required}"
unset PYTHONOPTIMIZE

d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
mkdir "$d/fixture"
cp "$ROOT/tests/import/cases.blood" "$d/fixture/blood_import_cases.blood"
printf '%s\n' 'Package { name: "blood_import_cases", ffi: Ffi { symbols: ["consume", "vialcheck_fixture_unavailable"] } }' > "$d/fixture/package.blood"
(
    cd "$d/fixture"
    blood test --offline --engine vm --exact -k blood-import-supported-001
)
cp -R "$ROOT/frontends/blood" "$d/frontend"
(cd "$d/frontend" && blood --all-errors build --dev capture_cli.main -o "$d/exporter")
"$d/exporter" "$CAPTURE_COMPILER" "$CAPTURE_CLANG" "$CAPTURE_STD_STORE" "$d/fixture" blood_import_cases minimal "$d/capture" "$CAPTURE_COMPILER_SHA256" '(u32,u32) to u64'
python3 "$ROOT/frontends/blood/validate_capture.py" "$d/capture" "$CAPTURE_COMPILER" "$d/fixture" minimal
sh "$ROOT/runtimes/endive/build.sh" "$d/endive" "$ENDIVE_JARS"
sh "$ROOT/build.sh" "$d/bin"
"$d/bin/vialcheck" import tests --project "$ROOT" --source tests/import/cases.blood > "$d/imported.json"
"$d/bin/vialcheck" import tests --project "$ROOT" --source tests/import/cases.blood > "$d/imported-repeat.json"
cmp "$d/imported.json" "$d/imported-repeat.json"

python3 - "$d/imported.json" <<'PYTHON'
import json
from pathlib import Path
import sys

report = json.loads(Path(sys.argv[1]).read_text())
assert report["version"] == 1, report
scenarios = report["scenarios"]
assert len(scenarios) == 1, scenarios
case = scenarios[0]
assert case["id"] == "blood-import-supported-001", case
assert case["source"] == {"path": "tests/import/cases.blood", "line": 19, "column": 1}, case
assert case["initial_state"]["value"] == 5, case
assert [step["input"] for step in case["steps"]] == [[1], [2]], case
for i, step in enumerate(case["steps"]):
    assert step["replies"] == [{"service": "FixtureTape", "operation": "read",
                                "arguments": [i + 1], "reply": (17, 20)[i]}], step
assert case["expected_value"] == 42, case

assert report["exclusions"] == [{
    "id": "blood-import-unavailable-001",
    "source": {"path": "tests/import/cases.blood", "line": 26, "column": 1},
    "reason": "recorded fixture unavailable",
}], report
print("Import report contains the expected supported case and excluded fixture.")
PYTHON

cargo build --locked --manifest-path "$ROOT/src/comparison/equivalence/Cargo.toml" --target-dir "$d/comparator"
runner="$ROOT/src/comparison/replay/replay-imported-test.py"
comparator="$d/comparator/debug/vialcheck-equivalence"
case_id=blood-import-supported-001
python3 "$runner" "$d/imported.json" "$d/capture" "$CAPTURE_COMPILER" "$WASMTIME" "$d/endive/endive-call" "$comparator" "$d/pass" --case-id "$case_id" > "$d/pass.json"
python3 - "$d" <<'PYTHON'
import json
from pathlib import Path
import sys
d=Path(sys.argv[1])
report=json.loads((d/"imported.json").read_text())
report["scenarios"][0]["expected_value"] += 1
(d/"wrong.json").write_text(json.dumps(report))
PYTHON
set +e
python3 "$runner" "$d/wrong.json" "$d/capture" "$CAPTURE_COMPILER" "$WASMTIME" "$d/endive/endive-call" "$comparator" "$d/replay" --case-id "$case_id" > "$d/replay.json"
replay_status=$?
set -e
if [ "$replay_status" -ne 1 ]; then
    echo "negative replay returned $replay_status instead of 1" >&2
    exit 1
fi
python3 - "$d" <<'PYTHON'
import json
from pathlib import Path
import sys
d=Path(sys.argv[1])
good=json.loads((d/"pass.json").read_text())
bad=json.loads((d/"replay.json").read_text())
assert good["status"]=="pass", good
assert bad["status"]=="mismatch", bad
assert good["case_id"]==bad["case_id"]=="blood-import-supported-001", (good,bad)
assert bad["first_fail_step"]==1 and bad["first_fail_path"]=="/result/value", bad
assert set(good["results"])==set(bad["results"])=={"bir","wasmtime","endive"}, (good,bad)
print("All three backends match the original assertion and reproduce the changed expectation.")
PYTHON
echo IMPORT ACCEPTANCE VERIFIED
