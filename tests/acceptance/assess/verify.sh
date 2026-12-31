#!/bin/sh
set -eu
root=$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
sh "$root/build.sh" "$out"
python3 - "$out/vialcheck" "$root" <<'PY_ASSESS'
import json
from pathlib import Path
import subprocess
import sys
exe = sys.argv[1]
root = Path(sys.argv[2])
relative = "tests/acceptance/assess/mixed.blood"
base = [exe, "assess", "--project", str(root), "--source", relative]
def run(*opts, expected=0):
    p = subprocess.run([*base, *opts], capture_output=True, text=True, timeout=30)
    assert p.returncode == expected, (p.returncode, p.stdout, p.stderr)
    return p.stdout
report = json.loads(run("--json"))
assert report["ok"] and set(report["entries"]) == {"mixed_entry", "recursive_entry"}
assert report["source"] == str(root / relative), report
assert report["counts"]["contract_required"] == 1 and report["counts"]["unsupported"] >= 1
one = json.loads(run("--json", "--entry", "mixed_entry"))
human = run("--entry", "mixed_entry")
counts = {line.split()[0]:int(line.split()[1]) for line in human.splitlines() if line.split() and line.split()[0] in one["counts"]}
assert one["ok"] and counts == one["counts"], (one, human)
assert one["entries"] == ["mixed_entry"] and all(item["declaration"] != "unrelated_helper" for item in one["findings"])
absent = json.loads(run("--json", "--entry", "missing_entry", expected=1))
assert not absent["ok"] and absent["diagnostic"], absent
subprocess.run([exe, "validate", "wasm", str(root / "tests/acceptance/foundation/empty.wasm")], check=True, capture_output=True)

import shutil
import tempfile
with tempfile.TemporaryDirectory() as work:
    project = Path(work)
    build_config = [exe, "assess", "--project", work, "--json"]
    empty = subprocess.run(build_config, capture_output=True, text=True)
    assert empty.returncode == 1 and not json.loads(empty.stdout)["ok"], empty
    first = project / "single.blood"
    shutil.copyfile(root / relative, first)
    (project / "package.blood").touch()
    single_source = subprocess.run(build_config, capture_output=True, text=True)
    assert single_source.returncode == 0 and json.loads(single_source.stdout)["source"] == str(first), single_source
    duplicate = project / "second.blood"
    shutil.copyfile(first, duplicate)
    ambiguous = subprocess.run(build_config, capture_output=True, text=True)
    assert ambiguous.returncode == 1 and not json.loads(ambiguous.stdout)["ok"], ambiguous
    explicit = subprocess.run([*build_config,"--source","second.blood"], capture_output=True, text=True)
    assert explicit.returncode == 0 and json.loads(explicit.stdout)["source"] == str(duplicate), explicit
    wrong_suffix = duplicate.with_suffix(".rs")
    shutil.copyfile(duplicate, wrong_suffix)
    wrong_frontend = subprocess.run([*build_config,"--source","second.rs"], capture_output=True, text=True)
    assert wrong_frontend.returncode == 1 and not json.loads(wrong_frontend.stdout)["ok"], wrong_frontend

dynamic = subprocess.run(
    [exe, "assess", "--project", str(root), "--source",
     "tests/acceptance/assess/dynamic.blood", "--entry", "dynamic_entry", "--json"],
    check=True, capture_output=True, text=True, timeout=30
)
dynamic_report = json.loads(dynamic.stdout)
callbacks = [f for f in dynamic_report["findings"] if
             f["entry"] == "dynamic_entry" and f["target"] == "callback"]
assert len(callbacks) == 1 and callbacks[0]["status"] == "unsupported" and callbacks[0]["line"] == 3, dynamic_report
print("ASSESS ACCEPTANCE VERIFIED")


PY_ASSESS
