#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
compiler=${CAPTURE_COMPILER:?set CAPTURE_COMPILER to the VialCheck capture compiler}
clang=${CAPTURE_CLANG:?set CAPTURE_CLANG to Clang with the WASM linker on its tool path}
store=${CAPTURE_STD_STORE:?set CAPTURE_STD_STORE to the capture compiler standard store}
unset PYTHONOPTIMIZE
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
project="$work/project"
mkdir "$project"
cp -R "$root/frontends/blood/examples/budget" "$project/source"
cp -R "$root/frontends/blood" "$work/frontend"
(cd "$work/frontend" && blood --all-errors build --dev capture_cli.main -o "$work/capture")
digest=$(shasum -a 256 "$compiler" | cut -d' ' -f1)
for profile in minimal production; do
    "$work/capture" "$compiler" "$clang" "$store" "$project/source" budget "$profile" "$project/$profile" "$digest" "(u32,u32) to u64"
    python3 "$root/frontends/blood/validate_capture.py" "$project/$profile" "$compiler" "$project/source" "$profile" "$store"
done
sh "$root/build.sh" "$work/bin"
cli="$work/bin/vialcheck"
python3 - "$project" "$compiler" <<'PY'
from pathlib import Path
import json,sys
d=Path(sys.argv[1])
for profile in ("minimal","production"):
    for mode in ("ordered","ambiguous"):
        request={
            "version":1,"capture_directory":profile,"source_directory":"source",
            "compiler":sys.argv[2],"package":"budget","export_name":"consume",
            "use_source_order":mode=="ordered",
        }
        (d/f"{profile}-{mode}.json").write_text(json.dumps(request))
PY
for profile in minimal production; do
    if ! "$cli" mapping inspect "$project" "$profile-ordered.json" > "$project/$profile-inspected.json"; then
        cat "$project/$profile-inspected.json" >&2
        exit 1
    fi
    if ! "$cli" mapping unresolved "$project" "$profile-ambiguous.json" > "$project/$profile-open.json"; then
        cat "$project/$profile-open.json" >&2
        exit 1
    fi
done
python3 - "$project" <<'PY'
from pathlib import Path
import json,sys
d=Path(sys.argv[1])
for profile in ("minimal","production"):
    r=json.loads((d/f"{profile}-inspected.json").read_text())
    assert r["ok"] and r["binding"]["profile"]==profile, r
    assert [(l["id"],l["candidates"][0]["id"]) for l in r["links"]]==[
        ("parameter:available:bir","bir:slot:0"),("parameter:available:wasm","wasm:param:0"),
        ("parameter:cost:bir","bir:slot:1"),("parameter:cost:wasm","wasm:param:1")]
    assert r["wasm_memory_layout"]=="unresolved-without-source-location-evidence"
    assert all(l["status"]=="inferred" and len(l["candidates"])==1 for l in r["links"]),r
    r=json.loads((d/f"{profile}-open.json").read_text())
    assert len(r["links"])==4 and all(l["status"]=="unresolved" and len(l["candidates"])==2 for l in r["links"]),r
    if profile=="minimal":
        patch={"version":1,"binding":r["binding"],"link_id":"parameter:available:wasm","candidate_id":"wasm:param:0"}
        (d/"repair.json").write_text(json.dumps(patch))
        patch["candidate_id"]="wasm:param:99"
        (d/"unknown.json").write_text(json.dumps(patch))
    else:
        first=json.loads((d/"minimal-open.json").read_text())
        assert first["binding"]["wasm_sha256"]!=r["binding"]["wasm_sha256"]

PY
"$cli" mapping validate "$project" minimal-ambiguous.json repair.json > "$project/repaired.json"
rc=0
"$cli" mapping validate "$project" production-ambiguous.json repair.json > "$project/stale.json" || rc=$?
test "$rc" -eq 1
rc=0
"$cli" mapping validate "$project" minimal-ambiguous.json unknown.json > "$project/unknown-result.json" || rc=$?
test "$rc" -eq 1
python3 - "$project" <<'PY'
from pathlib import Path
import json,sys
d=Path(sys.argv[1])
r=json.loads((d/"repaired.json").read_text())
assert r["status"]=="repair-validated" and r["validated_candidate"]=="wasm:param:0" and not r["release_eligible"],r
r=json.loads((d/"stale.json").read_text())
assert r["status"]=="repair-rejected" and "stale" in r["diagnostic"] and not r["release_eligible"],r
r=json.loads((d/"unknown-result.json").read_text())
assert r["status"]=="repair-rejected" and "does not select" in r["diagnostic"] and not r["release_eligible"],r
PY
printf '%s\n' 'MAPPING CLI BOTH PROFILES VERIFIED'
