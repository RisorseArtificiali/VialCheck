#!/usr/bin/env bash
# Public acceptance entry point for issue #38 (incremental correctness and
# daily latency against the #36 cache). Takes inputs from the clean checkout
# and documented prerequisites. Returns zero only when every expected result,
# including each blocking control, matches.
#
# Prerequisites: blood (with BLOOD_STD_STORE) and Lean 4 (LEAN, default lean).
# The latency leg is a SCOPED PILOT: it runs on whatever host executes this
# script and claims no latency qualification (see the recorded blocker).
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
output=${1:-$(mktemp -d)}
lean=${LEAN:-lean}
unset PYTHONOPTIMIZE
mkdir -p "$output"
output=$(cd -- "$output" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

command -v blood >/dev/null || { echo "blood not found in PATH" >&2; exit 1; }
command -v "$lean" >/dev/null || { echo "LEAN executable not found: $lean" >&2; exit 1; }

# Verify historical calibration and reference-host refusals without sampling.
python3 "$root/benchmarks/performance/replay_baseline.py" "$root" "$output/e5-replay.json" \
    > "$output/e5-replay.log" 2>&1 || { cat "$output/e5-replay.log" >&2; exit 1; }
bash "$root/benchmarks/performance/reference_run.sh" selftest "$root" "$output/reference-selftest" \
    > "$output/reference-selftest.log" 2>&1 || { cat "$output/reference-selftest.log" >&2; exit 1; }

sh "$root/build.sh" "$work/bin" > "$output/build.log" 2>&1
cli="$work/bin/vialcheck"

# --- correctness: every incremental verdict equals the clean verdict --------
bash "$root/benchmarks/performance/incremental.sh" correctness "$cli" "$lean" "$root" "$output" \
    > "$output/correctness.log" 2>&1 || {
    cat "$output/correctness.log" >&2; echo "performance: correctness leg failed" >&2; exit 1; }

# --- blocking controls: invalid reuse and divergent verdicts are DETECTED ---
bash "$root/benchmarks/performance/incremental.sh" controls "$cli" "$lean" "$root" "$output" \
    > "$output/controls.log" 2>&1 || {
    cat "$output/controls.log" >&2; echo "performance: a blocking control was not detected" >&2; exit 1; }

# --- latency pilot (scoped; no qualification claim) -------------------------
bash "$root/benchmarks/performance/incremental.sh" latency "$cli" "$lean" "$root" "$output" \
    > "$output/latency.log" 2>&1 || {
    cat "$output/latency.log" >&2; echo "performance: latency pilot failed to run" >&2; exit 1; }

# --- assertions ----------------------------------------------------------------
python3 - "$output" <<'PY'
import json, sys
from pathlib import Path
out = Path(sys.argv[1])

correctness = json.loads((out / "correctness.json").read_text())
# 2.4-10: all regression verdicts agree with clean runs; zero invalid reuses.
rows = correctness["rows"]
assert rows["cold"] == rows["clean"], rows
assert rows["unchanged"] == rows["clean"], rows
assert rows["localized"] == rows["localized-clean"], rows
assert rows["unrelated"] == rows["unrelated-clean"], rows
assert correctness["invalid_reuse_count"] == 0, correctness

controls = json.loads((out / "controls.json").read_text())
# The seeded invalid reuse (a tampered cache payload with a consistent digest
# carrying a divergent verdict) is DETECTED by the clean-vs-incremental
# comparison - a blocking outcome, never silently served.
assert controls["invalid_reuse_detected"] is True, controls
assert controls["clean"] == "proved" and controls["cached_after_tamper"] != controls["clean"], controls

latency = json.loads((out / "latency.json").read_text())
# 2.4-11 (pilot scope): raw timings recorded; no limit is claimed satisfied.
assert latency["scope"].startswith("PILOT ONLY"), latency["scope"]
assert latency["samples"] >= 3
for key in ("cold", "unchanged", "clean_no_cache"):
    assert latency["median_ms"][key] > 0, latency
assert latency["median_ms"]["unchanged"] < latency["median_ms"]["cold"], latency
# 2.4-12: resources, cache and bundle sizes, failures, sample identities.
for key in ("cpu", "memory", "arch", "kernel"):
    assert latency["resources"][key], latency["resources"]
assert latency["cache_bytes"] > 0 and latency["cli_bundle_bytes"] > 0, latency
assert "environment_blocker" in latency and latency["environment_blocker"], latency
# failed samples preserved: the localized pair keeps the invalid verdict rows.
assert rows["localized"] == "invalid" and rows["localized-clean"] == "invalid", rows

print("performance: incremental verdicts equal clean ones; invalid reuse and")
print("divergent verdicts detected and blocking; latency pilot recorded with")
print("resources, sizes and the environment blocker - no qualification claimed")
PY

echo "PERFORMANCE INCREMENTAL ACCEPTANCE VERIFIED (PILOT SCOPE)"
