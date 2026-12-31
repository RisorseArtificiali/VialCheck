#!/usr/bin/env python3
"""Watch check wrapper driving the cache invalidation contract.

The result document carries the goal states, and the affected-goal evidence
comes from `vialcheck cache status`: affected means the entry rows whose
status is invalidated or unknown — never every reported goal, and never a
merely retained cache row. Chains are the explained graph paths of those
affected rows. Everything is bound to the revision argument the watcher
substituted, and the whole invocation reads the frozen snapshot it runs in.
"""
import os
import subprocess
import sys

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

rows = [r for r in status.stdout.splitlines() if r.strip()]
import json
report = json.loads("\n".join(rows))

serving = {}
affected = []
chains = []
for row in report.get("entries", []):
    goal = row.get("goal_id") or ""
    if not goal:
        continue
    state = row.get("status")
    if state == "valid":
        serving[goal] = True
    else:
        # invalidated or unknown: the guarantee is gone at these inputs
        affected.append(goal)
        for chain in row.get("chains") or []:
            chains.append(" <- ".join(chain))

goals = []
for goal in json.load(open("obligations.json", encoding="utf-8"))["goals"]:
    gid = goal["id"]
    goals.append({
        "id": gid,
        "status": "proved" if serving.get(gid) else "open",
        "reason": "kernel_checked" if serving.get(gid) else "unsolved_goals",
        "source": goal.get("source") or {"path": "program.blood", "line": 1, "column": 1},
        "premises": goal.get("premises") or [],
        "lemmas": [],
        "dependencies": goal.get("dependencies") or [],
        "last_failure": "",
        "reproducer": {
            "program": "vialcheck",
            "arguments": ["proof", "check", "--goal", gid, "--project", ".",
                          "--report", "obligations.json", "--specification", "GoalSpec.lean",
                          "--statement", goal.get("statement") or "s", "--mode", "automatic"],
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
