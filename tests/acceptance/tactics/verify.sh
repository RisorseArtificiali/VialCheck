#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
LEAN=${LEAN:-lean}
unset PYTHONOPTIMIZE
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

sh "$ROOT/build.sh" "$work/bin"
project="$work/project"
mkdir "$project"
cp "$ROOT/tests/fixtures/tactics/"*.lean "$project/"
python3 - "$ROOT" "$project" <<'PYTHON'
import hashlib,json,sys
from pathlib import Path
root, project = map(Path, sys.argv[1:])
fixture = json.loads((root / "tests/fixtures/goals/program.json").read_text())
fixture["specification_sha256"] = hashlib.sha256((project / "GoalSpec.lean").read_bytes()).hexdigest()
fixture["statement_bindings"] = [
    {"goal_id": "rollback/source/obligation_fixture.pure/add/arithmetic", "statement": "regular"},
    {"goal_id": "rollback/source/obligation_fixture.helper/advance/step", "statement": "impossible"},
    {"goal_id": "rollback/source/obligation_fixture.machine/initial/initialization", "statement": "unresolved"},
]
(project / "descriptor.json").write_text(json.dumps(fixture))
(project / "ChangedSpec.lean").write_text((project / "GoalSpec.lean").read_text() + "\n-- changed revision\n")
PYTHON
"$LEAN" --run "$ROOT/lean/Obligations/Generate.lean" "$project/descriptor.json" > "$project/obligations.json"
goal_for() {
    python3 -c 'import json,sys; print(next(g["id"] for g in json.load(open(sys.argv[1]))["goals"] if g.get("statement") == json.loads(sys.argv[2])))' "$project/obligations.json" "$1"
}
goal=$(goal_for '"regular"')
impossible_goal=$(goal_for '"impossible"')
unresolved_goal=$(goal_for '"unresolved"')
unbound_goal=$(goal_for null)
cli="$work/bin/vialcheck"

run() {
    label=$1 expected=$2 action=$3
    shift 3
    rc=0
    "$cli" proof "$action" --lean "$LEAN" --project "$project" --report obligations.json "$@" > "$work/$label.json" || rc=$?
    if [ "$rc" -ne "$expected" ]; then
        cat "$work/$label.json" >&2
        echo "$label exited $rc instead of $expected" >&2
        exit 1
    fi
}
run list 0 list
run explain 0 explain --goal "$goal"
run export 0 export --goal "$goal" --statement regular
run auto 0 check --goal "$goal" --statement regular --specification GoalSpec.lean
run manual 0 check --goal "$goal" --statement regular --specification GoalSpec.lean --mode manual --proof Manual.lean
run refuted 1 check --goal "$impossible_goal" --statement impossible --specification GoalSpec.lean --mode counterexample --proof Refuted.lean
run weak 1 check --goal "$goal" --statement regular --specification GoalSpec.lean --mode manual --assistance agent --proof Weakened.lean
run open 1 check --goal "$unresolved_goal" --statement unresolved --specification GoalSpec.lean
run repeat-open 1 check --goal "$unresolved_goal" --statement unresolved --specification GoalSpec.lean
run timeout 1 check --goal "$goal" --statement regular --specification GoalSpec.lean --mode manual --proof Slow.lean --wall-ms 250
run background 1 check --goal "$goal" --statement regular --specification GoalSpec.lean --mode manual --proof Background.lean --wall-ms 1000
run memory 1 check --goal "$goal" --statement regular --specification GoalSpec.lean --memory-mib 1
run stale 2 check --goal "$goal" --statement regular --specification ChangedSpec.lean
run wrong-statement 2 check --goal "$goal" --statement impossible --specification GoalSpec.lean
run unbound 2 export --goal "$unbound_goal" --statement regular

python3 - "$work" "$goal" <<'PYTHON'
import json,sys
from pathlib import Path
work = Path(sys.argv[1])
goal = sys.argv[2]
def output(label):
    return json.loads((work / f"{label}.json").read_text())
expected = {
    "list":"listed","explain":"explained","export":"exported","auto":"proved","manual":"proved",
    "refuted":"refuted","weak":"rejected_proof","open":"open","repeat-open":"open",
    "timeout":"resource_limit","memory":"resource_limit","stale":"invalid",
    "wrong-statement":"invalid","unbound":"invalid","background":"resource_limit",
}
for label, status in expected.items():
    r=output(label)
    assert r["status"]==status, (label,r)
assert output("explain")["goal"]["id"]==goal
assert "theorem vialcheck_generated : regular" in output("export")["lean_source"]
assert output("auto")["outcome"]["audit"]["kind"]=="proof" and output("auto")["assistance"]=="none"
assert output("manual")["outcome"]["audit"]["proof"]=="candidate" and output("manual")["assistance"]=="human"
assert output("weak")["outcome"]["reason"]=="lean_rejected" and output("weak")["assistance"]=="agent"
assert output("refuted")["outcome"]["audit"]["kind"]=="refutation"
assert output("open")["outcome"]["residuals"],output("open")
assert output("open")["outcome"]["residuals"]==output("repeat-open")["outcome"]["residuals"]
assert output("timeout")["outcome"]["reason"]=="timeout", output("timeout")
assert output("background")["outcome"]["reason"]=="timeout", output("background")
assert output("background")["stage"]=="proof", output("background")
assert output("memory")["outcome"]["reason"]=="memory_exhaustion", output("memory")
assert "digest differs" in output("stale")["diagnostic"]
assert "differs from the selected goal binding" in output("wrong-statement")["diagnostic"]
assert "goal has no bound Lean statement" in output("unbound")["diagnostic"]
PYTHON
echo PROOF PUBLIC ACCEPTANCE VERIFIED
