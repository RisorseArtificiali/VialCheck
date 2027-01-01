#!/usr/bin/env python3
"""Watch check wrapper driving the cache invalidation contract.

Affected evidence is exact: a goal is affected only when none of its rows
serves and its current rows are invalidated or unknown — retained superseded
rows never count, and a valid row wins per the cache serving semantics. A
goal becomes proved only through the served receipt itself: the wrapper
re-checks every served goal with a byte-identical non-executable copy of the
Lean binary (the cache claims bind the tool digest, so a genuine hit answers
without executing anything), and decodes the receipt's proof status. Chains
come from the affected rows' explanations. Everything is bound to the
revision argument the watcher substituted and reads the frozen snapshot the
check runs in.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile

revision = sys.argv[1]
cli = os.environ.get("VC_CLI", "vialcheck")
lean = os.environ.get("LEAN", "lean")

status = subprocess.run(
    [cli, "cache", "status", "--project", ".", "--report", "obligations.json", "--lean", lean],
    capture_output=True, text=True,
)
if status.returncode != 0:
    sys.stderr.write(status.stderr)
    sys.exit(status.returncode)
report = json.loads(status.stdout)

served = {}
rows_by_goal = {}
for row in report.get("entries", []):
    goal = row.get("goal_id") or ""
    if not goal:
        continue
    rows_by_goal.setdefault(goal, []).append(row)
    if row.get("status") == "valid":
        served[goal] = True

affected = []
chains = []
for goal, rows in rows_by_goal.items():
    if goal in served:
        continue
    if any(row.get("status") in ("invalidated", "unknown") for row in rows):
        affected.append(goal)
        for row in rows:
            if row.get("status") in ("invalidated", "unknown"):
                for chain in row.get("chains") or []:
                    chains.append(" <- ".join(chain))

# A served row alone is not proof: re-check each served goal against the
# byte-identical non-executable Lean copy. A genuine cache hit decodes the
# retained receipt without executing anything; anything else fails here.
probe = tempfile.NamedTemporaryFile(prefix="lean-ro-", delete=False)
shutil.copyfile(lean, probe.name)
probe.close()
os.chmod(probe.name, 0o644)
try:
    statements = {}
    for goal in json.load(open("obligations.json", encoding="utf-8"))["goals"]:
        statements[goal["id"]] = goal.get("statement") or ""
    proved = {}
    for goal in served:
        proc = subprocess.run(
            [cli, "proof", "check", "--project", ".", "--report", "obligations.json",
             "--goal", goal, "--statement", statements.get(goal, ""),
             "--specification", "GoalSpec.lean", "--lean", probe.name],
            capture_output=True, text=True, timeout=300,
        )
        if proc.returncode != 0:
            sys.stderr.write(f"served goal did not replay without Lean execution: {goal} "
                             f"(exit {proc.returncode})\n")
            sys.exit(3)
        receipt = json.loads(proc.stdout)
        if receipt.get("version") != 1 or receipt.get("status") != "proved":
            sys.stderr.write(f"served receipt is not a checked proof: {goal}\n")
            sys.exit(3)
        proved[goal] = True
finally:
    os.unlink(probe.name)

goals = []
for goal in json.load(open("obligations.json", encoding="utf-8"))["goals"]:
    gid = goal["id"]
    goals.append({
        "id": gid,
        "status": "proved" if proved.get(gid) else "open",
        "reason": "kernel_checked" if proved.get(gid) else "unsolved_goals",
        "source": goal.get("source") or {"path": "program.blood", "line": 1, "column": 1},
        "premises": goal.get("premises") or [],
        "lemmas": [],
        "dependencies": goal.get("dependencies") or [],
        "last_failure": "",
        "reproducer": {
            "program": "vialcheck",
            "arguments": ["proof", "check", "--goal", gid, "--project", ".",
                          "--report", "obligations.json", "--specification", "GoalSpec.lean",
                          "--statement", statements.get(gid, "s"), "--mode", "automatic"],
        },
    })

sys.stdout.write(json.dumps({
    "version": 1,
    "revision": revision,
    "goals": goals,
    "affected": affected,
    "chains": chains,
}))
sys.exit(0)
