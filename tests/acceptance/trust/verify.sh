#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
bash "$root/tests/trust/check.sh" "$work"
python3 - "$work" <<'PYTHON'
import json
from pathlib import Path
import sys
d=Path(sys.argv[1])
for target in ("bir","wasm"):
    report=json.loads((d/f"{target}-trust.json").read_text())
    assert report["ok"] and report["root"]["target"]==target,report
    nodes={entry["node"]["id"]:entry for entry in report["nodes"]}
    assert nodes["provider"]["relation"]=="indirect",nodes
    assert nodes["memory"]["node"]["status"]=="assumed",nodes
    assert nodes[f"{target}.control"]["node"]["status"]=="checked",nodes
    assert report["manual_mappings"]==[f"{target}.mapping"],report
    assert report["actual_axioms"]==(["propext"] if target=="bir" else []),report
    assert f"{'wasm' if target=='bir' else 'bir'}.root" not in nodes
PYTHON
echo 'TRUST GRAPH ACCEPTANCE VERIFIED'
