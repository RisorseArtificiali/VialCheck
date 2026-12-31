#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
LEAN=${LEAN:-lean}
unset PYTHONOPTIMIZE
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

python3 - "$ROOT" "$work" <<'PYTHON'
import copy
import hashlib
import json
from pathlib import Path
import sys
root, work = map(Path, sys.argv[1:])
fixture = root / "tests/fixtures/goals"
descriptor = json.loads((fixture / "program.json").read_text())
source = (fixture / "program.blood").read_text()
assert descriptor["target_digest"] == hashlib.sha256(source.encode()).hexdigest()
for field, filename in [
    ("specification_sha256", "corrected_candidate.lean"),
    ("assumptions_sha256", "corrected_premises.txt"),
]:
    path = root / "tests/fixtures/approval" / filename
    assert descriptor[field] == hashlib.sha256(path.read_bytes()).hexdigest()
assert source.count(" && index < 3u32") == 1
unbounded_source = source.replace(" && index < 3u32", "")
disconnected_source = source + "\npub fn independent(value: u32) -> u32 {\n    return value; // goal:independent\n}\n"

for name, text in [("base", source), ("unbounded", unbounded_source), ("disconnected", disconnected_source)]:
    project = work / name
    project.mkdir()
    (project / "obligation_fixture.blood").write_text(text)
    (project / "package.blood").write_text(
        'Package { name: "obligation_fixture", entry: "obligation_fixture.main", ffi: Ffi {} }\n'
    )

variants = {"base": descriptor, "repeat": descriptor}
unbounded = copy.deepcopy(descriptor)
unbounded["target_digest"] = hashlib.sha256(unbounded_source.encode()).hexdigest()
loop = next(op for f in unbounded["functions"] for op in f["operations"] if op["kind"] == "loop")
loop["bound"] = None
variants["unbounded"] = unbounded

disconnected = copy.deepcopy(descriptor)
disconnected["target_digest"] = hashlib.sha256(disconnected_source.encode()).hexdigest()
position = next(i for i, line in enumerate(disconnected_source.splitlines(), 1) if "// goal:independent" in line)
disconnected["functions"].append({
    "id": "obligation_fixture.independent",
    "operations": [{
        "id": "independent", "kind": "step",
        "source": {"path": "tests/fixtures/goals/program.blood", "line": position, "column": 5},
        "bound": None, "callee": None, "contract": None, "premises": [], "dependencies": [],
    }],
})
variants["disconnected"] = disconnected

ordered = copy.deepcopy(descriptor)
ordered["entrypoints"].reverse()
ordered["functions"].reverse()
variants["reordered"] = ordered
for entry in ("pure", "machine", "effectful"):
    variants[entry] = dict(descriptor, entrypoints=["obligation_fixture." + entry])

for name, value in variants.items():
    (work / f"{name}.json").write_text(json.dumps(value))
PYTHON

for example in base unbounded disconnected; do
    (cd "$work/$example" && blood --all-errors build --dev obligation_fixture.main -o "$work/$example-bin")
    "$work/$example-bin"
done

for example in base repeat unbounded disconnected reordered pure machine effectful; do
    "$LEAN" --run "$ROOT/lean/Obligations/Generate.lean" "$work/$example.json" > "$work/$example.report"
done
cmp "$work/base.report" "$work/repeat.report"
cmp "$work/base.report" "$work/reordered.report"

python3 - "$ROOT" "$work" <<'PYTHON'
import json
from pathlib import Path
import sys
root, work = map(Path, sys.argv[1:])
def output(name):
    return json.loads((work / f"{name}.report").read_text())
base = output("base")
assert base["version"] == 1 and base["target"] == "source" and base["profile"] == "development", base
assert not base["gaps"], base
ids = [goal["id"] for goal in base["goals"]]
assert ids == sorted(set(ids)), ids
for goal in base["goals"]:
    assert goal["status"] == "open" and goal["premises"] and goal["target_digest"] == base["target_digest"], goal
    source = goal["source"]
    line = (root / source["path"]).read_text().splitlines()[source["line"] - 1]
    assert len(line) - len(line.lstrip()) + 1 == source["column"], goal
    assert "// goal:" + goal["operation_id"] in line, goal

pure = output("pure")["goals"]
assert {goal["kind"] for goal in pure} == {"arithmetic"}, pure
machine = output("machine")["goals"]
assert {goal["kind"] for goal in machine} == {"initialization","loop_initialization","loop_preservation","loop_progress","memory_bounds","call","step"}, machine
assert any("function:obligation_fixture.helper" in goal["dependencies"] for goal in machine), machine
assert {goal["bound"] for goal in machine if goal["operation_id"] == "iterate"} == {3}, machine
effects = output("effectful")["goals"]
assert {goal["kind"] for goal in effects} == {"effect_request","effect_reply"}, effects
assert {goal["contract"] for goal in effects} == {"FixtureProvider.read"}, effects

unbounded = output("unbounded")
assert len(unbounded["gaps"]) == 1, "unbounded operation did not report its required gap"
gap = unbounded["gaps"][0]
assert gap["operation_id"] == "iterate" and gap["bound"] is None and gap["reason"] == "missing bound or contract", gap
assert set(ids) - {goal["id"] for goal in unbounded["goals"]} == set(gap["affected_goals"]), gap
assert len(gap["affected_goals"]) == 3, gap

disconnected = output("disconnected")
assert disconnected["target_digest"] != base["target_digest"], disconnected
assert [goal["id"] for goal in disconnected["goals"]] == ids, disconnected
assert not disconnected["gaps"], disconnected
PYTHON
echo OBLIGATION PUBLIC ACCEPTANCE VERIFIED
