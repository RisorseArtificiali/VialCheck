#!/usr/bin/env python3
"""Persistent-session check: the real verification path, bound to a revision.

For each goal of the frozen snapshot's obligation report this wrapper runs
the production `vialcheck proof check` — served goals answer from the cache
without executing Lean, invalidated goals recompute with the session's tool
— and composes a watch-v1 result document. The affected evidence is
snapshotted from `cache status` BEFORE any recomputation, so it names the
invalidation the run resolves; goal states reflect the receipts after the
checks. The document is bound to the revision argument the watcher
substituted; nothing is claimed that was not observed.
"""
import json
import os
import subprocess
import sys

revision = sys.argv[1]
cli = os.environ.get("VC_CLI", "vialcheck")
lean = os.environ.get("LEAN", "lean")

report = json.load(open("obligations.json", encoding="utf-8"))

# Affected evidence first: the rows invalidated at these inputs, before this
# run recomputes anything. Retained superseded rows never count; a valid row
# wins per the cache serving semantics.
status = subprocess.run(
    [cli, "cache", "status", "--project", ".", "--report", "obligations.json",
     "--lean", lean],
    capture_output=True, text=True,
)
if status.returncode != 0:
    sys.stderr.write(status.stderr)
    sys.exit(status.returncode)
rows = json.loads(status.stdout)
served = set()
affected = []
chains = []
for row in rows.get("entries", []):
    goal = row.get("goal_id") or ""
    if not goal:
        continue
    if row.get("status") == "valid":
        served.add(goal)
for row in rows.get("entries", []):
    goal = row.get("goal_id") or ""
    if goal and goal not in served and row.get("status") in ("invalidated", "unknown"):
        if goal not in affected:
            affected.append(goal)
        for chain in row.get("chains") or []:
            chains.append(" <- ".join(chain))

goals = []
for goal in report["goals"]:
    gid = goal["id"]
    proc = subprocess.run(
        [cli, "proof", "check", "--project", ".", "--report", "obligations.json",
         "--goal", gid, "--statement", goal.get("statement") or "",
         "--specification", "GoalSpec.lean", "--lean", lean],
        capture_output=True, text=True, timeout=600,
    )
    proved = proc.returncode == 0
    if proved:
        receipt = json.loads(proc.stdout)
        proved = receipt.get("version") == 1 and receipt.get("status") == "proved"
    goals.append({
        "id": gid,
        "status": "proved" if proved else "open",
        "reason": "kernel_checked" if proved else "unsolved_goals",
        "source": goal.get("source") or {"path": "program.blood", "line": 1, "column": 1},
        "premises": goal.get("premises") or [],
        "lemmas": [],
        "dependencies": goal.get("dependencies") or [],
        "last_failure": "" if proved else "check did not produce a checked proof",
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
