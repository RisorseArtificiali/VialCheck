#!/usr/bin/env python3
"""E12 study driver: replay an edit/toolchain/interrupt series against a
verification client and account resources per run.

The disk client drives the production CLI over its persistent disk cache
(the shipped reuse path). The persistent-session client drives a resident
`vialcheck watch` (the watch-v1 contract) whose check is the production
proof path: served goals answer from the cache, invalidated goals recompute
inside the session. The watch process is persistent orchestration; resident
Lean is recorded only when a Lean process is actually observed in the watch
tree. By default the persistent leg is a structural exercise of the
adapter; the comparative measurement runs with --measure on the merged
interface in a coordinated quiet window.

Per run the driver records wall time, child CPU time (rusage delta) and a
sampled peak resident set of the direct child; the series records the
rusage high-water mark of the whole child tree. Every step compares its
verdicts with a clean no-cache reference, and cache recency is probed with
byte-identical non-executable tool copies, so a stale result cannot pass
as current.

Usage: session.py --client disk --cli PATH --root DIR --project DIR
                  --lean PATH --out DIR
"""

import argparse
import hashlib
import json
import os
import platform
import resource
import shutil
import subprocess
import threading
import time
from pathlib import Path

POLL_SECONDS = 0.005


class Sampler(threading.Thread):
    """Samples the direct child's resident set until it exits."""

    def __init__(self, pid):
        super().__init__(daemon=True)
        self.pid = pid
        self.peak_kb = 0
        self._stop = threading.Event()

    def run(self):
        statm = Path("/proc/%d/statm" % self.pid)
        while not self._stop.is_set():
            self.sample(statm)
            time.sleep(POLL_SECONDS)
        self.sample(statm)

    def sample(self, statm):
        try:
            fields = statm.read_text().split()
            resident_pages = int(fields[1])
            self.peak_kb = max(
                self.peak_kb, resident_pages * os.sysconf("SC_PAGE_SIZE") // 1024
            )
        except (OSError, IndexError, ValueError):
            pass

    def stop(self):
        self._stop.set()
        self.join(timeout=1)


class TreePeakSampler(threading.Thread):
    """Samples the summed resident set of a process and every descendant
    (the same whole-/proc descendant walk the watch sessions use, since
    this kernel exposes no task children file). Used so the disk client's
    per-action accounting is measured in the same whole-tree unit as the
    persistent side's run accounting."""

    def __init__(self, pid):
        super().__init__(daemon=True)
        self.pid = pid
        self.peak_tree_kb = 0
        self._stop = threading.Event()
        self._last_scan = 0.0

    def run(self):
        while not self._stop.is_set():
            self.sample()
            time.sleep(POLL_SECONDS)
        self.sample()

    def sample(self):
        now = time.monotonic()
        if now - self._last_scan < DESCENDANT_SCAN_SECONDS:
            return
        self._last_scan = now
        tree = snapshot_tree(self.pid)
        self.peak_tree_kb = max(
            self.peak_tree_kb, sum(rss for _ppid, rss, _comm in tree.values())
        )

    def stop(self):
        self._stop.set()
        self.join(timeout=1)


def direct_child_rss_kb(pid):
    """One O(1) resident-set read of the direct child, in KB (0 if the
    process is already gone). Used as the tree-peak seed: it runs in
    microseconds, so it cannot inflate the measured wall of a millisecond
    action the way a whole-/proc scan would."""
    try:
        pages = Path("/proc/%d/statm" % pid).read_text().split()
        return int(pages[1]) * os.sysconf("SC_PAGE_SIZE") // 1024
    except (OSError, IndexError, ValueError):
        return 0


def run_accounted(argv, cwd):
    """Run one command with wall/CPU/peak-RSS accounting. The CPU delta
    comes from RUSAGE_CHILDREN, so measured commands run one at a time; the
    direct child is sampled at full rate and the whole descendant tree at
    the scan cadence in a background thread (seeded with an O(1)
    direct-child read), so nothing synchronous inflates the measured wall."""
    before = resource.getrusage(resource.RUSAGE_CHILDREN)
    started = time.monotonic()
    proc = subprocess.Popen(
        argv,
        cwd=cwd,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        start_new_session=True,
    )
    seed_peak = direct_child_rss_kb(proc.pid)
    sampler = Sampler(proc.pid)
    sampler.start()
    tree_sampler = TreePeakSampler(proc.pid)
    tree_sampler.peak_tree_kb = seed_peak
    tree_sampler.start()
    out, err = proc.communicate(timeout=600)
    wall_ms = int((time.monotonic() - started) * 1000)
    sampler.stop()
    tree_sampler.stop()
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    cpu_ms = int(
        ((after.ru_utime - before.ru_utime) + (after.ru_stime - before.ru_stime)) * 1000
    )
    return {
        "exit": proc.returncode,
        "wall_ms": wall_ms,
        "cpu_ms": cpu_ms,
        "rss_peak_kb": sampler.peak_kb,
        "tree_peak_kb": max(tree_sampler.peak_tree_kb, seed_peak),
        "stdout": out,
        "stderr": err,
    }


class DiskClient:
    """The shipped one-shot client over the persistent disk cache."""

    def __init__(self, cli, project, lean):
        self.cli = cli
        self.project = project
        self.lean = lean
        self.name = "disk"

    def check(self, goal, statement, tool=None):
        argv = [
            self.cli,
            "proof",
            "check",
            "--project",
            self.project,
            "--report",
            "obligations.json",
            "--goal",
            goal,
            "--statement",
            statement,
            "--specification",
            "GoalSpec.lean",
            "--lean",
            tool or self.lean,
        ]
        return run_accounted(argv, self.project)

    def cache_counts(self):
        result = run_accounted(
            [self.cli, "cache", "report", "--project", self.project], self.project
        )
        try:
            return json.loads(result["stdout"])["counts"]
        except (json.JSONDecodeError, KeyError):
            return {}


DESCENDANT_SCAN_SECONDS = 0.05


def snapshot_tree(root_pid):
    """Map of pid -> (ppid, rss_kb, comm) for the whole /proc, used to walk
    the descendant tree (this kernel exposes no task children file)."""
    info = {}
    for entry in os.listdir("/proc"):
        if not entry.isdigit():
            continue
        pid = int(entry)
        try:
            stat = Path("/proc/%d/stat" % pid).read_text()
            fields = stat[stat.rfind(")") + 2:].split()
            ppid = int(fields[1])
            comm = Path("/proc/%d/comm" % pid).read_text().strip()
            pages = Path("/proc/%d/statm" % pid).read_text().split()
            rss_kb = int(pages[1]) * os.sysconf("SC_PAGE_SIZE") // 1024
            info[pid] = (ppid, rss_kb, comm)
        except (OSError, IndexError, ValueError):
            continue
    tree = {root_pid: info.get(root_pid, (0, 0, ""))}
    growing = True
    while growing:
        growing = False
        for pid, (ppid, _rss, _comm) in info.items():
            if ppid in tree and pid not in tree:
                tree[pid] = info[pid]
                growing = True
    return tree


class TreeSampler(threading.Thread):
    """Samples the resident set of the watch process and every descendant,
    and records whether a Lean process was actually resident. Resident Lean
    is claimed only from observation, never inferred."""

    def __init__(self, pid, lean):
        super().__init__(daemon=True)
        self.pid = pid
        self.lean_name = os.path.basename(lean)
        self.peak_tree_kb = 0
        self.lean_peak_kb = 0
        self.observed_lean_subprocess = False
        self._sample_lock = threading.Lock()
        self._sample_window = 0
        self._stop = threading.Event()
        self._last_scan = 0.0

    def run(self):
        while not self._stop.is_set():
            self.sample()
            time.sleep(POLL_SECONDS)
        self.sample()

    def rss_kb(self, pid):
        try:
            fields = Path("/proc/%d/statm" % pid).read_text().split()
            return int(fields[1]) * os.sysconf("SC_PAGE_SIZE") // 1024
        except (OSError, IndexError, ValueError):
            return 0

    def sample(self):
        # The direct child is sampled at full rate; the wider descendant
        # walk (a whole-/proc scan on kernels without a children file)
        # runs at a lower cadence, which the seconds-long Lean runs far
        # outlast.
        now = time.monotonic()
        if now - self._last_scan < DESCENDANT_SCAN_SECONDS:
            return
        self._last_scan = now
        with self._sample_lock:
            window = self._sample_window
        tree = snapshot_tree(self.pid)
        total = sum(rss for _ppid, rss, _comm in tree.values())
        with self._sample_lock:
            if window != self._sample_window:
                return
            self.peak_tree_kb = max(self.peak_tree_kb, total)
            for pid, (_ppid, rss, comm) in tree.items():
                if pid != self.pid and comm == self.lean_name:
                    self.observed_lean_subprocess = True
                    self.lean_peak_kb = max(self.lean_peak_kb, rss)

    def begin_run(self):
        with self._sample_lock:
            self._sample_window += 1
            self.peak_tree_kb = direct_child_rss_kb(self.pid)
            self.lean_peak_kb = 0
            self.observed_lean_subprocess = False

    def run_samples(self):
        with self._sample_lock:
            return self.peak_tree_kb, self.observed_lean_subprocess, self.lean_peak_kb

    def current_tree_kb(self):
        tree = snapshot_tree(self.pid)
        return sum(rss for _ppid, rss, _comm in tree.values())

    def stop(self):
        self._stop.set()
        self.join(timeout=1)


def read_events(path):
    events = []
    try:
        with open(path, encoding="utf-8") as handle:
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


def proc_cpu_ticks(pid):
    """utime+stime+cutime+cstime of a live process, in clock ticks."""
    try:
        stat = Path("/proc/%d/stat" % pid).read_text()
        fields = stat[stat.rfind(")") + 2:].split()
        return sum(int(fields[i]) for i in (11, 12, 13, 14))
    except (OSError, IndexError, ValueError):
        return 0


def expected_revision(project, watched):
    parts = []
    for name in watched:
        try:
            digest = hashlib.sha256(
                Path(project, name).read_bytes()).hexdigest()
        except OSError:
            digest = "absent"
        parts.append("%s=%s" % (name, digest))
    return hashlib.sha256(";".join(parts).encode()).hexdigest()


class WatchSession:
    """One resident `vialcheck watch` orchestration over the watch-v1
    contract. The process is persistent orchestration: verdicts come from
    the check it runs per settled revision, and every completion is bound to
    the content revision it verified."""

    WATCHED = ("descriptor.json", "obligations.json", "marker.txt")

    def __init__(self, cli, project, tool, out, max_runs, delay_ms=0, name=""):
        self.cli = cli
        self.project = Path(project)
        self.tool = tool
        self.out = Path(out)
        self.max_runs = max_runs
        self.name = name or ("session-%d" % int(time.monotonic() * 1000))
        self.events_path = self.out / ("events-%s.jsonl" % self.name)
        self.proc = None
        self.sampler = None
        self.delay_ms = delay_ms

    def start(self):
        env = dict(os.environ)
        env["VC_CLI"] = self.cli
        env["LEAN"] = str(self.tool)
        started = time.monotonic()
        with open(self.events_path, "w", encoding="utf-8") as stream:
            self.proc = subprocess.Popen(
                [
                    self.cli, "watch", ".",
                    "--watch", self.WATCHED[0],
                    "--watch", self.WATCHED[1],
                    "--watch", self.WATCHED[2],
                    "--settle-ms", "400", "--poll-ms", "25",
                    "--max-runs", str(self.max_runs),
                    "--", "python3", "check-verify.py", "{revision}",
                ],
                cwd=str(self.project), stdout=stream,
                stderr=subprocess.DEVNULL, env=env, start_new_session=True,
            )
        self.sampler = TreeSampler(self.proc.pid, self.tool)
        self.sampler.start()
        events = self._await(lambda events: any(e.get("event") == "watch_start" for e in events))
        assert any(e.get("event") == "watch_start" for e in events), events
        self.startup_wall_ms = int((time.monotonic() - started) * 1000)
        # Idle resident footprint: the orchestration process tree at rest,
        # before any edit drives a run.
        time.sleep(0.2)
        self.idle_tree_kb = self.sampler.current_tree_kb()

    def _await(self, predicate, timeout=300):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            events = read_events(self.events_path)
            if predicate(events):
                return events
            if self.proc.poll() is not None:
                return read_events(self.events_path)
            time.sleep(0.02)
        raise AssertionError("%s: waited event never arrived" % self.name)

    def completions(self):
        return [e for e in read_events(self.events_path)
                if e.get("event") == "run_complete"]

    def await_completion(self, count, timeout=300):
        return self._await(
            lambda events: len([e for e in events
                                if e.get("event") == "run_complete"]) >= count,
            timeout)

    def await_run_start(self, count, timeout=300):
        return self._await(
            lambda events: len([e for e in events
                                if e.get("event") == "run_start"]) >= count,
            timeout)

    def stop(self):
        if self.proc is None:
            return
        if self.proc.poll() is None:
            try:
                os.killpg(os.getpgid(self.proc.pid), 9)
            except (ProcessLookupError, PermissionError):
                self.proc.kill()
        try:
            self.proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            pass
        if self.sampler is not None:
            self.sampler.stop()

    def wait_exit(self, timeout=300):
        try:
            self.proc.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            self.stop()
            raise AssertionError("%s: watch did not terminate" % self.name)
        if self.sampler is not None:
            self.sampler.stop()


def tool_identity(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def resolve_lean_command(tool):
    """Resolve the Lean command to the absolute executable PATH would run,
    keeping the found path as-is (a found symlink is kept as the symlink
    path, not expanded). The documented bare `lean` default must hash and
    copy like any real file, so a bare or relative name is resolved once
    here instead of being used as a literal path."""
    candidate = str(tool)
    if os.path.isabs(candidate):
        if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
        raise SystemExit("e12: LEAN is not an executable file: %s" % candidate)
    resolved = shutil.which(candidate)
    if resolved is None:
        raise SystemExit("e12: LEAN not found in PATH: %s" % candidate)
    return resolved


def make_readonly_copy(tool, dest):
    shutil.copy(tool, dest)
    os.chmod(dest, 0o644)
    return dest


def make_wrapper(tool, dest, marker=""):
    with open(dest, "w") as fh:
        fh.write('#!/bin/sh\nexec %s "$@"\n%s' % (tool, marker))
    os.chmod(dest, 0o755)
    return dest


def interrupt_edit(descriptor):
    binding, = [item for item in descriptor["statement_bindings"]
                if "left/step" in item["goal_id"]]
    assert binding["statement"] == "leafRegular", binding
    binding["statement"] = "rootRegular"


class Series:
    def __init__(self, client, root, project, lean, out, repetitions):
        self.client = client
        self.root = Path(root)
        self.project = Path(project)
        self.lean = lean
        self.out = Path(out)
        self.repetitions = repetitions
        self.measurements = {
            "client": client.name,
            "platform": {
                "system": platform.system(),
                "machine": platform.machine(),
                "python": platform.python_version(),
            },
            "workload": {
                "descriptor_sha256": tool_identity(self.project / "descriptor.json"),
                "specification_sha256": tool_identity(self.project / "GoalSpec.lean"),
                "program_sha256": tool_identity(self.project / "program.blood"),
            },
            "tools": {"lean_path": str(lean), "lean_sha256": tool_identity(lean)},
            "cpu_accounting": (
                "RUSAGE_CHILDREN rusage delta per action: reaped direct and "
                "reaped descendant time in milliseconds"
            ),
            "rss_accounting": (
                "rss_peak_kb samples the direct child at full rate; "
                "tree_peak_kb samples the whole descendant tree at the scan "
                "cadence with a direct-child seed, the same unit the "
                "persistent side reports per run"
            ),
            "repetitions": repetitions,
            "steps": [],
        }

    def regen(self):
        """Regenerate the report and refresh the goal statements."""
        gen = subprocess.run(
            [
                self.lean,
                "--run",
                str(self.root / "lean/Obligations/Generate.lean"),
                str(self.project / "descriptor.json"),
            ],
            capture_output=True,
            text=True,
            timeout=300,
        )
        (self.project / "obligations.json").write_text(gen.stdout)
        self.load_goals()

    def load_goals(self):
        listing = subprocess.run(
            [
                "python3",
                "-c",
                """
import json, sys
for g in json.load(open(sys.argv[1]))["goals"]:
    fn = g["id"].split("/")[2].split(".")[-1]
    print(fn, g["id"], g["statement"])
""",
                str(self.project / "obligations.json"),
            ],
            capture_output=True,
            text=True,
            timeout=60,
        )
        assert listing.returncode == 0, listing.stderr
        self.goals = {}
        for line in listing.stdout.splitlines():
            name, goal, statement = line.split(" ", 2)
            self.goals[name] = (goal, statement)
        assert self.goals, "the workload report lists no goals"

    def record(self, step, runs):
        self.measurements["steps"].append({"step": step, "runs": runs})

    def check_step(self, step, fn, tool, expect_exit, repetitions=1):
        goal, statement = self.goals[fn]
        runs = []
        for _ in range(repetitions):
            result = self.client.check(goal, statement, tool)
            runs.append(
                {
                    k: result[k]
                    for k in ("exit", "wall_ms", "cpu_ms", "rss_peak_kb", "tree_peak_kb")
                }
            )
            assert result["exit"] == expect_exit, (
                step,
                fn,
                result["exit"],
                result["stderr"][:200],
                result["stdout"][:200],
            )
        self.record(step, runs)
        return runs

    def clean_reference(self):
        reference = {}
        for fn, (goal, statement) in self.goals.items():
            argv = [
                self.client.cli,
                "proof",
                "check",
                "--project",
                self.client.project,
                "--report",
                "obligations.json",
                "--goal",
                goal,
                "--statement",
                statement,
                "--specification",
                "GoalSpec.lean",
                "--lean",
                self.lean,
                "--no-cache",
            ]
            proc = subprocess.run(
                argv,
                cwd=self.client.project,
                capture_output=True,
                text=True,
                timeout=300,
            )
            reference[fn] = proc.returncode
        return reference

    def ro(self, name, tool):
        return make_readonly_copy(tool, str(self.out / name))

    def verify_recency(self, reference):
        mismatches = []
        ro = self.ro("recency-lean-ro", self.lean)
        for fn, (goal, statement) in self.goals.items():
            result = self.client.check(goal, statement, ro)
            if result["exit"] != reference[fn]:
                mismatches.append(fn)
        (self.out / "recency-lean-ro").unlink(missing_ok=True)
        self.measurements["recency_mismatches"] = mismatches
        assert not mismatches, mismatches

    def run(self):
        self.regen()
        self.load_goals()
        self.measurements["clean_reference"] = self.clean_reference()

        for fn in self.goals:
            self.check_step("cold-" + fn, fn, self.lean, 0)
        counts = self.client.cache_counts()
        assert counts.get("obligation", 0) == len(self.goals), counts
        self.record("cold-counts", [counts])

        hit_runs = []
        ro_lean = self.ro("lean-ro", self.lean)
        for fn in self.goals:
            hit_runs.extend(
                self.check_step(
                    "hit-" + fn, fn, ro_lean, 0, repetitions=self.repetitions
                )
            )
        walls = sorted(r["wall_ms"] for r in hit_runs)
        self.measurements["hit_wall_ms_median"] = walls[len(walls) // 2]
        self.measurements["hit_wall_ms_min"] = walls[0]
        self.measurements["hit_wall_ms_max"] = walls[-1]
        self.verify_recency(self.measurements["clean_reference"])

        # Edit the shared premise: dependent goals recompute; disjoint serves.
        descriptor = self.project / "descriptor.json"
        doc = json.loads(descriptor.read_text())
        for f in doc["functions"]:
            if f["id"] == "qualify_fixture.root":
                for op in f["operations"]:
                    op["premises"] = ["P1", "P3"]
        descriptor.write_text(json.dumps(doc))
        self.measurements["premise_descriptor_sha256"] = tool_identity(descriptor)
        self.regen()
        reference_edited = self.clean_reference()
        self.measurements["clean_reference_edited"] = reference_edited
        for fn in ("root", "left", "right", "top"):
            self.check_step("edit-premise-" + fn, fn, self.lean, 0)
        ro_lean = self.ro("lean-ro", self.lean)
        disjoint_goal, disjoint_statement = self.goals["disjoint"]
        result = self.client.check(disjoint_goal, disjoint_statement, ro_lean)
        assert result["exit"] == 0, result["exit"]
        self.record(
            "edit-premise-disjoint-survives",
            [
                {
                    k: result[k]
                    for k in ("exit", "wall_ms", "cpu_ms", "rss_peak_kb", "tree_peak_kb")
                }
            ],
        )
        self.verify_recency(reference_edited)

        # Toolchain switches: a changed identity never serves a stale result.
        wrapper = make_wrapper(self.lean, str(self.out / "lean-wrapper"))
        wrapper_ro = self.ro("wrapper-ro", wrapper)
        for fn in self.goals:
            self.check_step("tool-switch-miss-" + fn, fn, wrapper_ro, 2)
        for fn in self.goals:
            self.check_step("tool-switch-recompute-" + fn, fn, wrapper, 0)
        wrapper2 = make_wrapper(
            self.lean, str(self.out / "lean-wrapper2"), ": second identity\n"
        )
        wrapper2_ro = self.ro("wrapper2-ro", wrapper2)
        for fn in self.goals:
            self.check_step("tool-change-stale-probe-" + fn, fn, wrapper2_ro, 2)
        self.measurements["tool_recency"] = (
            "a changed tool identity never serves; verified at every switch"
        )

        # Interrupt an in-flight post-edit check, then restart: no stale or
        # partial result may survive.
        doc = json.loads(descriptor.read_text())
        interrupt_edit(doc)
        descriptor.write_text(json.dumps(doc))
        self.measurements["interrupt_descriptor_sha256"] = tool_identity(descriptor)
        self.regen()
        top_goal, top_statement = self.goals["top"]
        argv = [
            self.client.cli,
            "proof",
            "check",
            "--project",
            self.client.project,
            "--report",
            "obligations.json",
            "--goal",
            top_goal,
            "--statement",
            top_statement,
            "--specification",
            "GoalSpec.lean",
            "--lean",
            self.lean,
        ]
        interrupted_at = time.monotonic()
        proc = subprocess.Popen(argv, cwd=self.client.project, start_new_session=True)
        time.sleep(1.0)
        assert proc.poll() is None, "the interruption control finished before it could be killed"
        os.killpg(proc.pid, 9)
        proc.wait(timeout=30)
        assert proc.returncode == -9, proc.returncode
        self.record(
            "interrupt-kill",
            [{"exit": proc.returncode,
              "elapsed_to_interrupt_ms": int((time.monotonic() - interrupted_at) * 1000)}],
        )
        # Probe with a byte-identical non-executable copy of the SAME tool
        # the killed run used: a hit would mean the interrupted run left a
        # servable result; a miss proves nothing stale survived.
        killed_probe = self.client.check(
            top_goal, top_statement, self.ro("lean-ro", self.lean)
        )
        assert killed_probe["exit"] == 2, killed_probe["exit"]
        self.record(
            "interrupt-no-stale-probe",
            [
                {
                    key: killed_probe[key]
                    for key in ("exit", "wall_ms", "cpu_ms", "rss_peak_kb", "tree_peak_kb")
                }
            ],
        )
        for fn in self.goals:
            self.check_step("restart-" + fn, fn, self.lean, 0)
        reference_interrupted = self.clean_reference()
        self.measurements["clean_reference_interrupted"] = reference_interrupted
        self.verify_recency(reference_interrupted)
        self.measurements["interrupt_recovery"] = (
            "restart checks every goal; verdicts match the clean reference at the interrupted edit"
        )

        after = resource.getrusage(resource.RUSAGE_CHILDREN)
        self.measurements["tree_peak_rss_kb"] = after.ru_maxrss
        return self.measurements


def run_persistent_series(cli, root, project, lean, out, mode, repetitions=1):
    """The persistent leg: resident watch sessions over the watch-v1
    contract, with per-run accounting, revision and tool binding, recency
    probes, interrupted-run recovery and clean-reference parity.

    In structural mode the machinery is exercised end to end and every
    invariant is asserted, but the timings are not a measurement: the
    comparative run happens only on the merged interface in a coordinated
    quiet window."""
    root = Path(root)
    project = Path(project)
    out = Path(out)
    out.mkdir(parents=True, exist_ok=True)
    shutil.copy(root / "experiments/e12/check-verify.py", project / "check-verify.py")
    (project / "marker.txt").write_text("v0\n")
    (project / "check-delay-ms").write_text("0")
    # Normalize the workload to the canonical public fixture instead of any
    # hardcoded premise state: both clients must start from the same named
    # public inputs (compare.sh asserts the identical initial digests), and
    # this series' own premise edit must always change the workload,
    # whatever state the project was assembled in (idempotent setup).
    fixture = root / "tests/fixtures/invalidate"
    shutil.copy(fixture / "GoalSpec.lean", project / "GoalSpec.lean")
    shutil.copy(fixture / "program.blood", project / "program.blood")
    doc = json.loads((fixture / "descriptor.json").read_text())
    doc["specification_sha256"] = tool_identity(project / "GoalSpec.lean")
    descriptor_path = project / "descriptor.json"
    descriptor_path.write_text(json.dumps(doc))

    measurements = {
        "client": "persistent",
        "mode": mode,
        "platform": {
            "system": platform.system(),
            "machine": platform.machine(),
            "python": platform.python_version(),
        },
        "workload": {
            "descriptor_sha256": tool_identity(project / "descriptor.json"),
            "specification_sha256": tool_identity(project / "GoalSpec.lean"),
            "program_sha256": tool_identity(project / "program.blood"),
        },
        "interface": "watch-v1 (schemas/watch-v1.json)",
        "cpu_accounting": (
            "cpu_ticks are utime+stime+cutime+cstime deltas of the watch "
            "process, which fold the whole run tree's reaped time into the "
            "ticks; the quantum is 1/CLK_TCK"
        ),
        "clock_ticks_per_second": os.sysconf("SC_CLK_TCK"),
        "sessions": [],
        "runs": [],
    }

    def regen_and_goals():
        gen = subprocess.run(
            [lean, "--run", str(root / "lean/Obligations/Generate.lean"),
             str(project / "descriptor.json")],
            capture_output=True, text=True, timeout=300,
        )
        assert gen.returncode == 0, gen.stderr
        (project / "obligations.json").write_text(gen.stdout)
        goals = {}
        for goal in json.loads(gen.stdout)["goals"]:
            fn = goal["id"].split("/")[2].split(".")[-1]
            goals[fn] = (goal["id"], goal.get("statement") or "")
        assert goals
        return goals

    goals = regen_and_goals()

    def clean_reference_at(tool):
        """A real --no-cache reference at the CURRENT report and the given
        tool identity: the parity baseline for the state that follows."""
        reference = {}
        for fn, (goal, statement) in goals.items():
            proc = subprocess.run(
                [cli, "proof", "check", "--project", str(project),
                 "--report", "obligations.json", "--goal", goal,
                 "--statement", statement, "--specification", "GoalSpec.lean",
                 "--lean", str(tool), "--no-cache"],
                cwd=str(project), capture_output=True, text=True, timeout=300,
            )
            reference[fn] = proc.returncode
        return reference

    # Reference at the initial (pre-edit) report with the pinned tool.
    reference_initial = clean_reference_at(lean)
    measurements["clean_reference_initial"] = reference_initial
    assert set(reference_initial.values()) == {0}, reference_initial

    # Setup: publish every goal cold so the first resident run serves.
    setup_runs = []
    for fn, (goal, statement) in goals.items():
        result = run_accounted(
            [cli, "proof", "check", "--project", str(project),
             "--report", "obligations.json", "--goal", goal,
             "--statement", statement, "--specification", "GoalSpec.lean",
             "--lean", lean], str(project))
        assert result["exit"] == 0, (fn, result["exit"], result["stderr"][:200])
        setup_runs.append({k: result[k] for k in
                           ("exit", "wall_ms", "cpu_ms", "rss_peak_kb")})
    measurements["setup_cold_publish"] = setup_runs

    def session_record(session, label, tool_note):
        session.measure = {
            "label": label,
            "tool": str(session.tool),
            "tool_sha256": tool_identity(session.tool),
            "tool_note": tool_note,
            "idle_tree_kb": session.idle_tree_kb,
            "startup_wall_ms": session.startup_wall_ms,
        }

    def drive(session, edit, timeout=300):
        """Apply an edit, await the session's next completion, account it,
        and bind it to the content revision the edit produced. The
        completion is the session's latest: its current pointer must hold."""
        session.sampler.begin_run()
        before_ticks = proc_cpu_ticks(session.proc.pid)
        started = time.monotonic()
        prior = len(session.completions())
        edit()
        expect = expected_revision(session.project, WatchSession.WATCHED)
        events = session.await_completion(prior + 1, timeout)
        wall_ms = int((time.monotonic() - started) * 1000)
        after_ticks = proc_cpu_ticks(session.proc.pid)
        tree_peak, lean_observed, lean_peak = session.sampler.run_samples()
        completion = [e for e in events if e.get("event") == "run_complete"][-1]
        assert completion["revision"] == expect, (
            completion["revision"], expect)
        assert completion["current"] is True, completion
        run = {
            "run_id": completion["run_id"],
            "revision": completion["revision"],
            "verdict": completion["verdict"],
            "current": completion["current"],
            "wall_ms": wall_ms,
            "cpu_ticks": after_ticks - before_ticks,
            "tree_peak_kb": tree_peak,
            "observed_lean_subprocess": lean_observed,
            "lean_peak_kb": lean_peak,
        }
        measurements["runs"].append(run)
        return completion, run

    def parity(completion, reference, note):
        """Exact goal outcomes against the reference captured at this
        report and tool identity."""
        states = {g["id"].split("/")[2].split(".")[-1]: g["status"]
                  for g in completion["goals"]}
        for fn, expected in reference.items():
            want = "proved" if expected == 0 else "open"
            assert states.get(fn) == want, (note, fn, states, expected)
        return True

    marker_n = 0

    def bump_marker():
        nonlocal marker_n
        marker_n += 1
        (project / "marker.txt").write_text("v%d\n" % marker_n)

    def land_descriptor(doc):
        staged_d = project / "descriptor.json.new"
        staged_o = project / "obligations.json.new"
        staged_d.write_text(json.dumps(doc))
        gen = subprocess.run(
            [lean, "--run", str(root / "lean/Obligations/Generate.lean"),
             str(staged_d)],
            capture_output=True, text=True, timeout=300,
        )
        assert gen.returncode == 0, gen.stderr
        staged_o.write_text(gen.stdout)
        os.replace(staged_d, project / "descriptor.json")
        os.replace(staged_o, project / "obligations.json")

    def land_premise_edit():
        doc = json.loads(descriptor_path.read_text())
        for f in doc["functions"]:
            if f["id"] == "qualify_fixture.root":
                for op in f["operations"]:
                    op["premises"] = ["P1", "P3"]
        land_descriptor(doc)

    # Session A: one resident watch across served runs and an invalidating
    # edit that recomputes inside the check.
    session_a = WatchSession(cli, project, lean, out,
                             max_runs=repetitions + 1, name="resident-a")
    session_a.start()
    session_record(session_a, "resident watch: served runs, then premise edit",
                   "the session tool is the pinned Lean")
    try:
        for _ in range(repetitions):
            completion, run = drive(session_a, bump_marker)
            assert run["verdict"] == "pass"
            assert parity(completion, reference_initial, "served run")
            affected = completion.get("affected") or []
            assert affected == [], affected
            # Every goal served from the cache: no Lean execution is
            # expected, and an observed Lean subprocess is recorded only
            # when actually observed.
            assert run["observed_lean_subprocess"] is False, run
            measurements["sessions"].append(session_a.measure)

        # The premise edit lands inside drive; the reference for this
        # state is captured AFTER the completion (same edited report, same
        # pinned identity) so it neither delays the settle nor pollutes
        # the run's wall accounting.
        completion, run = drive(session_a, land_premise_edit)
        measurements["premise_descriptor_sha256"] = tool_identity(descriptor_path)
        reference_edited = clean_reference_at(lean)
        measurements["clean_reference_edited"] = reference_edited
        assert set(reference_edited.values()) == {0}, reference_edited
        assert run["verdict"] == "pass"
        assert parity(completion, reference_edited, "premise edit")
        fns = sorted(g.split("/")[2].split(".")[-1]
                     for g in (completion.get("affected") or []))
        assert fns == ["left", "right", "root", "top"], fns
        # The invalidated goals recompute inside the check: Lean runs.
        assert run["observed_lean_subprocess"] is True, run
        measurements["sessions"].append(session_a.measure)
        session_a.wait_exit()
    finally:
        session_a.stop()

    # The changed-tool miss probe runs while the original-identity cache is
    # demonstrably populated, BEFORE the new-tool recompute. Population is
    # proven two ways: the cache report lists the obligation entries, and
    # the disjoint goal (unaffected by the premise edit) still serves under
    # the original identity's byte-identical non-executable copy.
    counts = json.loads(run_accounted(
        [cli, "cache", "report", "--project", str(project)],
        str(project))["stdout"])["counts"]
    assert counts.get("obligation", 0) == len(goals), counts
    ro_pinned = make_readonly_copy(lean, str(out / "lean-pinned-ro"))
    disjoint_goal, disjoint_statement = goals["disjoint"]
    disjoint_probe = run_accounted(
        [cli, "proof", "check", "--project", str(project),
         "--report", "obligations.json", "--goal", disjoint_goal,
         "--statement", disjoint_statement, "--specification", "GoalSpec.lean",
         "--lean", ro_pinned], str(project))
    assert disjoint_probe["exit"] == 0, disjoint_probe["exit"]
    measurements["original_identity_cache_populated"] = {
        "obligation_entries": counts.get("obligation"),
        "disjoint_served_under_original_identity": True,
    }

    wrapper = make_wrapper(lean, str(out / "lean-identity-b"))
    ro_probe = make_readonly_copy(wrapper, str(out / "lean-identity-b-ro"))

    # Session B: the changed identity must miss BEFORE anything recomputes
    # under it — nothing serves, so nothing stale is presented.
    session_b = WatchSession(cli, project, ro_probe, out, max_runs=1,
                             name="tool-miss-b")
    session_b.start()
    session_record(session_b, "changed-tool miss probe (before recompute)",
                   "byte-identical read-only copy of the wrapper identity")
    try:
        completion, run = drive(session_b, bump_marker)
        states = [g["status"] for g in completion["goals"]]
        assert "proved" not in states, (
            "a changed tool identity served a stale proof", completion["goals"])
        assert run["observed_lean_subprocess"] is False, run
        measurements["tool_recency"] = (
            "a changed tool identity never serves inside a resident session; "
            "probed while the original-identity cache was demonstrably "
            "populated and before any recompute under the new identity")
        measurements["sessions"].append(session_b.measure)
        session_b.wait_exit()
    finally:
        session_b.stop()

    # Session C: the recompute under the new identity, with its own
    # reference captured at this report with the wrapper tool (after the
    # completion, at the same state).
    session_c = WatchSession(cli, project, wrapper, out, max_runs=1,
                             name="tool-c")
    session_c.start()
    session_record(session_c, "changed tool identity recompute",
                   "wrapper: a second identity")
    try:
        completion, run = drive(session_c, bump_marker)
        reference_wrapper = clean_reference_at(wrapper)
        measurements["clean_reference_tool_switch"] = reference_wrapper
        assert set(reference_wrapper.values()) == {0}, reference_wrapper
        assert parity(completion, reference_wrapper, "tool switch recompute")
        assert run["observed_lean_subprocess"] is True, run
        measurements["sessions"].append(session_c.measure)
        session_c.wait_exit()
    finally:
        session_c.stop()

    # Session D: interrupt an in-flight run; nothing completes, nothing is
    # presented as current, and a restarted session recovers to the clean
    # verdicts of the corresponding state.
    (project / "check-delay-ms").write_text("6000")
    session_d = WatchSession(cli, project, lean, out, max_runs=5, name="interrupt-d")
    session_d.start()
    session_record(session_d, "interrupted run", "killed mid-check")
    try:
        # drive() is not used here: the run is interrupted, not awaited.
        doc = json.loads(descriptor_path.read_text())
        interrupt_edit(doc)
        land_descriptor(doc)
        measurements["interrupt_descriptor_sha256"] = tool_identity(descriptor_path)
        revision = expected_revision(project, WatchSession.WATCHED)
        events = session_d.await_run_start(1)
        assert any(e.get("event") == "run_start" and e.get("revision") == revision
                   for e in events), events
        time.sleep(0.5)
        os.killpg(os.getpgid(session_d.proc.pid), 9)
        session_d.proc.wait(timeout=30)
        session_d.sampler.stop()
        completions = session_d.completions()
        assert completions == [], completions
        measurements["interrupt"] = (
            "the killed in-flight run published no completion; no stale or "
            "partial result was presented as current")
    finally:
        session_d.stop()
    (project / "check-delay-ms").write_text("0")
    goals = regen_and_goals()

    session_e = WatchSession(cli, project, lean, out, max_runs=1, name="recover-e")
    session_e.start()
    session_record(session_e, "restart after interruption",
                   "the pinned Lean again")
    try:
        completion, run = drive(session_e, bump_marker)
        reference_interrupted = clean_reference_at(lean)
        measurements["clean_reference_interrupted"] = reference_interrupted
        assert parity(completion, reference_interrupted, "restart recovery")
        measurements["interrupt_recovery"] = (
            "the restarted session reproduced the clean reference verdicts "
            "captured at the corresponding edited report and identity")
        measurements["sessions"].append(session_e.measure)
        session_e.wait_exit()
    finally:
        session_e.stop()

    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    measurements["tree_peak_rss_kb"] = after.ru_maxrss
    measurements["observed_lean_subprocess_rule"] = (
        "an observed Lean subprocess is recorded only when a Lean process "
        "was actually observed in the watch tree during the run")
    measurements["snapshot_cache_writes"] = (
        "discarded: each run checks a private snapshot that is deleted at "
        "completion, so cache writes inside a run never reach the project — "
        "no warm Lean, no cross-snapshot cache persistence")
    return measurements


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--client", choices=["disk", "persistent"], default="disk")
    parser.add_argument("--cli", required=True)
    parser.add_argument(
        "--root", required=True, help="checkout root (for Generate.lean)"
    )
    parser.add_argument("--project", required=True)
    parser.add_argument("--lean", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--repetitions", type=int, default=5)
    parser.add_argument(
        "--measure", action="store_true",
        help="label the persistent run as a real measurement (default: "
             "structural exercise; the comparative measurement waits for "
             "the merged interface and a coordinated quiet window)")
    args = parser.parse_args()

    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    lean = resolve_lean_command(args.lean)
    if args.client == "persistent":
        measurements = run_persistent_series(
            args.cli, args.root, args.project, lean, args.out,
            "measure" if args.measure else "structural", args.repetitions)
        (out / "measurements.json").write_text(
            json.dumps(measurements, indent=2) + "\n")
        print(
            "e12: persistent client mode=%s runs=%d resident-lean-runs=%d"
            % (measurements["mode"], len(measurements["runs"]),
               sum(1 for r in measurements["runs"] if r["observed_lean_subprocess"])))
        return 0

    client = DiskClient(args.cli, str(Path(args.project).resolve()), lean)
    measurements = Series(
        client, args.root, args.project, lean, args.out, args.repetitions
    ).run()
    (out / "measurements.json").write_text(json.dumps(measurements, indent=2) + "\n")
    print(
        "e12: client=%s steps=%d hit-median=%sms"
        % (client.name, len(measurements["steps"]), measurements["hit_wall_ms_median"])
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
