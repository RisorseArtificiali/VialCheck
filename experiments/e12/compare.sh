#!/usr/bin/env bash
# E12 comparison entry: run the disk client and the persistent client
# sequentially over matching named inputs and edits, with repetitions and
# comparable accounting, and emit raw outcomes plus a computed
# recommendation. Snapshot and debounce overhead are recorded explicitly.
#
# The serial pair is meant to run when the machine is idle; the actual load
# is recorded around each leg and no other process is stopped. Structural
# runs are marked non-counting: only --measure runs can complete a pair.
#
# Prerequisites: blood, wasm-tools (CLI build), Lean 4 (LEAN, default
# `lean`), python3.
#
# Usage: compare.sh OUT_DIR [REPETITIONS] [--measure]
set -euo pipefail

ROOT="$(cd "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

LEAN=${LEAN:-lean}
REPETITIONS=${2:-5}
MEASURE=structural
if [ "${3:-}" = "--measure" ]; then MEASURE=measure; fi

command -v blood >/dev/null || { echo "blood not found in PATH" >&2; exit 1; }
command -v wasm-tools >/dev/null || { echo "wasm-tools not found in PATH" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 not found in PATH" >&2; exit 1; }
command -v "$LEAN" >/dev/null || { echo "LEAN executable not found: $LEAN" >&2; exit 1; }

out=$1
mkdir -p "$out"
out=$(cd "$out" && pwd)

sh "$ROOT/build.sh" "$out" >"$out/build.log" 2>&1
cli="$out/vialcheck"

# Twin workloads from the same fixture inputs: the edit series run by both
# clients is the same named series, so per-class outcomes are comparable.
for name in disk persistent; do
    project="$out/project-$name"
    mkdir -p "$project"
    cp "$ROOT/tests/fixtures/invalidate/GoalSpec.lean" "$project/"
    cp "$ROOT/tests/fixtures/invalidate/program.blood" "$project/"
done
python3 - "$ROOT" "$out" <<'PY'
import hashlib, json, sys
from pathlib import Path
root, out = Path(sys.argv[1]), Path(sys.argv[2])
descriptor = json.loads((root / "tests/fixtures/invalidate/descriptor.json").read_text())
for name in ("disk", "persistent"):
    project = out / ("project-%s" % name)
    doc = json.loads(json.dumps(descriptor))
    doc["specification_sha256"] = hashlib.sha256(
        (project / "GoalSpec.lean").read_bytes()).hexdigest()
    (project / "descriptor.json").write_text(json.dumps(doc))
PY

# The persistent client's debounce and snapshot overhead, recorded
# explicitly: the settle window is configuration; the snapshot cost is
# measured by copying the whole project the way each run's staging does.
python3 - "$out" "$ROOT" <<'PY' >>"$out/overhead.json"
import json, shutil, sys, tempfile, time
from pathlib import Path
out, root = Path(sys.argv[1]), Path(sys.argv[2])
project = out / "project-persistent"
with tempfile.TemporaryDirectory() as tmp:
    started = time.monotonic()
    shutil.copytree(project, tmp, dirs_exist_ok=True)
    snapshot_ms = int((time.monotonic() - started) * 1000)
print(json.dumps({
    "debounce_settle_ms": 400,
    "snapshot_copy_ms_measured": snapshot_ms,
    "note": "persistent wall times include the settle window and the "
            "per-run private snapshot copy; both are listed so raw times "
            "can be adjusted explicitly",
}))
PY

echo "load before disk leg: $(cat /proc/loadavg)" | tee "$out/load.log"
python3 "$ROOT/experiments/e12/session.py" --client disk --cli "$cli" \
    --root "$ROOT" --project "$out/project-disk" --lean "$LEAN" \
    --out "$out/disk" --repetitions "$REPETITIONS" >"$out/disk.log" 2>&1
echo "load after disk leg: $(cat /proc/loadavg)" | tee -a "$out/load.log"

PERSISTENT_FLAG=""
if [ "$MEASURE" = "measure" ]; then PERSISTENT_FLAG="--measure"; fi
echo "load before persistent leg: $(cat /proc/loadavg)" | tee -a "$out/load.log"
python3 "$ROOT/experiments/e12/session.py" --client persistent --cli "$cli" \
    --root "$ROOT" --project "$out/project-persistent" --lean "$LEAN" \
    --out "$out/persistent" --repetitions "$REPETITIONS" $PERSISTENT_FLAG \
    >"$out/persistent.log" 2>&1
echo "load after persistent leg: $(cat /proc/loadavg)" | tee -a "$out/load.log"

python3 - "$out" "$MEASURE" "$REPETITIONS" <<'PY'
import json, statistics, sys
from pathlib import Path

out, mode, repetitions = Path(sys.argv[1]), sys.argv[2], int(sys.argv[3])
disk = json.loads((out / "disk/measurements.json").read_text())
persistent = json.loads((out / "persistent/measurements.json").read_text())
overhead = json.loads((out / "overhead.json").read_text())
load = (out / "load.log").read_text()

def wall(steps, prefix, exclude=()):
    return [r["wall_ms"] for s in steps
            if s["step"].startswith(prefix) and s["step"] not in exclude
            for r in s["runs"] if "wall_ms" in r]

def median(values):
    return int(statistics.median(values)) if values else None

classes = {}
hits = wall(disk["steps"], "hit-")
classes["served/hit wall ms (disk)"] = {
    "min": min(hits), "median": median(hits), "max": max(hits), "n": len(hits)}
served = [r["wall_ms"] for r in persistent["runs"]
          if not r.get("observed_lean_subprocess")][:repetitions]
adjust = overhead["debounce_settle_ms"] + overhead["snapshot_copy_ms_measured"]
classes["served wall ms (persistent, raw)"] = {
    "min": min(served), "median": median(served), "max": max(served),
    "n": len(served),
    "overhead_included_ms": adjust,
}
adjusted = [max(0, w - adjust) for w in served]
classes["served wall ms (persistent, overhead-adjusted)"] = {
    "min": min(adjusted), "median": median(adjusted), "max": max(adjusted),
    "n": len(adjusted)}

premise_disk = wall(disk["steps"], "edit-premise-", exclude=("edit-premise-disjoint-survives",))
premise_persistent = [r["wall_ms"] for r in persistent["runs"][repetitions:repetitions + 1]]
classes["premise-edit recompute wall ms"] = {
    "disk": premise_disk, "persistent": premise_persistent}

cpu_hits = [r["cpu_ms"] for s in disk["steps"] if s["step"].startswith("hit-")
            for r in s["runs"] if "cpu_ms" in r]
cpu_served = [r["cpu_ticks"] for r in persistent["runs"]
              if not r.get("observed_lean_subprocess")][:repetitions]
classes["cpu per served run"] = {
    "disk_ms_median": median(cpu_hits),
    "persistent_ticks_median": median(cpu_served),
    "note": "ticks are the watch process tree (utime+stime+cutime+cstime); "
            "ms are reaped direct children — different granularities, raw "
            "values only",
}

idle = [s["idle_tree_kb"] for s in persistent["sessions"] if s.get("idle_tree_kb")]
classes["resident footprint kb"] = {
    "persistent_idle_tree_median": median(idle),
    "persistent_run_tree_peak_max": max(
        (r["tree_peak_kb"] for r in persistent["runs"]), default=None),
    "disk_direct_child_peak_max": max(
        (r["rss_peak_kb"] for s in disk["steps"] for r in s["runs"]
         if "rss_peak_kb" in r),
        default=None),
}

controls = {
    "per_state_references": all(
        k in persistent for k in (
            "clean_reference_initial", "clean_reference_edited",
            "clean_reference_tool_switch")),
    "miss_probe_before_recompute": any(
        s["label"].startswith("changed-tool miss probe") for s in persistent["sessions"])
    and persistent["sessions"].index(
        next(s for s in persistent["sessions"]
             if s["label"].startswith("changed-tool miss probe"))) <
        persistent["sessions"].index(
        next(s for s in persistent["sessions"]
             if s["label"].startswith("changed tool identity recompute"))),
    "original_identity_cache_populated": "original_identity_cache_populated"
        in persistent,
    "snapshot_cache_writes_recorded": "snapshot_cache_writes" in persistent,
    "observed_lean_subprocess_label": all(
        "observed_lean_subprocess" in r for r in persistent["runs"]),
    "idle_footprint_measured": bool(idle),
    "overhead_explicit": bool(overhead.get("snapshot_copy_ms_measured") is not None),
}
completed = mode == "measure" and all(controls.values())

served_median = classes["served wall ms (persistent, overhead-adjusted)"]["median"]
hit_median = classes["served/hit wall ms (disk)"]["median"]
if not completed:
    recommendation = (
        "not counted: this pair is a %s run — a completed pair requires "
        "--measure with every control holding (%s). Raw outcomes above are "
        "not qualification." % (mode, ", ".join(
            k for k, ok in controls.items() if not ok) or "all controls hold"))
elif served_median is not None and hit_median is not None and served_median < hit_median:
    recommendation = (
        "on this workload and host (load recorded in load.log, "
        "repetitions=%d) the resident session's overhead-adjusted served "
        "median (%dms) is below the disk client's (%dms): amortizing the "
        "per-check CLI startup across a resident session pays for its idle "
        "footprint (%dKB) on this series; re-run idle before relying on "
        "the margin." % (repetitions, served_median, hit_median,
                         classes["resident footprint kb"]["persistent_idle_tree_median"]))
else:
    recommendation = (
        "on this workload and host (load recorded in load.log, "
        "repetitions=%d) the disk client's served median (%dms) is at or "
        "below the resident session's overhead-adjusted median (%dms): "
        "keep the disk cache as the reuse path; the resident mode adds an "
        "idle footprint (%dKB) and a staleness surface without a measured "
        "latency win here." % (repetitions, hit_median, served_median,
                               classes["resident footprint kb"]["persistent_idle_tree_median"]))

report = {
    "completed_pair": completed,
    "mode": mode,
    "repetitions": repetitions,
    "controls": controls,
    "load_log": load.strip(),
    "no_processes_stopped": True,
    "classes": classes,
    "recommendation": recommendation,
}
(out / "comparison.json").write_text(json.dumps(report, indent=2) + "\n")
lines = ["E12 comparison (mode=%s, repetitions=%d, completed=%s)"
         % (mode, repetitions, completed)]
for name, values in classes.items():
    lines.append("%s: %s" % (name, values))
lines.append("controls: %s" % controls)
lines.append("load:")
lines.extend("  " + l for l in load.strip().splitlines())
lines.append("recommendation: %s" % recommendation)
(out / "report.txt").write_text("\n".join(lines) + "\n")
print("\n".join(lines))
PY
