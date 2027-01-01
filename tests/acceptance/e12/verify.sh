#!/usr/bin/env bash
# Public acceptance entry point for issue #40 (E12 persistent verifier
# versus disk cache). Takes inputs from the clean checkout and documented
# prerequisites. Uses an isolated output directory. Returns zero only when
# every expected result, including each negative control, matches.
#
# Prerequisites: blood, wasm-tools (CLI build), Lean 4 (LEAN, default
# `lean`), python3. The obligation workload needs no paired capture tools.
#
# The study compares the shipped disk cache against a persistent session
# over the watch-v1 interface. The persistent leg is exercised structurally
# here (revisions, tool identities, interrupted-run recovery, parity and
# accounting asserted; resident Lean only when observed); the comparative
# measurement itself waits for the merged interface and a coordinated quiet
# window, so no timing is claimed as qualification in this verifier.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"

LEAN=${LEAN:-lean}

command -v blood >/dev/null || { echo "blood not found in PATH" >&2; exit 1; }
command -v wasm-tools >/dev/null || { echo "wasm-tools not found in PATH" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 not found in PATH" >&2; exit 1; }
# Resolve the Lean command to the absolute executable PATH would run (a
# found symlink is kept as the symlink path) before anything hashes it,
# and export it so the child scripts see the same absolute path.
LEAN=$(command -v -- "$LEAN") || { echo "LEAN executable not found: ${LEAN:-lean}" >&2; exit 1; }
export LEAN

out=$(mktemp -d "${TMPDIR:-/tmp}/vialcheck-e12-test.XXXXXX")
trap 'rm -rf "$out"' EXIT HUP INT TERM

fail() { echo "e12: FAIL $1" >&2; exit 1; }

# Stage 1: the disk-only baseline with the full edit/toolchain/interrupt
# series and resource accounting.
bash "$ROOT/experiments/e12/measure.sh" "$out/run" 3 >"$out/measure.log" 2>&1 \
    || { cat "$out/measure.log" >&2; fail "the measurement series failed"; }

python3 - "$out/run/measurements/measurements.json" "$LEAN" <<'PY'
import hashlib, json, platform, sys
from pathlib import Path

measurements = json.loads(Path(sys.argv[1]).read_text())
assert measurements["client"] == "disk", measurements["client"]

# The measurement protocol records the platform, workload digests, tool
# pins, repetitions and cache state (the issue 6 contract).
for field in ("platform", "workload", "tools", "repetitions", "steps"):
    assert field in measurements, field
assert measurements["platform"]["system"] == platform.system()
assert len(measurements["workload"]["descriptor_sha256"]) == 64
assert len(measurements["workload"]["specification_sha256"]) == 64
assert measurements["tools"]["lean_sha256"] == hashlib.sha256(
    Path(sys.argv[2]).read_bytes()).hexdigest()

# Resource accounting is present and internally consistent for every run.
steps = measurements["steps"]
assert len(steps) >= 20, len(steps)
for step in steps:
    for run in step["runs"]:
        if step["step"] in ("clean-reference", "cold-counts", "interrupt-kill",
                            "interrupt-no-stale-probe", "edit-premise-disjoint-survives"):
            continue
        assert run["wall_ms"] > 0, (step["step"], run)
        assert run["cpu_ms"] >= 0, (step["step"], run)
        assert run["rss_peak_kb"] >= 0, (step["step"], run)
        assert run["tree_peak_kb"] >= 0, (step["step"], run)

# The measured benefit: cache-served runs are faster than a cold check.
hits = [r for s in steps if s["step"].startswith("hit-") for r in s["runs"]]
colds = [r for s in steps
         if s["step"].startswith("cold-") and s["step"] != "cold-counts"
         for r in s["runs"]]
assert hits and colds
assert max(r["wall_ms"] for r in hits) < min(r["wall_ms"] for r in colds), (
    max(r["wall_ms"] for r in hits), min(r["wall_ms"] for r in colds))
print("accounting: %d steps; hits %d-%dms vs cold %d-%dms; tree peak %dKB" % (
    len(steps), min(r["wall_ms"] for r in hits), max(r["wall_ms"] for r in hits),
    min(r["wall_ms"] for r in colds), max(r["wall_ms"] for r in colds),
    measurements["tree_peak_rss_kb"]))

# Recency: every served verdict matched the clean reference.
assert measurements["recency_mismatches"] == [], measurements["recency_mismatches"]

# Toolchain recency: a changed tool identity never served.
assert "never serves" in measurements["tool_recency"], measurements["tool_recency"]
probe_steps = [s["step"] for s in steps if s["step"].startswith("tool-change-stale-probe-")]
assert len(probe_steps) == 5, probe_steps

# Interrupt recovery: the killed in-flight check left nothing servable, and
# the restart reproduced the clean verdicts.
assert "match the clean reference" in measurements["interrupt_recovery"]
assert any(s["step"] == "interrupt-kill" for s in steps)
assert any(s["step"] == "interrupt-no-stale-probe" for s in steps)
PY

echo "disk baseline: latency, memory and recency checks verified"

# Stage 2: the persistent leg, exercised structurally on a fresh workload
# (the disk series left the shared project on its own edit series).
rc=0
python3 - "$ROOT" "$out" "$LEAN" >"$out/persistent.log" 2>&1 <<'SETUP' || rc=$?
import hashlib, json, shutil, subprocess, sys
from pathlib import Path
root, out, lean = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
project = out / "project-persistent"
project.mkdir(parents=True, exist_ok=True)
for name in ("GoalSpec.lean", "program.blood"):
    shutil.copy(root / "tests/fixtures/invalidate" / name, project / name)
descriptor = json.loads((root / "tests/fixtures/invalidate/descriptor.json").read_text())
descriptor["specification_sha256"] = hashlib.sha256(
    (project / "GoalSpec.lean").read_bytes()).hexdigest()
(project / "descriptor.json").write_text(json.dumps(descriptor))
raise SystemExit(subprocess.call(
    [sys.executable, str(root / "experiments/e12/session.py"), "--client", "persistent",
     "--cli", str(out / "run/vialcheck"), "--root", str(root),
     "--project", str(project), "--lean", lean, "--out", str(out / "persistent"),
     "--repetitions", "1"]))
SETUP
[ "$rc" -eq 0 ] || { cat "$out/persistent.log" >&2; fail "the persistent client exited $rc"; }

python3 - "$out/persistent/measurements.json" "$LEAN" "$out/run/measurements/measurements.json" <<'PY'
import hashlib, json, sys
from pathlib import Path

report = json.loads(Path(sys.argv[1]).read_text())
disk = json.loads(Path(sys.argv[3]).read_text())
assert report["client"] == "persistent", report
assert report["mode"] == "structural", report
assert report["interface"] == "watch-v1 (schemas/watch-v1.json)", report

# The protocol contract: platform, workload digests, sessions, runs.
for field in ("platform", "workload", "sessions", "runs",
              "clean_reference_initial", "clock_ticks_per_second",
              "cpu_accounting"):
    assert field in report, field
assert report["clock_ticks_per_second"] >= 1, report["clock_ticks_per_second"]
assert len(report["workload"]["descriptor_sha256"]) == 64
assert report["workload"] == disk["workload"], (report["workload"], disk["workload"])
for field in ("premise_descriptor_sha256", "interrupt_descriptor_sha256"):
    assert report[field] == disk[field], field
assert len({report["workload"]["descriptor_sha256"], report["premise_descriptor_sha256"],
            report["interrupt_descriptor_sha256"]}) == 3

# Every run is bound to a full revision and carries accounting.
assert len(report["runs"]) == 5, report["runs"]
for run in report["runs"]:
    assert len(run["revision"]) == 64, run
    assert run["wall_ms"] > 0, run
    assert run["cpu_ticks"] >= 0, run
    assert run["tree_peak_kb"] > 0, run
    assert isinstance(run["observed_lean_subprocess"], bool), run

# Session tool identities are recorded exactly; the miss probe precedes
# the recompute and uses a byte-identical copy of the changed identity.
sessions = report["sessions"]
assert len(sessions) == 5, sessions
for session in sessions:
    assert len(session["tool_sha256"]) == 64, session
    assert session["idle_tree_kb"] > 0, session
    assert session["startup_wall_ms"] >= 0, session
lean_sha = hashlib.sha256(Path(sys.argv[2]).read_bytes()).hexdigest()
assert sessions[0]["tool_sha256"] == lean_sha, sessions[0]
assert sessions[1]["tool_sha256"] == lean_sha, sessions[1]
assert sessions[2]["tool_sha256"] != lean_sha, sessions[2]
assert sessions[3]["tool_sha256"] == sessions[2]["tool_sha256"], sessions[3]
assert sessions[4]["tool_sha256"] == lean_sha, sessions[4]
labels = [s["label"] for s in sessions]
assert labels[2].startswith("changed-tool miss probe"), labels
assert labels[3].startswith("changed tool identity recompute"), labels
assert "before recompute" in sessions[2]["label"], labels

# The miss probe ran while the original-identity cache was demonstrably
# populated, and snapshots discard new cache writes.
populated = report["original_identity_cache_populated"]
assert populated["disjoint_served_under_original_identity"] is True, populated
assert populated["obligation_entries"] == 5, populated
assert report["snapshot_cache_writes"].startswith("discarded"), report

# Per-state parity references: a real --no-cache reference at each
# corresponding edited report and Lean identity, all clean.
for key in ("clean_reference_initial", "clean_reference_edited",
            "clean_reference_tool_switch", "clean_reference_interrupted"):
    assert set(report[key].values()) == {0}, (key, report[key])
assert report["clean_reference_interrupted"] == disk["clean_reference_interrupted"]

# Observed-Lean-subprocess honesty: recorded only where recomputation ran.
observed = [r["observed_lean_subprocess"] for r in report["runs"]]
assert observed == [False, True, False, True, True], observed
assert any(r["lean_peak_kb"] > 0 for r in report["runs"] if r["observed_lean_subprocess"]), report["runs"]

# Current pointer: every completed run is the current one; the interrupted
# run published no completion at all.
assert all(r["current"] is True for r in report["runs"]), report["runs"]

# Parity, recency, interrupt and recovery.
assert "never serves" in report["tool_recency"], report["tool_recency"]
assert "before any recompute" in report["tool_recency"], report["tool_recency"]
assert "no completion" in report["interrupt"], report["interrupt"]
assert "clean reference" in report["interrupt_recovery"], report["interrupt_recovery"]
assert "corresponding edited report" in report["interrupt_recovery"], report["interrupt_recovery"]
assert "only when a Lean process " in report["observed_lean_subprocess_rule"]
assert "was actually observed" in report["observed_lean_subprocess_rule"]
print("persistent leg: %d runs; observed Lean subprocess in %d; "
      "idle footprint %dKB; structural mode" % (
          len(report["runs"]), sum(observed),
          sessions[0]["idle_tree_kb"]))
PY
echo "persistent leg: revisions, tool identities, recovery, parity and accounting verified"

echo "E12 STUDY VERIFIED"
