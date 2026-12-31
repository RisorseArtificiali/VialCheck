#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
cd "$ROOT"
unset PYTHONOPTIMIZE
LEAN=${LEAN:-lean}
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
sh "$ROOT/build.sh" "$d/bin"
mkdir "$d/project"
cp "$ROOT/lean/Mapping/Explicit.lean" "$d/project/Explicit.lean"
cp "$ROOT/tests/fixtures/mapping/ledger.json" "$d/project/map.json"
cli="$d/bin/vialcheck"
"$cli" spec map --lean "$LEAN" --project "$d/project" --mapping map.json --explicit Explicit.lean > "$d/pass.json"
"$cli" spec map --lean "$LEAN" --project "$d/project" --mapping map.json --explicit Explicit.lean > "$d/repeat.json"
cmp "$d/pass.json" "$d/repeat.json"
python3 - "$d" <<'PYTHON'
import copy
import hashlib
import json
from pathlib import Path
import sys
d=Path(sys.argv[1])
project=d/"project"
mapping=json.loads((project/"map.json").read_text())
report=json.loads((d/"pass.json").read_text())
assert report["ok"] and report["status"]=="checked", report
assert report["property_id"]=="ledger", report
assert report["mapping_sha256"]==hashlib.sha256((project/"map.json").read_bytes()).hexdigest(), report
assert report["explicit_sha256"]==hashlib.sha256((project/"Explicit.lean").read_bytes()).hexdigest(), report
assert len(report["proved_links"])==3, report
assert {row["name"] for row in report["assumed_operations"]}=={"charge","rollback"}, report
assert "theorem declarative_matches_explicit" in report["generated_lean"], report
swapped=copy.deepcopy(mapping)
swapped["fields"][0]["concrete"],swapped["fields"][1]["concrete"]="consumed","available"
(project/"swapped.json").write_text(json.dumps(swapped))
missing=copy.deepcopy(mapping)
missing["operations"].pop()
(project/"missing.json").write_text(json.dumps(missing))
(project/"range.lean").write_text((project/"Explicit.lean").read_text()+"\nexample : 4294967296 < 2 ^ 32 := by decide\n")
PYTHON
expect_failure() {
    expected=$1
    name=$2
    shift 2
    if "$cli" spec map --lean "$LEAN" --project "$d/project" "$@" > "$d/$name.json"; then
        echo "accepted negative case $name" >&2
        exit 1
    else
        test "$?" -eq "$expected"
    fi
    python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); assert not r["ok"] and r["diagnostic"] and not r["proved_links"],r' "$d/$name.json"
}
expect_failure 2 swapped --mapping swapped.json --explicit Explicit.lean
expect_failure 2 missing --mapping missing.json --explicit Explicit.lean
expect_failure 1 range --mapping map.json --explicit range.lean
expect_failure 2 absolute --mapping "$d/project/map.json" --explicit Explicit.lean
expect_failure 1 lean_noop --mapping map.json --explicit Explicit.lean --lean true
echo MAPPING PUBLIC ACCEPTANCE VERIFIED
