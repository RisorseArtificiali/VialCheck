#!/usr/bin/env python3
"""Negative control: a well-formed result document bound to the WRONG
revision. The watcher must reject it before emitting any per-goal result."""
import json
import sys

revision = sys.argv[1]
doc = {
    "version": 1,
    "revision": "00" * 32,
    "goals": [{
        "id": "phantom.goal",
        "status": "proved",
        "reason": "kernel_checked",
        "source": {"path": "Phantom.blood", "line": 1, "column": 1},
        "premises": [],
        "lemmas": [],
        "dependencies": [],
        "last_failure": "",
        "reproducer": {
            "program": "vialcheck",
            "arguments": ["proof", "check", "--goal", "phantom.goal", "--project", ".",
                          "--report", "r.json", "--specification", "s.lean",
                          "--statement", "s", "--mode", "automatic"],
        },
    }],
}
sys.stdout.write(json.dumps(doc))
sys.exit(0)
