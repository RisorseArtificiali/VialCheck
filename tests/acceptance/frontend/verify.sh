#!/bin/bash
set -euo pipefail
ROOT="$(cd -- "$(dirname -- "$0")/../../.." && pwd)"
cd "$ROOT"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
sh build.sh "$TMP/install"
BIN="$TMP/install/vialcheck"
python3 - "$BIN" "$ROOT" "$TMP" <<'PY_CASES'
import copy, json, os, pathlib, subprocess, sys
bin = sys.argv[1]
root = pathlib.Path(sys.argv[2])
temp = pathlib.Path(sys.argv[3])
import json, copy, subprocess
from pathlib import Path

minimal = json.loads((root / "tests/frontends/minimal.json").read_text())

def run_case(desc, label):
    p = temp / (label + ".json")
    p.write_text(json.dumps(desc))
    r = subprocess.run([bin, "validate", "frontend", str(p)], capture_output=True, text=True)
    return r

def check(desc, label, expect_rc, expect_field=None, expect_valid=None, expect_bir=None):
    r = run_case(desc, label)
    if r.returncode != expect_rc:
        raise SystemExit(f"FAIL {label}: expected rc {expect_rc}, got {r.returncode}; stdout={r.stdout!r}; stderr={r.stderr!r}")
    out = json.loads(r.stdout)
    if expect_valid is not None and out.get("ok") != expect_valid:
        raise SystemExit(f"FAIL {label}: expected ok={expect_valid}, got {out!r}")
    if expect_bir is not None and out.get("bir_available") != expect_bir:
        raise SystemExit(f"FAIL {label}: expected bir_available={expect_bir}, got {out!r}")
    if expect_field is not None:
        if out.get("details", {}).get("field") != expect_field:
            raise SystemExit(f"FAIL {label}: expected details.field={expect_field!r}, got {out!r}")
    print("PASS", label)

blood = copy.deepcopy(minimal)
blood["frontend"] = "blood"
blood["tool"]["name"] = "blood"
blood["declared_level"] = "L2"
blood["observed_level"] = "L0"
blood["capabilities"] = [{"name": "wasm", "mandatory": False}] + [{"name": "capture", "mandatory": True}]

for name, desc in [("minimal", minimal), ("blood", blood)]:
    check(desc, name + "_valid", 0, expect_valid=True, expect_bir=False)
    bad_ver = copy.deepcopy(desc); bad_ver["schema_version"] = 2
    check(bad_ver, name + "_schema_version", 1, expect_field="schema_version")
    bad_mand = copy.deepcopy(desc)
    bad_mand["capabilities"] = [{"name": "unknown_cap", "mandatory": True}] + list(desc.get("capabilities", []))
    check(bad_mand, name + "_unknown_mandatory", 1, expect_field="capabilities.0.name")
    bad_opt = copy.deepcopy(desc)
    bad_opt["capabilities"] = [{"name": "unknown_cap", "mandatory": False}] + list(desc.get("capabilities", []))
    check(bad_opt, name + "_unknown_optional", 0)

# observed_level exceeding declared must be reported
over = copy.deepcopy(blood)
over["observed_level"] = "L3"
r = run_case(over, "blood_observed_exceeds_declared")
out = json.loads(r.stdout) if r.stdout.strip() else {}
if r.returncode != 1:
    raise SystemExit(f"FAIL blood_observed_exceeds_declared: expected rc 1, got {r.returncode}; stdout={r.stdout!r}; stderr={r.stderr!r}")
if out.get("details", {}).get("field") != "observed_level":
    raise SystemExit(f"FAIL blood_observed_exceeds_declared: expected details.field='observed_level', got {out!r}")
print("PASS blood_observed_exceeds_declared")
PY_CASES
mkdir "$TMP/wasm-path"
ln -s "$(command -v wasm-tools)" "$TMP/wasm-path/wasm-tools"
out="$(env PATH="$TMP/wasm-path" "$BIN" validate wasm tests/acceptance/foundation/empty.wasm)"
printf '%s\n' "$out" | python3 -c 'import json,sys; v=json.load(sys.stdin); sys.exit(0 if v["verdict"]=="valid" and v["bir_available"] is False else 1)'
echo 'PASS FRONTEND CONFORMANCE'
