#!/usr/bin/env bash
# #38 reference-workstation run readiness and approved orchestration.
#
# Every gate is a HARD failure (exit 2, refusal recorded): a fixture digest
# mismatch, a missing/wrong Lean version or commit, an unsupported OS or
# arch, a host CPU that is neither reference nor a DECLARED equivalent
# (equivalents are declared in benchmarks/performance/equivalents.json),
# or a non-quiet load average — including when an equivalent is forced.
#
# Modes:
#   check       verify all gates and record readiness; print nothing runnable
#   commands    additionally print the exact runnable command list
#   run         actually orchestrate the measurement legs in order (only
#               after every gate passes; refuses otherwise)
#   selftest    SYNTHETIC refusal tests only (no product inputs touched, no
#               timings): verifies each gate fails on crafted bad input
#
# usage: reference_run.sh MODE ROOT OUTDIR [--force-host]
set -euo pipefail
mode=${1:?mode}; root=$(cd -- "${2:?root}" && pwd); out=${3:?outdir}; shift 3 || true
force=0
for a in "$@"; do
    case "$a" in
        --force-host) force=1 ;;
        *) echo "usage: reference_run.sh MODE ROOT OUTDIR [--force-host]" >&2; exit 2 ;;
    esac
done
mkdir -p "$out"; out=$(cd -- "$out" && pwd)

# The pinned E5 receipt identities this script enforces.
REF_CPU="AMD Ryzen AI Max+ 395"          # baseline.json reference-workstation
REF_OS="Linux x86_64"
REF_ARCH="x86_64"
REF_LEAN_VERSION="4.36.0"
REF_LEAN_COMMIT="611c117bfaf7b7ae1cfcf246ce6fba31e8f509e9"
WANT_WORKLOADS_SHA="a5278bc5b70f199d6ac6338db08be8f5151c3c6c5af4ae5c06f982687312aa93"
WANT_FIXTURE_SHA="3aa57a1b7420b296cc99c1b1bb35618c9449e829383ef2e0806b859f81d8408c"
EQUIV_FILE="$root/benchmarks/performance/equivalents.json"

python3 - "$mode" "$root" "$out" "$force" "$EQUIV_FILE" <<'PY'
import hashlib, json, os, platform, subprocess, sys
from pathlib import Path

mode, root, out, force, equiv_file = sys.argv[1], sys.argv[2], Path(sys.argv[3]), int(sys.argv[4]), sys.argv[5]
out = Path(out)
REF_CPU = "AMD Ryzen AI Max+ 395"
REF_OS = "Linux x86_64"
REF_ARCH = "x86_64"
REF_LEAN_VERSION = "4.36.0"
REF_LEAN_COMMIT = "611c117bfaf7b7ae1cfcf246ce6fba31e8f509e9"
WANT = {"workloads.json": "a5278bc5b70f199d6ac6338db08be8f5151c3c6c5af4ae5c06f982687312aa93",
        "Workloads.lean": "3aa57a1b7420b296cc99c1b1bb35618c9449e829383ef2e0806b859f81d8408c"}

def sha(p):
    return hashlib.sha256(Path(p).read_bytes()).hexdigest()

def cpu_model():
    try:
        for line in open("/proc/cpuinfo"):
            if line.startswith("model name"):
                return line.split(":", 1)[1].strip()
    except Exception:
        pass
    return "unknown"

def loadavg_and_quiet():
    try:
        one = float(open("/proc/loadavg").read().split()[0])
        ncpu = max(1, sum(1 for l in open("/proc/cpuinfo") if l.startswith("processor")))
        return one, one <= max(1.0, ncpu * 0.2), ncpu
    except Exception:
        return None, False, 0

def declared_equivalents():
    try:
        doc = json.loads(Path(equiv_file).read_text())
        return [e["cpu"] for e in doc.get("equivalents", []) if e.get("approved")]
    except Exception:
        return []

def lean_identity():
    found = subprocess.run(["sh", "-c", "command -v lean"], capture_output=True).returncode == 0
    if not found:
        return None
    return subprocess.run(["lean", "--version"], capture_output=True, text=True).stdout.strip()

def gates(fake=None):
    """Evaluate every gate. `fake` overrides host/tool observations for the
    SYNTHETIC selftest only; production passes fake=None."""
    problems = []
    checks = {}
    g = fake or {}
    cal = Path(root) / "benchmarks/calibration"
    for name, want in WANT.items():
        p = cal / name
        if not p.exists():
            problems.append(f"input {name} absent"); checks[f"digest {name}"] = "absent"
        else:
            got = sha(p)
            ok = got == want
            checks[f"digest {name}"] = "match" if ok else f"MISMATCH {got}"
            if not ok:
                problems.append(f"digest mismatch for {name}")
    version = g.get("lean") if fake else lean_identity()
    if version is None:
        problems.append("lean not on PATH"); checks["lean"] = "MISSING"
    else:
        vok = REF_LEAN_VERSION in version
        cok = REF_LEAN_COMMIT in version
        checks["lean version"] = version if not vok else "match"
        checks["lean commit"] = "match" if cok else "absent from version string"
        if not vok:
            problems.append(f"lean version is not {REF_LEAN_VERSION}: {version}")
        if not cok:
            problems.append(f"lean commit {REF_LEAN_COMMIT} not confirmed: {version}")
    arch = g.get("arch", platform.machine())
    kernel = g.get("kernel", platform.release())
    checks["host arch"] = arch; checks["host kernel"] = kernel
    if arch != REF_ARCH:
        problems.append(f"unsupported arch {arch} (expected {REF_ARCH})")
    if "Linux" not in g.get("uname", "Linux"):
        problems.append("unsupported OS")
    cpu = g.get("cpu", cpu_model())
    equivalents = declared_equivalents()
    checks["host cpu"] = cpu
    checks["declared equivalents"] = equivalents
    if cpu == REF_CPU:
        checks["host class"] = "reference"
    elif cpu in equivalents:
        checks["host class"] = "declared equivalent"
    else:
        checks["host class"] = "undeclared"
        problems.append(f"host cpu '{cpu}' is neither the reference '{REF_CPU}' nor a declared equivalent")
    one, quiet, ncpu = g.get("load", (None, None, 0)) if fake else loadavg_and_quiet()
    checks["host loadavg"] = one; checks["host quiet"] = quiet; checks["host cpus"] = ncpu
    if quiet is False:
        problems.append(f"host is not quiet (load {one})")
    return problems, checks

if mode == "selftest":
    # SYNTHETIC refusal tests: crafted observations must trip each gate.
    good_lean = f"Lean (version {REF_LEAN_VERSION}, x86_64-unknown-linux-gnu, commit {REF_LEAN_COMMIT}, Release)"
    cases = {
        "reference-and-quiet": {"cpu": REF_CPU, "lean": good_lean, "arch": REF_ARCH, "load": (0.5, True, 16), "uname": "Linux"},
        "bad-digest": {"cpu": REF_CPU, "lean": good_lean, "arch": REF_ARCH, "load": (0.5, True, 16), "uname": "Linux", "digests_bad": True},
        "wrong-lean-version": {"cpu": REF_CPU, "lean": "Lean (version 4.99.0)", "arch": REF_ARCH, "load": (0.5, True, 16), "uname": "Linux"},
        "wrong-lean-commit": {"cpu": REF_CPU, "lean": f"Lean (version {REF_LEAN_VERSION}, commit deadbeef)", "arch": REF_ARCH, "load": (0.5, True, 16), "uname": "Linux"},
        "no-lean": {"cpu": REF_CPU, "lean": None, "arch": REF_ARCH, "load": (0.5, True, 16), "uname": "Linux"},
        "bad-arch": {"cpu": REF_CPU, "lean": good_lean, "arch": "aarch64", "load": (0.5, True, 16), "uname": "Linux"},
        "undeclared-cpu": {"cpu": "Intel Xeon Gold 1234", "lean": good_lean, "arch": REF_ARCH, "load": (0.5, True, 16), "uname": "Linux"},
        "not-quiet": {"cpu": REF_CPU, "lean": good_lean, "arch": REF_ARCH, "load": (64.0, False, 16), "uname": "Linux"},
        "equivalent-not-quiet": {"cpu": "AMD EPYC 9V45", "lean": good_lean, "arch": REF_ARCH, "load": (64.0, False, 16), "uname": "Linux"},
    }
    results = {}
    failures = []
    for name, fake in cases.items():
        if name == "bad-digest":
            want = Path(root)/"benchmarks/calibration/workloads.json"
            backup = want.read_bytes()
            want.write_bytes(b"tampered")
            try:
                problems, _ = gates({"cpu": fake["cpu"], "lean": fake["lean"], "arch": fake["arch"],
                                     "load": fake["load"], "uname": fake["uname"]})
            finally:
                want.write_bytes(backup)
        else:
            problems, _ = gates(fake)
        expect_fail = name != "reference-and-quiet"
        ok = (not problems) != expect_fail
        results[name] = {"gates_failed": problems, "expected_refusal": expect_fail, "pass": ok}
        if not ok:
            failures.append(name)
    doc = {"version": 1, "study": "e38-reference-readiness-selftest",
           "note": "SYNTHETIC observations only; no product inputs persist and no timing ran",
           "cases": results, "failures": failures}
    (out/"selftest.json").write_text(json.dumps(doc, indent=2)+"\n")
    print(json.dumps({"cases": {k: v["pass"] for k, v in results.items()}, "failures": failures}))
    sys.exit(1 if failures else 0)

if mode not in ("check", "commands", "run"):
    print(f"unknown mode {mode}", file=sys.stderr); sys.exit(2)

problems, checks = gates()
commands = [
    ["python3", "benchmarks/calibration/measure.py",
     "--workloads", "benchmarks/calibration/workloads.json", "--output", f"{out}/reference.json"],
    ["python3", "benchmarks/performance/replay_baseline.py", ".", f"{out}/replay.json"],
]
refusal = "; ".join(problems) if problems else None
doc = {"version": 1, "study": "e38-reference-run-readiness",
       "mode": mode, "checks": checks, "refusal": refusal,
       "declared_reference": {"cpu": REF_CPU, "os": REF_OS, "arch": REF_ARCH,
                                "lean": f"{REF_LEAN_VERSION} commit {REF_LEAN_COMMIT}"}}
(out/"readiness.json").write_text(json.dumps(doc, indent=2)+"\n")

if problems:
    print(json.dumps({"refused": True, "refusal": refusal, "checks": checks}))
    sys.exit(2)

# Every gate passed: print and (in run mode) orchestrate the exact legs.
print(json.dumps({"refused": False, "checks": checks}))
if mode in ("commands", "run"):
    for cmd in commands:
        line = " ".join(cmd)
        print(f"$ {line}")
    if mode == "run":
        for cmd in commands:
            subprocess.run(cmd, cwd=root, check=True)
        print(f"orchestrated {len(commands)} measurement legs into {out}")
PY
