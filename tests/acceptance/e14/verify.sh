#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
output=${1:-$(mktemp -d)}
unset PYTHONOPTIMIZE
mkdir -p "$output"
output=$(cd -- "$output" && pwd)

runtime=${OCI_RUNTIME:-docker}

# --- run the reproducible study ---------------------------------------------
study=$(mktemp -d "$output/study.XXXXXX")
repeat=$(mktemp -d "$output/study-repeat.XXXXXX")
bash "$root/experiments/e14/offline.sh" "$runtime" "$study" \
    > "$output/study-run.log" 2>&1

# --- assert the recorded study (2.6-22) --------------------------------------
python3 - "$study/inventory.json" <<'PYTHON'
import json
import sys

inv = json.load(open(sys.argv[1], encoding="utf-8"))
assert inv["schema_version"] == 1, inv
assert inv["study"] == "e14-offline-verification", inv
staged = inv["staged_inputs"]
paths = {e["path"] for e in staged}
assert {"bin/vialcheck", "share/vialcheck/examples/empty.wasm",
        "tools/wasm-tools"} <= paths, paths
for entry in staged:
    assert entry["bytes"] > 0 and len(entry["sha256"]) == 64, entry
assert inv["bundle_bytes"] > 0, inv
assert inv["offline_run"]["network"] == "none", inv
assert inv["offline_run"]["outcome"] == "valid", inv
assert inv["offline_run"]["exit"] == 0, inv
assert inv["offline_run"]["wall_ms"] >= 0, inv
assert inv["tool_identities"]["wasm_tools_version"], inv
assert inv["platform"]["container_arch"], inv
# 2.6-23: the missing pinned input failed explicitly without a fetch.
missing = inv["missing_input_run"]
assert missing["removed"] == "tools/wasm-tools", missing
assert missing["outcome"] == "validator_unavailable", missing
assert missing["exit"] == 2, missing
assert missing["fetched"] is False, missing
# 2.6-24: the OCI delivery evaluation and the honest blockers.
assert "oci_delivery" in inv and inv["oci_delivery"]["evaluated"] is True, inv
assert "blockers" in inv and inv["blockers"], inv
assert inv["comparison_to_portable_mode"]["status"] == "not-run", inv
print("study inventory verified")
PYTHON

# --- the offline procedure is deterministic on re-run ------------------------
bash "$root/experiments/e14/offline.sh" "$runtime" "$repeat" \
    > "$output/study-repeat.log" 2>&1
python3 - "$study/inventory.json" "$repeat/inventory.json" <<'PYTHON'
import json
import sys
first = json.load(open(sys.argv[1], encoding="utf-8"))
second = json.load(open(sys.argv[2], encoding="utf-8"))
for key in ("staged_inputs", "bundle_bytes", "tool_identities",
            "missing_input_run", "blockers"):
    assert first[key] == second[key], key
print("study repeat verified")
PYTHON

# --- real portable comparison: both legs execute the same checked replay ---
cp "$study/inventory.json" "$output/inventory.json"
if ! CLI="$study/build/vialcheck" bash "$root/experiments/e14/compare-50.sh" "$runtime" "$output" \
    > "$output/compare.log" 2>&1; then
    cat "$output/compare.log" >&2
    exit 1
fi
python3 - "$output/comparison.json" <<'PYTHON'
import json
import sys
from pathlib import Path

comparison = json.loads(Path(sys.argv[1]).read_text())
assert comparison["status"] == "measured" and comparison["legs_match"], comparison
ordinary, isolated = (comparison[key] for key in ("ordinary_leg", "isolated_leg"))
for leg in (ordinary, isolated):
    assert leg["outcome"] == "accepted", leg
    assert (leg["exit"], leg["structural_exit"], leg["validate_exit"], leg["kernel_exit"]) == (0, 0, 0, 0), leg
    assert leg["wall_ms"] > 0, leg
assert ordinary["input_sha256"] == isolated["input_sha256"]
assert all(len(value) == 64 for value in isolated["input_sha256"].values())
assert ordinary["network_namespace"] != isolated["network_namespace"]
assert isolated["interfaces"] == ["lo"], isolated
assert comparison["isolated_network_fetch"] is False
assert comparison["portable_bundle_bytes"] > 0 and comparison["external_lean_installation_bytes"] > 0
print("same-input isolated and ordinary Lean replay verified")
PYTHON

echo "E14 OFFLINE VERIFICATION ACCEPTANCE VERIFIED"
