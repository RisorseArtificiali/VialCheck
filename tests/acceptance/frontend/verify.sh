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
manifest_src = root / "tests/frontends/minimal-manifest.json"

from jsonschema import Draft202012Validator
import json
root = "schemas/frontend-v1.json"
with open(root, "r", encoding="utf-8") as f:
    schema = json.load(f)
Draft202012Validator.check_schema(schema)
validator = Draft202012Validator(schema)


def run_case(desc, label):
    p = temp / (label + ".json")
    p.write_text(json.dumps(desc))
    r = subprocess.run([bin, "validate", "frontend", str(p)], capture_output=True, text=True, timeout=30)
    return r

def check(desc, label, expect_rc, expect_field=None, expect_valid=None, expect_bir=None):
    if expect_field != "manifest":
        if validator.is_valid(desc) != (expect_rc == 0):
            raise SystemExit(f"label: {label}")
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

# setup: copy manifest adjacent to each descriptor in tmp
for label in ["minimal", "blood"]:
    pass

blood = copy.deepcopy(minimal)
blood["frontend"] = "blood"
blood["tool"]["name"] = "blood"
blood["declared_level"] = "L2"
blood["observed_level"] = "L0"
blood["capabilities"] = [{"name": "wasm", "mandatory": False}] + [{"name": "capture", "mandatory": True}]

# copy manifest adjacent for each descriptor
for name, desc in [("minimal", minimal), ("blood", blood)]:
    p = temp / (name + ".json")
    p.write_text(json.dumps(desc))
    (temp / "minimal-manifest.json").write_text(manifest_src.read_text())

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

# numeric version 1.0 accepted
for name, desc in [("minimal", minimal), ("blood", blood)]:
    num_ver = copy.deepcopy(desc); num_ver["schema_version"] = 1.0
    check(num_ver, name + "_numeric_version", 0, expect_valid=True)

# v2 with only schema_version reports schema_version
for name, desc in [("minimal", minimal), ("blood", blood)]:
    only_ver = {"schema_version": 2}
    check(only_ver, name + "_only_schema_version", 1, expect_field="schema_version")

# index 1 emits capabilities.1.name after a correctly known wasm capability
for name, desc in [("minimal", minimal), ("blood", blood)]:
    idx1 = copy.deepcopy(desc)
    idx1["capabilities"] = [{"name": "wasm", "mandatory": False}, {"name": "unknown_cap", "mandatory": True}]
    check(idx1, name + "_index1_unknown", 1, expect_field="capabilities.1.name")

# all valid permitted level combinations 0-4
levels = ["L0", "L1", "L2", "L3", "L4"]
for d_idx, d_lvl in enumerate(levels):
    for o_idx, o_lvl in enumerate(levels):
        if o_idx > d_idx:
            continue
        for name, desc in [("minimal", minimal), ("blood", blood)]:
            combo = copy.deepcopy(desc)
            combo["declared_level"] = d_lvl
            combo["observed_level"] = o_lvl
            check(combo, f"{name}_levels_{d_lvl}_{o_lvl}", 0, expect_valid=True)

# empty capabilities reject
for name, desc in [("minimal", minimal), ("blood", blood)]:
    empty_caps = copy.deepcopy(desc)
    empty_caps["capabilities"] = []
    check(empty_caps, name + "_empty_capabilities", 1, expect_field="capabilities")

# optional capability with empty name reject
for name, desc in [("minimal", minimal), ("blood", blood)]:
    empty_name = copy.deepcopy(desc)
    empty_name["capabilities"] = [{"name": "", "mandatory": False}]
    check(empty_name, name + "_empty_cap_name", 1, expect_field="capabilities.0.name")

# unknown extra properties at root, tool and one capability reject with precise path
for name, desc in [("minimal", minimal), ("blood", blood)]:
    root_extra = copy.deepcopy(desc)
    root_extra["extra_root"] = "x"
    check(root_extra, name + "_extra_root", 1, expect_field="extra_root")
    tool_extra = copy.deepcopy(desc)
    tool_extra["tool"]["extra_tool"] = "x"
    check(tool_extra, name + "_extra_tool", 1, expect_field="tool.extra_tool")
    cap_extra = copy.deepcopy(desc)
    cap_extra["capabilities"][0]["extra_cap"] = "x"
    check(cap_extra, name + "_extra_cap", 1, expect_field="capabilities.0.extra_cap")

# missing or directory manifest gives manifest
for name, desc in [("minimal", minimal), ("blood", blood)]:
    missing_manifest = copy.deepcopy(desc)
    missing_manifest["manifest"] = "nonexistent-manifest.json"
    check(missing_manifest, name + "_missing_manifest", 1, expect_field="manifest")
    dir_manifest = copy.deepcopy(desc)
    dir_manifest["manifest"] = "."
    check(dir_manifest, name + "_dir_manifest", 1, expect_field="manifest")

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


for name, desc in [("minimal", minimal), ("blood", blood)]:
    check({**desc, "": 7}, name + "_empty_property", 1, expect_field="<empty>")
    check({**desc, "tool": {**desc["tool"], "": 7}},
          name + "_empty_tool_property", 1, expect_field="tool.<empty>")
    check({**desc, "capabilities": [{**desc["capabilities"][0], "": 7}]},
          name + "_empty_cap_property", 1, expect_field="capabilities.0.<empty>")

path = temp / "exact-version.json"
for token, expected in [("0.0001e4", 0), ("100.00e-2", 0), ("10.0", 1), ("1.00000000000000001", 1)]:
    path.write_text(json.dumps({**minimal, "schema_version": "TOKEN"}).replace('"TOKEN"', token))
    verdict = subprocess.run([bin, "validate", "frontend", str(path)], capture_output=True, text=True, timeout=30)
    if verdict.returncode != expected:
        raise SystemExit(f"FAIL exact numeric schema version {token}: {verdict.stdout}{verdict.stderr}")
    if expected and json.loads(verdict.stdout)["details"]["field"] != "schema_version":
        raise SystemExit(f"FAIL version field {token}: {verdict.stdout}")
print("PASS exact schema version and empty property fields")

PY_CASES
mkdir "$TMP/wasm-path"
ln -s "$(command -v wasm-tools)" "$TMP/wasm-path/wasm-tools"
out="$(env PATH="$TMP/wasm-path" "$BIN" validate wasm tests/acceptance/foundation/empty.wasm)"
printf '%s\n' "$out" | python3 -c 'import json,sys; v=json.load(sys.stdin); sys.exit(0 if v["verdict"]=="valid" and v["bir_available"] is False else 1)'
echo 'PASS FRONTEND CONFORMANCE'
