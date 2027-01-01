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
unset PYTHONOPTIMIZE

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

# Matched named inputs: a hard precondition of the comparison — both legs
# must start from the same canonical public workload and the same tool
# identity (the fixture digests are asserted identical across legs).
for key in ("descriptor_sha256", "specification_sha256", "program_sha256"):
    assert disk["workload"][key] == persistent["workload"][key], (
        "initial workload digests differ across clients",
        key, disk["workload"][key], persistent["workload"][key])
assert disk["tools"]["lean_sha256"] == persistent["tools"]["lean_sha256"], (
    "the legs were measured with different Lean identities")
for key in ("premise_descriptor_sha256", "interrupt_descriptor_sha256"):
    assert disk[key] == persistent[key], ("edited workload digests differ", key)
for disk_key, watch_key in (("clean_reference", "clean_reference_initial"),
                            ("clean_reference_edited", "clean_reference_edited"),
                            ("clean_reference_interrupted", "clean_reference_interrupted")):
    assert disk[disk_key] == persistent[watch_key], ("clean references differ", disk_key)

def median(values):
    return int(statistics.median(values)) if values else None

def scope(values):
    return {"min": min(values), "median": median(values), "max": max(values),
            "n": len(values)}

def step_runs(steps, name):
    for s in steps:
        if s["step"] == name:
            return s["runs"]
    raise AssertionError("missing step %s" % name)

def action_peak(run):
    """Sampled whole-tree peak of one action; the direct-child sample bounds
    it where the tree scan missed a short-lived action (it is a subset of
    the tree, so the max is a lower bound, never an overestimate)."""
    return max(run.get("tree_peak_kb", 0), run.get("rss_peak_kb", 0))

def disk_revision(runs):
    return {
        "wall_ms": sum(r["wall_ms"] for r in runs),
        "cpu_ms": sum(r["cpu_ms"] for r in runs),
        "tree_peak_kb": max(action_peak(r) for r in runs),
    }

def disk_served_unit(i):
    """One served revision on the disk side: the same five sequential
    per-goal actions the resident check answers inside one completion.
    The actions run sequentially, so the unit wall/CPU is the sum and the
    unit resident peak is the max over the five non-overlapping actions."""
    runs = [step_runs(disk["steps"], "hit-" + fn)[i] for fn in served_goals]
    assert len(runs) == len(served_goals)
    return disk_revision(runs)

# The five served goals come from the disk protocol itself.
served_goals = sorted({s["step"][len("hit-"):] for s in disk["steps"]
                       if s["step"].startswith("hit-")})
assert len(served_goals) == 5, served_goals
for fn in served_goals:
    assert len(step_runs(disk["steps"], "hit-" + fn)) == repetitions, fn

# One resident served revision: the check answers the same five goals.
persistent_served = persistent["runs"][:repetitions]
assert all(not r.get("observed_lean_subprocess") for r in persistent_served)
adjust = overhead["debounce_settle_ms"] + overhead["snapshot_copy_ms_measured"]

disk_served_units = [disk_served_unit(i) for i in range(repetitions)]

# The premise-edit revision: the disk unit sums the four invalidated-goal
# recompute actions AND the disjoint serve; the persistent completion
# recomputes the four invalidated goals and serves the disjoint one inside
# the same resident check.
premise_recompute_goals = sorted(
    {s["step"][len("edit-premise-"):] for s in disk["steps"]
     if s["step"].startswith("edit-premise-")
     and s["step"] != "edit-premise-disjoint-survives"})
assert len(premise_recompute_goals) == 4, premise_recompute_goals
premise_disk_actions = [step_runs(disk["steps"], "edit-premise-" + fn)[0]
                        for fn in premise_recompute_goals]
premise_disk_actions.append(step_runs(disk["steps"], "edit-premise-disjoint-survives")[0])
premise_disk_unit = disk_revision(premise_disk_actions)
premise_persistent_run = persistent["runs"][repetitions]
assert premise_persistent_run.get("observed_lean_subprocess") is True

classes = {}
classes["revision served unit wall ms (disk: the five goal actions summed, raw)"] = \
    scope([u["wall_ms"] for u in disk_served_units])
classes["revision served unit wall ms (persistent: one resident revision, raw)"] = \
    scope([r["wall_ms"] for r in persistent_served])
classes["revision served unit wall ms (persistent, settle/snapshot-adjusted: sensitivity view)"] = \
    scope([max(0, r["wall_ms"] - adjust) for r in persistent_served])
classes["revision served unit cpu"] = {
    "disk_ms_scope": scope([u["cpu_ms"] for u in disk_served_units]),
    "persistent_ticks_scope": scope([r["cpu_ticks"] for r in persistent_served]),
    "clock_ticks_per_second": persistent.get("clock_ticks_per_second"),
    "quantum_note": "disk CPU sums reaped-children rusage per unit in "
                    "milliseconds; persistent CPU sums the same revision "
                    "work as the watch tree's utime+stime+cutime+cstime "
                    "tick delta, quantized at 1/CLK_TCK (%dms here) — the "
                    "units are the same revision work and the quantization "
                    "difference is stated, not treated as directly "
                    "comparable raw values" % (
                        1000 // persistent.get("clock_ticks_per_second", 100)
                        if persistent.get("clock_ticks_per_second") else 10),
}
classes["revision served unit resident peak KB (sampled whole tree, both sides)"] = {
    "disk_unit_scope": scope([u["tree_peak_kb"] for u in disk_served_units]),
    "persistent_run_scope": scope([r["tree_peak_kb"] for r in persistent_served]),
    "note": "both sides sampled over the process tree; the disk unit is "
            "the max over the five non-overlapping actions (the "
            "direct-child sample bounds short-lived misses), the "
            "persistent unit is the resident tree during the revision",
}
classes["premise-edit revision unit wall ms (raw)"] = {
    "disk_unit": premise_disk_unit["wall_ms"],
    "persistent_run": premise_persistent_run["wall_ms"],
    "persistent_settle_snapshot_adjusted_sensitivity":
        max(0, premise_persistent_run["wall_ms"] - adjust),
    "note": "both units cover the same revision: four invalidated-goal "
            "recomputes plus the disjoint serve",
}
classes["premise-edit revision unit cpu"] = {
    "disk_ms_unit": premise_disk_unit["cpu_ms"],
    "persistent_ticks": premise_persistent_run["cpu_ticks"],
    "clock_ticks_per_second": persistent.get("clock_ticks_per_second"),
    "quantum_note": classes["revision served unit cpu"]["quantum_note"],
}
classes["premise-edit revision unit resident peak KB (sampled whole tree)"] = {
    "disk_unit": premise_disk_unit["tree_peak_kb"],
    "persistent_run": premise_persistent_run["tree_peak_kb"],
}
recovery_watch = persistent["runs"][-1]
classes["recovery revision unit (same interrupted edit)"] = {
    "disk": disk_revision([step_runs(disk["steps"], "restart-" + fn)[0]
                           for fn in served_goals]),
    "persistent": {key: recovery_watch[key] for key in ("wall_ms", "cpu_ticks", "tree_peak_kb")},
    "persistent_watch_startup_ms": persistent["sessions"][-1]["startup_wall_ms"],
    "clock_ticks_per_second": persistent["clock_ticks_per_second"],
    "note": "wall spans the five disk actions or the resident completion after a watch is ready; "
            "watch startup is recorded separately up to the watch_start event",
}

idle = [s["idle_tree_kb"] for s in persistent["sessions"] if s.get("idle_tree_kb")]
classes["resident footprint kb"] = {
    "persistent_idle_tree_median": median(idle),
    "series_high_water_note": "the per-side series rusage high-water marks "
                              "are in the raw protocols (disk "
                              "tree_peak_rss_kb, persistent "
                              "tree_peak_rss_kb); they are single-process "
                              "maxima, not sums of concurrent residents",
}

disk_step_names = [s["step"] for s in disk["steps"]]
classes["series events (real tool change and restart, from the raw protocols)"] = {
    "disk": {
        "changed_identity_miss_probes": sum(
            1 for s in disk_step_names if s.startswith("tool-switch-miss-")),
        "changed_identity_recomputes": sum(
            1 for s in disk_step_names if s.startswith("tool-switch-recompute-")),
        "second_identity_stale_probes": sum(
            1 for s in disk_step_names if s.startswith("tool-change-stale-probe-")),
        "interrupted_in_flight_check": any(
            s["step"] == "interrupt-kill" for s in disk["steps"]),
        "no_stale_probe_after_interrupt": any(
            s["step"] == "interrupt-no-stale-probe" for s in disk["steps"]),
        "restart_recomputes": sum(
            1 for s in disk_step_names if s.startswith("restart-")),
        "tool_recency": disk.get("tool_recency"),
        "interrupt_recovery": disk.get("interrupt_recovery"),
    },
    "persistent": {
        "changed_identity_miss_probe_session": any(
            s["label"].startswith("changed-tool miss probe")
            for s in persistent["sessions"]),
        "changed_identity_recompute_session": any(
            s["label"].startswith("changed tool identity recompute")
            for s in persistent["sessions"]),
        "interrupted_run_published_no_completion": bool(persistent.get("interrupt")),
        "restart_reproduced_reference": "reproduced" in persistent.get(
            "interrupt_recovery", ""),
        "tool_recency": persistent.get("tool_recency"),
        "interrupt_recovery": persistent.get("interrupt_recovery"),
    },
}

controls = {
    "per_state_references": all(
        k in persistent for k in (
            "clean_reference_initial", "clean_reference_edited",
            "clean_reference_tool_switch", "clean_reference_interrupted")),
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
    "same_unit_measurements": all(
        "tree_peak_kb" in r
        for s in disk["steps"] for r in s["runs"] if "wall_ms" in r)
    and "clock_ticks_per_second" in persistent,
    "matched_named_inputs": (
        disk["workload"] == persistent["workload"]
        and disk["tools"]["lean_sha256"] == persistent["tools"]["lean_sha256"]
        and disk["repetitions"] == persistent["repetitions"]
        and disk["premise_descriptor_sha256"] == persistent["premise_descriptor_sha256"]
        and disk["interrupt_descriptor_sha256"] == persistent["interrupt_descriptor_sha256"]),
}
completed = mode == "measure" and all(controls.values())

disk_served_median = classes[
    "revision served unit wall ms (disk: the five goal actions summed, raw)"]["median"]
persistent_raw_median = classes[
    "revision served unit wall ms (persistent: one resident revision, raw)"]["median"]
persistent_adj_median = classes[
    "revision served unit wall ms (persistent, settle/snapshot-adjusted: "
    "sensitivity view)"]["median"]
disk_served_scope = classes[
    "revision served unit wall ms (disk: the five goal actions summed, raw)"]
persistent_raw_scope = classes[
    "revision served unit wall ms (persistent: one resident revision, raw)"]
idle_kb = classes["resident footprint kb"]["persistent_idle_tree_median"]
if not completed:
    recommendation = (
        "not counted: this pair is a %s run — a completed pair requires "
        "--measure with every control holding (%s). Raw outcomes above are "
        "not qualification." % (mode, ", ".join(
            k for k, ok in controls.items() if not ok) or "all controls hold"))
elif (disk_served_median is not None and persistent_raw_median is not None
      and persistent_raw_median < disk_served_median):
    recommendation = (
        "on this workload and host (load recorded in load.log, "
        "repetitions=%d) the resident session's raw served-revision median "
        "(%dms, scope %d-%d) is below the disk client's summed "
        "five-action median (%dms, scope %d-%d): amortizing the per-check "
        "CLI startup across a resident session pays for its idle footprint "
        "(%dKB) on this series; the settle/snapshot-adjusted sensitivity "
        "view is %dms; re-run idle before relying on the margin."
        % (repetitions, persistent_raw_median, persistent_raw_scope["min"],
           persistent_raw_scope["max"], disk_served_median,
           disk_served_scope["min"], disk_served_scope["max"], idle_kb,
           persistent_adj_median))
else:
    recommendation = (
        "on this workload and host (load recorded in load.log, "
        "repetitions=%d) the disk client's summed five-action served-revision "
        "median (%dms, scope %d-%d) is at or below the resident session's "
        "raw median (%dms, scope %d-%d): keep the disk cache as the reuse "
        "path; the resident mode adds an idle footprint (%dKB) and a "
        "staleness surface without a measured raw latency win here; the "
        "settle/snapshot-adjusted sensitivity view of the persistent median "
        "is %dms." % (repetitions, disk_served_median,
                      disk_served_scope["min"], disk_served_scope["max"],
                      persistent_raw_median, persistent_raw_scope["min"],
                      persistent_raw_scope["max"], idle_kb,
                      persistent_adj_median))

report = {
    "completed_pair": completed,
    "mode": mode,
    "repetitions": repetitions,
    "unit_contract": "one served revision = the same five goal checks on "
                     "both sides (disk: five sequential one-shot actions "
                     "summed; persistent: one resident completion); one "
                     "premise-edit revision = four invalidated-goal "
                     "recomputes plus the disjoint serve on both sides; "
                     "raw observed wall is primary, the settle/snapshot "
                     "adjustment is a sensitivity view; CPU is accounted "
                     "on the same revision units with the quantization "
                     "stated; resident peaks are sampled whole-tree on "
                     "both sides",
    "controls": controls,
    "descriptor_sha256_by_state": {
        "initial": disk["workload"]["descriptor_sha256"],
        "premise_edit": disk["premise_descriptor_sha256"],
        "interrupted_edit": disk["interrupt_descriptor_sha256"],
    },
    "load_log": load.strip(),
    "no_processes_stopped": True,
    "classes": classes,
    "recommendation": recommendation,
}
(out / "comparison.json").write_text(json.dumps(report, indent=2) + "\n")
lines = ["E12 comparison (mode=%s, repetitions=%d, completed=%s)"
         % (mode, repetitions, completed)]
lines.append("unit contract: %s" % report["unit_contract"])
for name, values in classes.items():
    lines.append("%s: %s" % (name, values))
lines.append("controls: %s" % controls)
lines.append("load:")
lines.extend("  " + l for l in load.strip().splitlines())
lines.append("recommendation: %s" % recommendation)
(out / "report.txt").write_text("\n".join(lines) + "\n")
print("\n".join(lines))
PY
