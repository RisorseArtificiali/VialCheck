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
LEAN=${LEAN:-lean}
export LEAN
command -v "$LEAN" >/dev/null || { echo "watch verify: Lean 4 (LEAN) not found: $LEAN" >&2; exit 1; }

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

python3 - "$cli" "$fixtures" "$root" "$output" <<'PYTHON'
import hashlib
import json
import os
import shutil
import subprocess
import sys
import time

cli, fixtures, root, out_dir = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
LEAN = os.environ.get("LEAN", "lean")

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

# --- frozen inputs: a mid-check edit cannot leak into the executing run ------
# r1 (revision B) starts a slow check; while it executes, the live watched
# inputs move to C. The check reads the frozen snapshot, so r1 must report
# B's goal states, and only r2 reports C's.
def freeze_scenario():
    project = os.path.join(out_dir, "proj-freeze")
    shutil.rmtree(project, ignore_errors=True)
    shutil.copytree(f"{fixtures}/revisions/a", project)
    shutil.copy(f"{fixtures}/check.py", project)
    open(os.path.join(project, "check-delay-ms"), "w", encoding="utf-8").write("1200")
    events_path = os.path.join(out_dir, "events-freeze.jsonl")
    env = dict(os.environ)
    env["VC_CLI"] = cli
    with open(events_path, "w", encoding="utf-8") as stream:
        proc = subprocess.Popen(
            [cli, "watch", ".", "--watch", WATCHED[0], "--watch", WATCHED[1],
             "--watch", WATCHED[2], "--settle-ms", "400", "--poll-ms", "25",
             "--max-runs", "2", "--", "python3", "check.py", "{revision}"],
            cwd=project, stdout=stream, stderr=subprocess.DEVNULL, env=env,
            start_new_session=True,
        )
    try:
        def evs():
            return read_events_path(events_path)
        def wait_for(pred, timeout=20):
            deadline = time.monotonic() + timeout
            while time.monotonic() < deadline:
                if pred(evs()): return
                if proc.poll() is not None: return
                time.sleep(0.02)
            raise SystemExit("freeze scenario: waited event never arrived")
        wait_for(lambda es: any(e["event"] == "watch_start" for e in es))
        write_revision("b")(project)
        wait_for(lambda es: any(e["event"] == "run_start" and e["run_id"] == "r1" for e in es))
        # While r1's slow check executes, the live inputs jump to C: the run
        # must keep reporting B's states from its frozen inputs.
        write_revision("c")(project)
        rc = proc.wait(timeout=30)
    finally:
        kill_group(proc)
    events = read_events_path(events_path)
    log.write(json.dumps({"scenario": "freeze", "exit": rc, "events": len(events)}) + "\n")
    log.flush()
    return project, rc, events

project, rc, events = freeze_scenario()
check_stream("freeze", events)
check("freeze exit", rc == 0, f"exit {rc}")
completes = by_type(events, "run_complete")
check("freeze runs", [c["run_id"] for c in completes] == ["r1", "r2"],
      f"completions {[c['run_id'] for c in completes]}")
if len(completes) == 2:
    frozen, moved = completes
    check("freeze r1-frozen-goals", {g["id"]: g["status"] for g in frozen["goals"]} == {
        "ledger.conservation": "proved",
        "ledger.monotonic-spend": "proved",
        "ledger.refund-once": "open",
    }, f"r1 must report B's states from the frozen inputs: {frozen['goals']}")
    check("freeze r1-verdict", frozen["verdict"] == "pass" and frozen["current"] is False,
          f"{frozen['verdict']}/{frozen['current']}")
    check("freeze r2-moved-goals", {g["id"]: g["status"] for g in moved["goals"]} == {
        "ledger.conservation": "proved",
        "ledger.monotonic-spend": "proved",
        "ledger.refund-once": "proved",
    }, f"r2 must report C's states: {moved['goals']}")
    check("freeze r2-current", moved["current"] is True, "the moved state is the current one")

# --- rejection controls: wrong-revision and undecodable result documents -----
for name, wrapper, want_text in [
    ("wrongrev", "check-wrongrev.py", "does not match the run revision"),
    ("garbage", "check-garbage.py", "not a bound result document"),
]:
    project = os.path.join(out_dir, f"proj-{name}")
    shutil.rmtree(project, ignore_errors=True)
    shutil.copytree(f"{fixtures}/revisions/a", project)
    shutil.copy(f"{fixtures}/{wrapper}", project)
    events_path = os.path.join(out_dir, f"events-{name}.jsonl")
    env = dict(os.environ)
    env["VC_CLI"] = cli
    with open(events_path, "w", encoding="utf-8") as stream:
        proc = subprocess.Popen(
            [cli, "watch", ".", "--watch", WATCHED[1], "--settle-ms", "400",
             "--max-runs", "1", "--", "python3", wrapper, "{revision}"],
            cwd=project, stdout=stream, stderr=subprocess.DEVNULL, env=env,
            start_new_session=True,
        )
    try:
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline:
            if any(e["event"] == "watch_start" for e in read_events_path(events_path)):
                break
            if proc.poll() is not None:
                break
            time.sleep(0.02)
        write_revision("c")(project)
        rc = proc.wait(timeout=30)
    finally:
        kill_group(proc)
    events = read_events_path(events_path)
    log.write(json.dumps({"scenario": name, "exit": rc, "events": len(events)}) + "\n")
    log.flush()
    check_stream(name, events)
    check(f"{name} exit", rc == 0, f"exit {rc}")
    completes = by_type(events, "run_complete")
    check(f"{name} single", len(completes) == 1, f"{len(completes)} completions")
    if completes:
        done = completes[0]
        check(f"{name} verdict", done["verdict"] == "error", done["verdict"])
        check(f"{name} no-results", by_type(events, "run_result") == [],
              "a rejected output must not emit per-goal results")
        check(f"{name} no-goals", done["goals"] == [], f"goals {done['goals']}")
        check(f"{name} diagnostic", want_text in (done.get("diagnostic") or ""),
              f"expected {want_text!r} in {done.get('diagnostic')!r}")

# --- 2.4-07 affected results: the #36 invalidation contract inside watch -----
def invalidate_scenario():
    project = os.path.join(out_dir, "proj-invalidate")
    shutil.rmtree(project, ignore_errors=True)
    os.makedirs(project)
    invalidate_fixtures = os.path.join(root, "tests/fixtures/invalidate")
    shutil.copy(os.path.join(invalidate_fixtures, "GoalSpec.lean"), project)
    descriptor = json.load(open(os.path.join(invalidate_fixtures, "descriptor.json"), encoding="utf-8"))
    for binding in descriptor["statement_bindings"]:
        leaf = binding["goal_id"].split("/")[2].split(".")[-1]
        binding["statement"] = {"left": "leafRegular"}.get(leaf, binding["statement"])
    json.dump(descriptor, open(os.path.join(project, "descriptor.json"), "w", encoding="utf-8"))
    shutil.copy(os.path.join(invalidate_fixtures, "program.blood"), project)
    shutil.copy(f"{fixtures}/check-cache.py", project)

    def gen(descriptor_path, obligations_path):
        generated = subprocess.run([LEAN, "--run", f"{root}/lean/Obligations/Generate.lean",
                                    descriptor_path],
                                   check=True, capture_output=True, text=True, timeout=300)
        with open(obligations_path, "w", encoding="utf-8") as handle:
            handle.write(generated.stdout)

    gen(os.path.join(project, "descriptor.json"), os.path.join(project, "obligations.json"))
    goals = json.load(open(os.path.join(project, "obligations.json"), encoding="utf-8"))["goals"]
    for goal in goals:
        proc = subprocess.run(
            [cli, "proof", "check", "--project", ".", "--report", "obligations.json",
             "--goal", goal["id"], "--statement", goal["statement"],
             "--specification", "GoalSpec.lean", "--lean", LEAN],
            cwd=project, capture_output=True, text=True, timeout=300,
        )
        if proc.returncode != 0:
            raise SystemExit(f"cold check failed for {goal['id']}: {proc.returncode}")

    events_path = os.path.join(out_dir, "events-invalidate.jsonl")
    env = dict(os.environ)
    env["VC_CLI"] = cli
    env["LEAN"] = LEAN
    with open(events_path, "w", encoding="utf-8") as stream:
        proc = subprocess.Popen(
            [cli, "watch", ".", "--watch", "descriptor.json", "--watch", "obligations.json",
             "--settle-ms", "400", "--poll-ms", "25", "--max-runs", "1",
             "--", "python3", "check-cache.py", "{revision}"],
            cwd=project, stdout=stream, stderr=subprocess.DEVNULL, env=env,
            start_new_session=True,
        )
    try:
        def evs():
            return read_events_path(events_path)
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline:
            if any(e["event"] == "watch_start" for e in evs()):
                break
            if proc.poll() is not None:
                break
            time.sleep(0.02)
        # The indirect premise edit: the shared root premise of the diamond.
        # The regenerated obligations and the descriptor land together through
        # atomic renames after the (slow) regeneration, so the settle window
        # never sees the edited descriptor beside the stale report.
        staged_descriptor = os.path.join(project, "descriptor.json.new")
        staged_obligations = os.path.join(project, "obligations.json.new")
        descriptor = json.load(open(os.path.join(project, "descriptor.json"), encoding="utf-8"))
        for function in descriptor["functions"]:
            if function["id"] == "qualify_fixture.root":
                for operation in function["operations"]:
                    operation["premises"] = ["P1", "P3"]
        json.dump(descriptor, open(staged_descriptor, "w", encoding="utf-8"))
        gen(staged_descriptor, staged_obligations)
        os.replace(staged_descriptor, os.path.join(project, "descriptor.json"))
        os.replace(staged_obligations, os.path.join(project, "obligations.json"))
        rc = proc.wait(timeout=60)
    finally:
        kill_group(proc)
    events = read_events_path(events_path)
    log.write(json.dumps({"scenario": "invalidate", "exit": rc, "events": len(events)}) + "\n")
    log.flush()
    return project, rc, events

project, rc, events = invalidate_scenario()
check_stream("invalidate", events)
check("invalidate exit", rc == 0, f"exit {rc}")
completes = by_type(events, "run_complete")
check("invalidate single", len(completes) == 1, f"{len(completes)} completions")
goals_now = json.load(open(os.path.join(out_dir, "proj-invalidate", "obligations.json"),
                           encoding="utf-8"))["goals"]
fn_of = {g["id"]: g["id"].split("/")[2].split(".")[-1] for g in goals_now}
diamond = sorted(gid for gid, fn in fn_of.items() if fn != "disjoint")
disjoint = [gid for gid, fn in fn_of.items() if fn == "disjoint"]
if completes:
    done = completes[0]
    check("invalidate verdict", done["verdict"] == "pass" and done["current"] is True,
          f"{done['verdict']}/{done['current']}")
    check("invalidate affected-exact", sorted(done.get("affected") or []) == diamond,
          f"affected must be exactly the diamond: {sorted(done.get('affected') or [])} vs {diamond}")
    check("invalidate affected-not-all",
          sorted(done.get("affected") or []) != sorted(g["id"] for g in done["goals"]),
          "affected evidence must not equate every reported goal")
    states = {g["id"]: g["status"] for g in done["goals"]}
    check("invalidate disjoint-intact", all(states.get(d) == "proved" for d in disjoint),
          f"the disjoint goal must stay proved: {states}")
    check("invalidate diamond-open", all(states.get(g) == "open" for g in diamond),
          f"the affected diamond goals must be open: {states}")
    chains = done.get("chains") or []
    check("invalidate chains-present", len(chains) >= 4, f"chains {chains}")
    check("invalidate chains-end-at-edit",
          all(c.rstrip().endswith("root/premise/arithmetic") for c in chains),
          f"every chain must explain to the edited premise: {chains}")
    heads = {c.split(" <- ")[0] for c in chains}
    check("invalidate chains-heads-affected", heads <= set(done.get("affected") or []),
          f"chain heads must be affected goals: {sorted(heads)}")
    top_chains = [c for c in chains if c.split(" <- ")[0].split("/")[2].split(".")[-1] == "top"]
    check("invalidate top-branches", len(top_chains) == 2,
          f"the top goal must explain both branches: {top_chains}")

# --- 2.4-09: an external reader reconstructs the one-shot verdict -----------
def read_stream(name):
    events_path = os.path.join(out_dir, f"events-{name}.jsonl")
    return read_events_path(events_path)

for name in ("coalesce", "stale", "freeze"):
    project = os.path.join(out_dir, f"proj-{name}")
    events = read_stream(name)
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
    if name != "freeze":
        check(f"reconstruct-{name} digest", revision == expected_revision(project),
              "the reconstructed revision must equal the independently computed content revision")

# The invalidation scenario reconstructs with its own one-shot check: the
# affected goals, the chains and the intact disjoint verdict must match.
project = os.path.join(out_dir, "proj-invalidate")
events = read_stream("invalidate")
current = current_completions(events)[-1]
revision = current["revision"]
env = dict(os.environ)
env["VC_CLI"] = cli
env["LEAN"] = LEAN
standalone = subprocess.run(
    ["python3", "check-cache.py", revision],
    cwd=project, capture_output=True, text=True, env=env,
)
check("reconstruct-invalidate status", standalone.returncode == 0,
      f"standalone check exit {standalone.returncode}: {standalone.stdout[:160]}")
result = json.loads(standalone.stdout)
check("reconstruct-invalidate revision", result["revision"] == revision,
      "the one-shot result must bind the same revision")
check("reconstruct-invalidate goals",
      {g["id"]: g["status"] for g in result["goals"]} == {g["id"]: g["status"] for g in current["goals"]},
      "goal states must match the one-shot run")
check("reconstruct-invalidate affected",
      sorted(result.get("affected") or []) == sorted(current.get("affected") or []),
      f"affected goals must match: {sorted(result.get('affected') or [])} vs {sorted(current.get('affected') or [])}")
check("reconstruct-invalidate chains",
      sorted(result.get("chains") or []) == sorted(current.get("chains") or []),
      "affected chains must match the one-shot run")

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
for name in ("coalesce", "stale", "recover", "replay", "freeze", "wrongrev", "garbage", "invalidate"):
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
    audit.write("streams: events-coalesce.jsonl events-stale.jsonl events-recover.jsonl events-replay.jsonl events-freeze.jsonl events-wrongrev.jsonl events-garbage.jsonl events-invalidate.jsonl\n")
    audit.write("affected evidence: from cache status invalidated/unknown rows only;\n")
    audit.write("  frozen inputs: every run checks a verified private snapshot\n")

if failures:
    for failure in failures:
        print("FAIL:", failure)
    raise SystemExit(1)
print("WATCH MODE ACCEPTANCE VERIFIED")
PYTHON
