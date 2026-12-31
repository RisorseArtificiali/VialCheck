#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
lean=${LEAN:-lean}
unset PYTHONOPTIMIZE
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
project="$work/project"
mkdir "$project"
cp "$root/tests/fixtures/tactics/"*.lean "$project/"
sh "$root/build.sh" "$work/bin"
cli="$work/bin/vialcheck"

python3 - "$root" "$project" <<'PYTHON'
import hashlib
import json
from pathlib import Path
import sys
root, project = map(Path, sys.argv[1:])
fixture = json.loads((root / "tests/fixtures/goals/program.json").read_text())
fixture["specification_sha256"] = hashlib.sha256((project / "GoalSpec.lean").read_bytes()).hexdigest()
fixture["statement_bindings"] = [
    {"goal_id": "rollback/source/obligation_fixture.pure/add/arithmetic", "statement": "regular"},
    {"goal_id": "rollback/source/obligation_fixture.helper/advance/step", "statement": "impossible"},
    {"goal_id": "rollback/source/obligation_fixture.machine/initial/initialization", "statement": "unresolved"},
]
(project / "previous.json").write_text(json.dumps(fixture))
fixture["functions"].append({
    "id": "unrelated.helper",
    "operations": [{
        "id": "unused", "kind": "arithmetic", "source": {"path": "unrelated.blood", "line": 1, "column": 1},
        "bound": None, "callee": None, "contract": None, "premises": [], "dependencies": [],
    }],
})
(project / "current.json").write_text(json.dumps(fixture))
PYTHON
previous=$(shasum -a 256 "$project/previous.json" | cut -d' ' -f1)
current=$(shasum -a 256 "$project/current.json" | cut -d' ' -f1)
"$lean" --run "$root/lean/Obligations/Generate.lean" "$project/previous.json" > "$project/previous-obligations.json"
"$lean" --run "$root/lean/Obligations/Generate.lean" "$project/current.json" > "$project/obligations.json"
goal_for() {
    python3 -c 'import json,sys; print(next(g["id"] for g in json.load(open(sys.argv[1]))["goals"] if g.get("statement")==sys.argv[2]))' "$project/obligations.json" "$1"
}
regular=$(goal_for regular)
impossible=$(goal_for impossible)
open=$(goal_for unresolved)

proof() {
    label=$1 expected=$2 report=$3 goal=$4 statement=$5
    shift 5
    rc=0
    "$cli" proof check --lean "$lean" --project "$project" --report "$report" --goal "$goal" \
      --statement "$statement" --specification GoalSpec.lean "$@" > "$project/$label.json" || rc=$?
    if [ "$rc" -ne "$expected" ]; then
        cat "$project/$label.json" >&2
        exit 1
    fi
}

proof proved 0 previous-obligations.json "$regular" regular
proof timeout 1 obligations.json "$regular" regular --mode manual --proof Slow.lean --wall-ms 250
proof memory 1 obligations.json "$regular" regular --memory-mib 1
proof rejected 1 obligations.json "$regular" regular --mode manual --proof Weakened.lean
proof refuted 1 obligations.json "$impossible" impossible --mode counterexample --proof Refuted.lean
proof open 1 obligations.json "$open" unresolved
proof stub 2 obligations.json "$regular" regular --lean /usr/bin/true

python3 - "$project" <<'PYTHON'
import json
from pathlib import Path
import sys
project = Path(sys.argv[1])
previous = json.loads((project / "previous-obligations.json").read_text())
current = json.loads((project / "obligations.json").read_text())
assert previous == current, (previous, current)
options = {
    "timeout": ["--mode", "manual", "--proof", "Slow.lean", "--wall-ms", "250"],
    "memory": ["--memory-mib", "1"],
    "rejected": ["--mode", "manual", "--proof", "Weakened.lean"],
    "refuted": ["--mode", "counterexample", "--proof", "Refuted.lean"],
}
def entry(label):
    receipt = json.loads((project / f"{label}.json").read_text())
    report = "previous-obligations.json" if label == "proved" else "obligations.json"
    return {
        "receipt": f"{label}.json", "lemmas": ["Nat.le_refl"] if label == "open" else [],
        "reproducer": {
            "program": "vialcheck",
            "arguments": [
                "proof", "check", "--report", report, "--goal", receipt["goal"]["id"],
                "--statement", receipt["statement"], "--specification", "GoalSpec.lean", *options.get(label, []),
            ],
        },
    }
for name, records in {
    "previous": ("proved", "refuted", "open"),
    "current": ("timeout", "refuted", "open"),
    "memory": ("memory",),
    "rejected": ("rejected",),
}.items():
    (project / f"{name}-collect.json").write_text(json.dumps({"version": 1, "entries": [entry(k) for k in records]}))
PYTHON
for name in previous current memory rejected; do
    rev="$current"
    if [ "$name" = previous ]; then rev="$previous"; fi
    "$cli" agent collect "$project" "$name-collect.json" "$rev" > "$project/$name-result.json"
done
python3 - "$project" <<'PYTHON'
import json
from pathlib import Path
import sys
project = Path(sys.argv[1])
stub = json.loads((project / "stub.json").read_text())
assert stub["status"] == "infrastructure_error", stub
current = json.loads((project / "current-result.json").read_text())
goal = current["goals"][0]
result = {
    **current, "goals": [{
        **goal, "status": stub["status"], "reason": "invalid_lean_driver_response",
        "last_failure": stub["diagnostic"],
    }],
}
(project / "infra-result.json").write_text(json.dumps(result))
arguments = goal["reproducer"]["arguments"]
goal["reproducer"]["arguments"] = arguments + ["--lean", "/usr/bin/true"]
(project / "unsafe-result.json").write_text(json.dumps(current))
report_at = arguments.index("--report")
goal["reproducer"]["arguments"] = arguments[:report_at] + arguments[report_at + 2:]
(project / "missing-report-result.json").write_text(json.dumps(current))
PYTHON
"$cli" agent next "$project" current-result.json "$current" > "$work/next.json"
"$cli" agent explain "$project" current-result.json "$current" "$impossible" > "$work/explain.json"
"$cli" agent context "$project" current-result.json "$current" "$open" > "$work/context.json"
"$cli" agent context "$project" previous-result.json "$previous" "$open" > "$work/previous-context.json"
"$cli" agent affected "$project" current-result.json "$current" P1 > "$work/affected.json"
"$cli" agent diff "$project" current-result.json "$current" previous-result.json "$previous" > "$work/diff.json"
for item in timeout refuted open memory rejected proved infra; do
    file=current-result.json
    rev="$current"
    goal="$regular"
    case "$item" in
      refuted) goal="$impossible" ;;
      open) goal="$open" ;;
      memory|rejected|infra) file="$item-result.json" ;;
      proved) file=previous-result.json; rev="$previous" ;;
    esac
    "$cli" agent explain "$project" "$file" "$rev" "$goal" > "$work/$item-json.json"
    "$cli" agent explain "$project" "$file" "$rev" "$goal" --text > "$work/$item-text.txt"
done
rc=0
"$cli" agent context "$project" current-result.json "$previous" "$open" > "$work/stale.json" || rc=$?
if [ "$rc" -ne 2 ]; then echo "obsolete-revision context was accepted" >&2; fi
test "$rc" -eq 2
rc=0
"$cli" agent context "$project" current-result.json "$current" missing-goal > "$work/missing.json" || rc=$?
test "$rc" -eq 2
rc=0
"$cli" agent context "$project" unsafe-result.json "$current" "$regular" > "$work/unsafe.json" || rc=$?
test "$rc" -eq 2
rc=0
"$cli" agent context "$project" missing-report-result.json "$current" "$regular" > "$work/missing-report.json" || rc=$?
test "$rc" -eq 2
python3 - "$work" "$regular" "$impossible" "$open" <<'PYTHON'
import json
from pathlib import Path
import sys
work = Path(sys.argv[1])
regular, impossible, open_goal = sys.argv[2:]
def read(name):
    return json.loads((work / f"{name}.json").read_text())
assert read("next")["summaries"][0]["id"] == regular
assert read("explain")["summaries"][0]["id"] == impossible
context = read("context")
assert context["goal"]["id"] == open_goal and context["goal"]["last_failure"]
assert context["goal"] == read("previous-context")["goal"]
assert context["goal"]["lemmas"] == ["Nat.le_refl"]
assert not any(item in json.dumps(context) for item in (regular, impossible, "unrelated.blood"))
assert {item["id"] for item in read("affected")["summaries"]} == {regular, impossible, open_goal}
changes = read("diff")["differences"]
assert len(changes) == 1 and changes[0]["id"] == regular and changes[0]["previous_status"] == "proved"
assert changes[0]["current_reason"] == "timeout", changes
assert read("stale")["kind"] == read("missing")["kind"] == "stale"
assert "reproducer" in read("unsafe")["diagnostic"]
assert "reproducer" in read("missing-report")["diagnostic"]
expected = {
    "timeout": ("resource_limit", "timeout"),
    "refuted": ("refuted", "counterexample_checked"), "open": ("open", "unsolved_goals"),
    "memory": ("resource_limit", "memory_exhaustion"), "rejected": ("rejected_proof", "lean_rejected"),
    "proved": ("proved", "kernel_checked"),
    "infra": ("infrastructure_error", "invalid_lean_driver_response"),
}
for label, classification in expected.items():
    record = read(f"{label}-json")
    item = record["summaries"][0]
    assert (item["status"], item["reason"]) == classification, item
    text = (work / f"{label}-text.txt").read_text().splitlines()
    assert text == [
        f"agent {record['kind']} {record['revision']}",
        f"{item['id']} {item['status']} {item['reason']} {item['next_step']}",
    ], text
assert read("timeout-json")["summaries"][0]["next_step"] != read("refuted-json")["summaries"][0]["next_step"]
PYTHON
echo 'AGENT RESULT ACCEPTANCE VERIFIED'
