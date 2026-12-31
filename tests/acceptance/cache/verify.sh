#!/usr/bin/env bash
# Public acceptance entry point for issue #35.
# Takes inputs from the clean checkout and documented prerequisites.
# Uses an isolated output directory. Returns zero only when every expected
# result, including each negative control, matches.
# Usage: tests/acceptance/cache/verify.sh COMPILER STORE CLANG LEAN
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"

if [ "$#" -ne 4 ]; then
    echo "usage: $0 COMPILER STORE CLANG LEAN" >&2
    exit 2
fi

command -v blood >/dev/null || { echo "blood not found in PATH" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 not found in PATH" >&2; exit 1; }
for f in "$1" "$3" "$4"; do
  [ -x "$f" ] || { echo "not executable: $f" >&2; exit 1; }
done
[ -d "$2" ] || { echo "bad store: $2" >&2; exit 1; }

out=$(mktemp -d "${TMPDIR:-/tmp}/vialcheck-cache-test.XXXXXX")
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$ROOT/build.sh" "$out"

python3 - "$out" "$ROOT" "$1" "$2" "$3" "$4" <<'PY'
import hashlib
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

out, root, compiler, store, clang, lean = map(Path, sys.argv[1:])
cli = out / "vialcheck"
project = out / "project"
shutil.copytree(root / "frontends/blood/examples/budget", project)
env = dict(os.environ, BLOOD_CC=str(clang), BLOOD_OFFLINE="1")
cache_dir = project / ".vialcheck/cache"


def command(args, check=False):
    return subprocess.run([str(a) for a in args], text=True, capture_output=True, check=check, env=env, timeout=600)


def verify(label, *args, ok=True, mode=None, identity=None):
    result = command([cli, *args, "--project", project])
    print(label, f"exit={result.returncode}", result.stdout.strip()[:160], result.stderr.strip()[:160], flush=True)
    assert (result.returncode == 0) == ok, (label, result.stdout, result.stderr)
    report = json.loads(result.stdout)
    assert report["schema_version"] == 1 and report["ok"] is ok, (label, report)
    if mode is not None:
        assert report["mode"] == mode, (label, report)
    if identity is not None:
        assert report["identity"] == identity, (label, report)
    return report


def cache_report(label="cache report"):
    result = command([cli, "cache", "report", "--project", project])
    assert result.returncode == 0, (label, result.stdout, result.stderr)
    report = json.loads(result.stdout)
    assert report["schema_version"] == 1, (label, report)
    print(label, json.dumps(report["counts"]), flush=True)
    return report


def entry_for(report, kind, **scope_fields):
    matches = [e for e in report["entries"] if e["kind"] == kind and e["valid"]
               and all(e["scope"].get(k) == v for k, v in scope_fields.items())]
    assert len(matches) == 1, (kind, scope_fields, json.dumps(report["entries"])[:400])
    return matches[0]


def entry_path(entry):
    return cache_dir / "entries" / entry["key"]


# Pinned toolchain for the native build flow (mirrors docs/reference/build.md).
pin = {
    "schema_version": 1, "tool": "blood", "strategy": "instrumented",
    "version": command([compiler, "--version"], check=True).stdout.strip(),
    "target": "linux-x86_64", "capabilities": ["wasm", "bir-capture"],
    "digest": hashlib.sha256(compiler.read_bytes()).hexdigest(),
    "store_digest": command([cli, "toolchain", "fingerprint", store], check=True).stdout.strip(),
}
lockfile = out / "pin.json"
lockfile.write_text(json.dumps(pin))
install = command([cli, "toolchain", "install", lockfile, compiler, store, project])
assert install.returncode == 0, (install.returncode, install.stdout, install.stderr)
(project / "vialcheck.toml").write_text(
    '[blood]\npackage = "budget"\ntype_metadata = "(u32,u32) to u64"\neffects = []\n'
)

# Fresh project: the cache is empty and the report is still valid.
empty = cache_report("empty cache report")
assert empty["entries"] == [] and empty["counts"] == {"artifact": 0, "obligation": 0, "invalid": 0}, empty

# 2.4-01: the first run builds; the unchanged run is reused after restarting.
first = verify("First build", mode="native")
assert first["identity"], first
report = cache_report()
assert report["counts"]["artifact"] == 1 and report["counts"]["obligation"] == 0, report
artifact_entry = entry_for(report, "artifact", identity=first["identity"])
assert artifact_entry["scope"]["capture_profile"] == first["capture_profile"], artifact_entry

verify("Reused run after restart", mode="cache", identity=first["identity"])
verify("Receipt reuse keeps its mode", "--no-build", mode="reuse", identity=first["identity"])

# An explicit rebuild bypasses the cache and publishes its own complete entry.
rebuilt = verify("Rebuild bypasses cache", "build", "--rebuild", mode="native")
assert rebuilt["identity"] != first["identity"], rebuilt
report = cache_report()
assert report["counts"]["artifact"] == 2, report
verify("Newest entry serves the next run", mode="cache", identity=rebuilt["identity"])

# 2.4-02: a corrupt digest cannot publish or serve invalid evidence.
entry = entry_for(cache_report(), "artifact", identity=rebuilt["identity"])
entry_path(entry).joinpath("payload.json").write_text('{"corrupted": true}')
verify("Corrupt payload never yields a hit", "build", mode="native")
current = verify("Cache restored after corrupt lookup", "build", mode="cache")

# A partial write cannot yield a hit either.
entry = entry_for(cache_report(), "artifact", identity=current["identity"])
data = entry_path(entry).joinpath("payload.json").read_bytes()
entry_path(entry).joinpath("payload.json").write_bytes(data[:10])
verify("Partial payload never yields a hit", "build", mode="native")
current = verify("Cache republished after partial write", "build", mode="cache")

# A forged, digest-consistent payload cannot serve a claim it does not match.
entry = entry_for(cache_report(), "artifact", identity=current["identity"])
forged = {"schema_version": 1, "kind": "artifact",
          "claim": {k: ("0" * 64 if k == "identity" else v) for k, v in entry["scope"].items()},
          "report": None}
payload_bytes = json.dumps(forged).encode()
entry_path(entry).joinpath("payload.json").write_bytes(payload_bytes)
meta = json.loads(entry_path(entry).joinpath("entry.json").read_text())
meta["payload_sha256"] = hashlib.sha256(payload_bytes).hexdigest()
entry_path(entry).joinpath("entry.json").write_text(json.dumps(meta))
verify("Forged claim never yields a hit", "build", mode="native")
current = verify("Cache republished after forged claim", "build", mode="cache")

# Competing producers converge on complete entries; no partial publication.
shutil.rmtree(cache_dir)
p1 = subprocess.Popen([str(cli), "--project", str(project)], text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
p2 = subprocess.Popen([str(cli), "--project", str(project)], text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
o1 = p1.communicate(timeout=600)
o2 = p2.communicate(timeout=600)
print("racing producers", f"exit1={p1.returncode}", f"exit2={p2.returncode}", flush=True)
assert p1.returncode == 0 and p2.returncode == 0, (o1, o2)
assert json.loads(o1[0])["ok"] and json.loads(o2[0])["ok"], (o1[0], o2[0])
report = cache_report()
assert report["counts"]["invalid"] == 0, report
assert report["counts"]["artifact"] >= 1, report
verify("Cache hit after racing producers", mode="cache")

# A writer terminated mid-run never leaves a partial or invalid entry.
shutil.rmtree(cache_dir)
killed = subprocess.Popen([str(cli), "--project", str(project)], text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
time.sleep(2)
killed.kill()
killed.communicate(timeout=60)
report = cache_report()
assert report["counts"]["invalid"] == 0, report
verify("Cache valid after killed writer", "build")
verify("Cache hit after killed writer", "build", mode="cache")

# Clean storage rerun: deleting the cache changes nothing semantically.
shutil.rmtree(cache_dir)
verify("Clean storage rebuild", "build", mode="native")
verify("Clean storage reuse", "build", mode="cache")

# 2.4-01 (obligations): an individual function proof is reused after restarting.
for f in (root / "tests/fixtures/tactics").glob("*.lean"):
    shutil.copy(f, project / f.name)
fixture = json.loads((root / "tests/fixtures/goals/program.json").read_text())
fixture["specification_sha256"] = hashlib.sha256((project / "GoalSpec.lean").read_bytes()).hexdigest()
fixture["statement_bindings"] = [
    {"goal_id": "rollback/source/obligation_fixture.pure/add/arithmetic", "statement": "regular"},
]
(project / "descriptor.json").write_text(json.dumps(fixture))
generated = command([lean, "--run", root / "lean/Obligations/Generate.lean", project / "descriptor.json"])
assert generated.returncode == 0, generated.stderr
(project / "obligations.json").write_text(generated.stdout)
goal = next(g["id"] for g in json.loads((project / "obligations.json").read_text())["goals"]
            if g.get("statement") == json.loads('"regular"'))
(project / "ChangedSpec.lean").write_text((project / "GoalSpec.lean").read_text() + "\n-- changed revision\n")

# A byte-identical but non-executable Lean copy: identical tool identity, and a
# real driver invocation would fail to start. A served receipt proves reuse.
readonly_lean = out / "lean-readonly"
shutil.copy2(lean, readonly_lean)
os.chmod(readonly_lean, 0o644)


def check(label, expected, *args, status=None):
    result = command([cli, "proof", "check", "--project", project, "--report", "obligations.json", *args])
    print(label, f"exit={result.returncode}", result.stdout.strip()[:160], result.stderr.strip()[:160], flush=True)
    assert result.returncode == expected, (label, result.returncode, result.stdout, result.stderr)
    receipt = json.loads(result.stdout)
    if status is not None:
        assert receipt["status"] == status, (label, receipt)
    return receipt


AUTO = ["--goal", goal, "--statement", "regular", "--specification", "GoalSpec.lean"]
MANUAL = AUTO + ["--mode", "manual", "--proof", "Manual.lean"]

check("First obligation check", 0, "--lean", lean, *AUTO, status="proved")
check("Second independent obligation", 0, "--lean", lean, *MANUAL, status="proved")
report = cache_report()
assert report["counts"]["obligation"] == 2, report
obligation_entry = entry_for(report, "obligation", goal_id=goal, mode="automatic")
assert obligation_entry["scope"]["specification_sha256"] == fixture["specification_sha256"], obligation_entry

# 2.4-01: the same obligation is reused in a new process without running Lean.
check("Reused obligation after restart", 0, "--lean", readonly_lean, *AUTO, status="proved")

# A corrupt obligation payload forces a real re-check (which cannot start Lean).
entry = entry_for(cache_report(), "obligation", goal_id=goal, mode="automatic")
entry_path(entry).joinpath("payload.json").write_text('{"corrupted": true}')
check("Corrupt obligation never yields a hit", 2, "--lean", readonly_lean, *AUTO)
check("Obligation rechecked after corruption", 0, "--lean", lean, *AUTO, status="proved")
check("Obligation reused again", 0, "--lean", readonly_lean, *AUTO, status="proved")

# A changed specification or tighter limits are distinct claims, never served.
CHANGED = ["--goal", goal, "--statement", "regular", "--specification", "ChangedSpec.lean"]
check("Changed specification misses", 2, "--lean", lean, *CHANGED)
check("Tighter limits miss", 1, "--lean", lean, *AUTO + ["--memory-mib", "1"])

# Competing obligation producers race on one key and converge on one entry.
shutil.rmtree(entry_path(entry_for(cache_report(), "obligation", goal_id=goal, mode="automatic")))
p1 = subprocess.Popen([str(cli), "proof", "check", "--project", str(project), "--report", "obligations.json",
                       "--lean", str(lean), *AUTO], text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
p2 = subprocess.Popen([str(cli), "proof", "check", "--project", str(project), "--report", "obligations.json",
                       "--lean", str(lean), *AUTO], text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
o1 = p1.communicate(timeout=600)
o2 = p2.communicate(timeout=600)
print("racing proofs", f"exit1={p1.returncode}", f"exit2={p2.returncode}", flush=True)
assert p1.returncode == 0 and p2.returncode == 0, (o1, o2)
report = cache_report()
assert report["counts"]["obligation"] == 2 and report["counts"]["invalid"] == 0, report
check("Obligation reused after race", 0, "--lean", readonly_lean, *AUTO, status="proved")

# A terminated proof writer never leaves a partial entry behind.
shutil.rmtree(entry_path(entry_for(cache_report(), "obligation", goal_id=goal, mode="automatic")))
killed = subprocess.Popen([str(cli), "proof", "check", "--project", str(project), "--report", "obligations.json",
                           "--lean", str(lean), *AUTO], text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
time.sleep(1)
killed.kill()
killed.communicate(timeout=60)
report = cache_report()
assert report["counts"]["invalid"] == 0, report
check("Obligation rechecked after killed writer", 0, "--lean", lean, *AUTO, status="proved")

# 2.4-03: one report distinguishes complete artifact results from reused obligations.
report = cache_report()
kinds = {e["kind"] for e in report["entries"]}
assert "artifact" in kinds and "obligation" in kinds, report
assert report["counts"]["artifact"] >= 1 and report["counts"]["obligation"] == 2, report
assert report["counts"]["invalid"] == 0, report

print("CLI CACHE MODES VERIFIED", flush=True)
PY
