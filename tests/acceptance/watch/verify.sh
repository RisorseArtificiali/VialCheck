#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
output=${1:-$(mktemp -d)}
unset PYTHONOPTIMIZE
mkdir -p "$output"
output=$(cd -- "$output" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fixtures="$root/tests/fixtures/watch"

# The wired vialcheck CLI, built through the standard staging so the watch
# command is part of the product build.
(cd "$root" && sh build.sh "$work/bin")
cli="$work/bin/vialcheck"
test -x "$cli"

# First capability assertion: the watch command owns its usage contract.
set +e
"$cli" watch > "$work/probe.out" 2> "$work/probe.err"
probe_rc=$?
set -e
if [ "$probe_rc" -ne 2 ] || ! grep -q "usage: vialcheck watch" "$work/probe.out" "$work/probe.err"; then
    echo "FAIL: vialcheck watch usage contract (exit $probe_rc)" >&2
    cat "$work/probe.out" "$work/probe.err" >&2 2>/dev/null || true
    exit 1
fi

python3 - "$cli" "$fixtures" "$output" <<'PYTHON'
import hashlib
import json
import os
import shutil
import subprocess
import sys
import time

cli, fixtures, out_dir = sys.argv[1], sys.argv[2], sys.argv[3]

WATCHED = ["proof-receipts.json", "receipts/monotonic-spend.json", "receipts/refund-once.json"]
SETTLE = 0.4

failures = []
log = open(f"{out_dir}/runs.jsonl", "w", encoding="utf-8")

def check(label, condition, detail):
    if not condition:
        failures.append(f"{label}: {detail}")

def file_digest(path):
    try:
        with open(path, "rb") as handle:
            return hashlib.sha256(handle.read()).hexdigest()
    except OSError:
        return "absent"

def expected_revision(project):
    parts = []
    for name in WATCHED:
        parts.append(f"{name}={file_digest(os.path.join(project, name))}")
    return hashlib.sha256(";".join(parts).encode()).hexdigest()

def scenario(name, edits, max_runs, delay_initial=0):
    """Create a scratch project, run watch over a timed edit script.

    edits: list of (seconds_after_watch_start, callable) performed in order.
    Returns the parsed event stream.
    """
    project = os.path.join(out_dir, f"proj-{name}")
    shutil.rmtree(project, ignore_errors=True)
    shutil.copytree(f"{fixtures}/revisions/a", project)
    shutil.copy(f"{fixtures}/check.py", project)
    with open(os.path.join(project, "check-delay-ms"), "w", encoding="utf-8") as handle:
        handle.write(str(delay_initial))
    events_path = os.path.join(out_dir, f"events-{name}.jsonl")
    env = dict(os.environ)
    env["VC_CLI"] = cli
    with open(events_path, "w", encoding="utf-8") as stream:
        proc = subprocess.Popen(
            [cli, "watch", ".", "--watch", WATCHED[0], "--watch", WATCHED[1],
             "--watch", WATCHED[2], "--settle-ms", "400", "--poll-ms", "25",
             "--max-runs", str(max_runs), "--", "python3", "check.py", "{revision}"],
            cwd=project, stdout=stream, stderr=subprocess.DEVNULL, env=env,
            start_new_session=True,
        )
    try:
        return finish_scenario(name, project, proc, events_path, edits)
    finally:
        kill_group(proc)

def finish_scenario(name, project, proc, events_path, edits):
    # Synchronize on watch_start so the initial snapshot precedes every edit.
    deadline = time.monotonic() + 20
    while time.monotonic() < deadline:
        if read_events_path(events_path):
            break
        if proc.poll() is not None:
            break
        time.sleep(0.02)
    start = time.monotonic()
    for at, action in edits:
        while time.monotonic() - start < at:
            time.sleep(0.01)
        action(project)
    try:
        rc = proc.wait(timeout=60)
    except subprocess.TimeoutExpired:
        kill_group(proc)
        rc = -9
    events = read_events_path(events_path)
    log.write(json.dumps({"scenario": name, "exit": rc, "events": len(events)}) + "\n")
    log.flush()
    return project, rc, events

def kill_group(proc):
    if proc.poll() is None:
        try:
            os.killpg(os.getpgid(proc.pid), 9)
        except (ProcessLookupError, PermissionError):
            proc.kill()
    try:
        proc.wait(timeout=5)
    except subprocess.TimeoutExpired:
        pass

def read_events_path(events_path):
    events = []
    try:
        with open(events_path, encoding="utf-8") as handle:
            for line in handle:
                line = line.strip()
                if not line:
                    continue
                try:
                    events.append(json.loads(line))
                except ValueError:
                    continue
    except OSError:
        pass
    return events

def write_revision(name):
    def action(target):
        shutil.copytree(f"{fixtures}/revisions/{name}", target, dirs_exist_ok=True)
    return action

def write_broken(_unused):
    def action(target):
        shutil.copy(f"{fixtures}/broken/proof-receipts.json",
                    os.path.join(target, "proof-receipts.json"))
    return action

def write_delay(ms):
    def action(target):
        with open(os.path.join(target, "check-delay-ms"), "w", encoding="utf-8") as handle:
            handle.write(str(ms))
    return action

def combined(*actions):
    def action(target):
        for one in actions:
            one(target)
    return action

def by_type(events, kind):
    return [e for e in events if e["event"] == kind]

def check_stream(label, events):
    check(f"{label} jsonl", len(events) >= 3, f"only {len(events)} events")
    seqs = [e["seq"] for e in events]
    check(f"{label} seq", seqs == list(range(1, len(events) + 1)), f"seq not 1..n: {seqs}")
    ids = {e["watch_id"] for e in events}
    check(f"{label} watch-id", len(ids) == 1, f"watch_id varies: {ids}")
    for e in events:
        check(f"{label} schema", e["schema_version"] == 1, f"bad schema in {e}")
    first, last = events[0], events[-1]
    check(f"{label} bounds", first["event"] == "watch_start" and last["event"] == "watch_stop",
          f"stream must open with watch_start and close with watch_stop: {first['event']}/{last['event']}")

def current_completions(events):
    return [e for e in by_type(events, "run_complete") if e["current"]]

# --- 2.4-07: rapid edits A/B/C coalesce into one run tied to revision C -------
project, rc, events = scenario("coalesce", [
    (0.3, combined(write_revision("b"), write_delay(0))),
    (0.42, write_revision("c")),
], max_runs=1)
check_stream("coalesce", events)
check("coalesce exit", rc == 0, f"exit {rc}")
starts = by_type(events, "run_start")
check("coalesce one-run", len(starts) == 1, f"{len(starts)} runs created for a rapid A/B/C burst")
check("coalesce no-skip", by_type(events, "run_skipped") == [], "unexpected run_skipped")
if starts:
    run = starts[0]
    want_revision = expected_revision(project)
    check("coalesce revision", run["revision"] == want_revision,
          f"run revision {run['revision']} != content revision of C {want_revision}")
    check("coalesce changed", sorted(run["changed"] or []) == ["receipts/monotonic-spend.json", "receipts/refund-once.json"],
          f"changed set {run['changed']}")
completes = current_completions(events)
check("coalesce current", len(completes) == 1 and completes[0]["run_id"] == "r1",
      f"current completions {[(c['run_id'], c['current']) for c in by_type(events, 'run_complete')]}")
if completes:
    done = completes[0]
    check("coalesce verdict", done["verdict"] == "pass", done["verdict"])
    check("coalesce revision-bind", done["revision"] == expected_revision(project),
          "completion revision must be the settled content revision")
    goals = {g["id"]: g["status"] for g in done["goals"]}
    check("coalesce goals", goals == {
        "ledger.conservation": "proved",
        "ledger.monotonic-spend": "proved",
        "ledger.refund-once": "proved",
    }, f"goals {goals}")
results = by_type(events, "run_result")
check("coalesce results", len(results) == 3 and all(r["revision"] == completes[0]["revision"] for r in results),
      f"per-goal results {[(r.get('goal_id'), r.get('revision')) for r in results]}")

# --- 2.4-08 first half: a slow prior run cannot overwrite the latest result --
# r1 (revision B) starts a 1.5 s check; C and then D=A settle while it runs:
# r2 is queued and skipped when D supersedes it, r1 completes late with
# current=false, and r3 (D) is the final current result. The edits after r1
# are timed relative to r1's start, so this scenario polls the event stream.
def stale_scenario():
    project = os.path.join(out_dir, "proj-stale")
    shutil.rmtree(project, ignore_errors=True)
    shutil.copytree(f"{fixtures}/revisions/a", project)
    shutil.copy(f"{fixtures}/check.py", project)
    with open(os.path.join(project, "check-delay-ms"), "w", encoding="utf-8") as handle:
        handle.write("0")
    events_path = os.path.join(out_dir, "events-stale.jsonl")
    env = dict(os.environ)
    env["VC_CLI"] = cli
    proc = None
    try:
        with open(events_path, "w", encoding="utf-8") as stream:
            proc = subprocess.Popen(
                [cli, "watch", ".", "--watch", WATCHED[0], "--watch", WATCHED[1],
                 "--watch", WATCHED[2], "--settle-ms", "400", "--poll-ms", "25",
                 "--max-runs", "3", "--", "python3", "check.py", "{revision}"],
                cwd=project, stdout=stream, stderr=subprocess.DEVNULL, env=env,
                start_new_session=True,
            )
        return finish_stale(project, proc, events_path)
    finally:
        if proc is not None:
            kill_group(proc)

def finish_stale(project, proc, events_path):
    def read_events():
        # Parse per line: a write can be mid-flight, partial lines are skipped.
        events = []
        try:
            with open(events_path, encoding="utf-8") as handle:
                for line in handle:
                    line = line.strip()
                    if not line:
                        continue
                    try:
                        events.append(json.loads(line))
                    except ValueError:
                        continue
        except OSError:
            pass
        return events

    def wait_for(predicate, timeout=20):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            events = read_events()
            if predicate(events):
                return events
            if proc.poll() is not None:
                break
            time.sleep(0.02)
        raise SystemExit("stale scenario: waited event never arrived")

    wait_for(lambda es: any(e["event"] == "watch_start" for e in es))
    write_delay(1500)(project)
    write_revision("b")(project)
    wait_for(lambda es: any(e["event"] == "run_start" and e["run_id"] == "r1" for e in es))
    # C settles while r1's slow check executes; D (content of A) supersedes
    # the queued r2 before either executes. The delay stays high for every
    # check of this scenario so r3 is also slow and r1's completion is
    # reliably late.
    write_revision("c")(project)
    # C must settle (quiet for the settle window) while r1's slow check still
    # runs, so r2 is created as a pending superseding run; only then does D
    # replace the queued r2. A gap longer than the settle window guarantees
    # the separation under load.
    time.sleep(0.6)
    write_revision("a")(project)
    try:
        rc = proc.wait(timeout=60)
    except subprocess.TimeoutExpired:
        kill_group(proc)
        rc = -9
    events = read_events_path(events_path)
    log.write(json.dumps({"scenario": "stale", "exit": rc, "events": len(events)}) + "\n")
    log.flush()
    return project, rc, events

project, rc, events = stale_scenario()
check_stream("stale", events)
check("stale exit", rc == 0, f"exit {rc}")
starts = by_type(events, "run_start")
skips = by_type(events, "run_skipped")
completes = by_type(events, "run_complete")
seq_of = {e["run_id"]: e["seq"] for e in starts}
check("stale runs", [s["run_id"] for s in starts] == ["r1", "r2", "r3"],
      f"run creation order {[s['run_id'] for s in starts]}")
check("stale skip", len(skips) == 1 and skips[0]["run_id"] == "r2" and skips[0]["superseded_by"] == "r3",
      f"skips {[(s['run_id'], s.get('superseded_by')) for s in skips]}")
check("stale supersedes-chain",
      starts[1]["supersedes"] == "r1" and starts[2]["supersedes"] == "r2",
      f"supersedes chain {[s.get('supersedes') for s in starts]}")
check("stale no-r2-complete", not any(c["run_id"] == "r2" for c in completes),
      "a skipped run must never complete")
late = [c for c in completes if c["run_id"] == "r1"]
check("stale late-current-false", late and late[0]["current"] is False,
      f"slow prior completion must not be current: {late}")
check("stale superseded-before-late",
      late and seq_of["r3"] < late[0]["seq"],
      "the superseding run must start before the slow completion arrives")
current = current_completions(events)
check("stale single-current", [c["run_id"] for c in current] == ["r3"],
      f"current completions {[c['run_id'] for c in current]}")
if current:
    check("stale final-verdict", current[0]["verdict"] == "pass", current[0]["verdict"])
    goals = {g["id"]: g["status"] for g in current[0]["goals"]}
    check("stale final-goals", goals == {
        "ledger.conservation": "proved",
        "ledger.monotonic-spend": "open",
        "ledger.refund-once": "open",
    }, f"final goals must be D=A state: {goals}")
    check("stale final-revision", current[0]["revision"] == expected_revision(project),
          "final current revision must match the D content state")

# --- 2.4-08 second half: a broken input recovers on the next valid edit ------
project, rc, events = scenario("recover", [
    (0.3, write_broken(None)),
    (1.1, write_revision("a")),
], max_runs=2)
check_stream("recover", events)
check("recover exit", rc == 0, f"exit {rc}")
completes = by_type(events, "run_complete")
check("recover runs", [c["run_id"] for c in completes] == ["r1", "r2"],
      f"completions {[c['run_id'] for c in completes]}")
if len(completes) == 2:
    broken, fixed = completes
    check("recover broken-verdict", broken["verdict"] == "error" and broken["check_status"] == 2,
          f"broken input must surface as an error run: {broken['verdict']}/{broken['check_status']}")
    check("recover broken-diagnostic", bool(broken.get("diagnostic")),
          "the broken run must retain a diagnostic")
    check("recover broken-current", broken["current"] is True,
          "the broken state is the current truth until the next edit")
    check("recover fresh-id", broken["run_id"] != fixed["run_id"], "recovery must use a fresh run id")
    check("recover fixed-verdict", fixed["verdict"] == "pass" and fixed["current"] is True,
          f"recovered run {fixed['verdict']}/{fixed['current']}")
    check("recover fixed-goals", {g["id"]: g["status"] for g in fixed["goals"]}[
        "ledger.monotonic-spend"] == "open", "recovered state is revision A")

# --- 2.4-09: an external reader reconstructs the one-shot verdict -----------
for name in ("coalesce", "stale"):
    project = os.path.join(out_dir, f"proj-{name}")
    events_path = os.path.join(out_dir, f"events-{name}.jsonl")
    with open(events_path, encoding="utf-8") as handle:
        events = [json.loads(line) for line in handle if line.strip()]
    current = current_completions(events)[-1]
    revision = current["revision"]
    standalone = subprocess.run(
        [cli, "agent", "collect", ".", "proof-receipts.json", revision],
        cwd=project, capture_output=True, text=True,
    )
    check(f"reconstruct-{name} status", standalone.returncode == 0,
          f"standalone collect exit {standalone.returncode}: {standalone.stdout[:160]}")
    result = json.loads(standalone.stdout)
    check(f"reconstruct-{name} revision", result["revision"] == revision,
          "standalone result must bind the same revision")
    want = {g["id"]: g["status"] for g in current["goals"]}
    got = {g["id"]: g["status"] for g in result["goals"]}
    check(f"reconstruct-{name} goals", want == got, f"watch {want} vs one-shot {got}")
    check(f"reconstruct-{name} digest", revision == expected_revision(project),
          "the reconstructed revision must equal the independently computed content revision")

# Determinism: the same edit sequence yields the same stream shape.
project2, rc2, events2 = scenario("replay", [
    (0.3, combined(write_revision("b"), write_delay(0))),
    (0.42, write_revision("c")),
], max_runs=1)
check("replay exit", rc2 == 0, f"exit {rc2}")
def shape(events):
    return [(e["event"], e.get("run_id"), e.get("revision"), e.get("verdict"),
             tuple(sorted((g["id"], g["status"]) for g in e.get("goals") or []))) for e in events]
with open(os.path.join(out_dir, "events-coalesce.jsonl"), encoding="utf-8") as handle:
    events1 = [json.loads(line) for line in handle if line.strip()]
check("replay shape", shape(events1) == shape(events2), "repeated identical scenario differs")

# --- usage controls ------------------------------------------------------------
for label, argv, want_text in [
    ("bare", ["watch"], "usage: vialcheck watch"),
    ("unknown-option", ["watch", ".", "--watch", "x", "--max-runs", "1", "--turbo", "1", "--", "true"],
     "unknown watch option"),
    ("escaping-watch", ["watch", ".", "--watch", "../etc/passwd", "--max-runs", "1", "--", "true"],
     "project-relative"),
    ("no-check", ["watch", ".", "--watch", "x", "--max-runs", "1"], "check command"),
]:
    proc = subprocess.run([cli, *argv], capture_output=True, text=True, timeout=10,
                          input="", cwd=out_dir)
    check(f"usage-{label} status", proc.returncode == 2, f"exit {proc.returncode}")
    check(f"usage-{label} text", want_text in proc.stdout + proc.stderr,
          f"expected {want_text!r} in {proc.stdout[:120]}{proc.stderr[:120]}")

log.close()

# --- audit ----------------------------------------------------------------------
counts = {}
for name in ("coalesce", "stale", "recover", "replay"):
    path = os.path.join(out_dir, f"events-{name}.jsonl")
    with open(path, encoding="utf-8") as handle:
        events = [json.loads(line) for line in handle if line.strip()]
    for e in events:
        counts[e["event"]] = counts.get(e["event"], 0) + 1
with open(f"{out_dir}/audit.txt", "w", encoding="utf-8") as audit:
    audit.write("# Watch mode acceptance audit\n")
    audit.write("watch: settle-window coalescing, run IDs, supersession, recovery;\n")
    audit.write("  check is the standalone CLI; events are versioned ordered JSONL\n")
    audit.write(f"settle window: {int(SETTLE * 1000)} ms\n")
    for event in sorted(counts):
        audit.write(f"  {event}: {counts[event]}\n")
    audit.write("streams: events-coalesce.jsonl events-stale.jsonl events-recover.jsonl events-replay.jsonl\n")

if failures:
    for failure in failures:
        print("FAIL:", failure)
    raise SystemExit(1)
print("WATCH MODE ACCEPTANCE VERIFIED")
PYTHON
