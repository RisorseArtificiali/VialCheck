#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
compiler=${CAPTURE_COMPILER:?set CAPTURE_COMPILER}
clang=${CAPTURE_CLANG:?set CAPTURE_CLANG}
store=${CAPTURE_STD_STORE:?set CAPTURE_STD_STORE}
jars=${ENDIVE_JARS:?set ENDIVE_JARS}
wasmtime=${WASMTIME:-wasmtime}
lean=${LEAN:-lean}
output=${1:?usage: verify.sh OUTPUT_DIRECTORY}
unset PYTHONOPTIMIZE
mkdir -p "$output"
output=$(cd -- "$output" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
project="$work/project"
mkdir "$project"
cp -R "$root/examples/user-project" "$project/source"
cp -R "$root/examples/user-project" "$project/seed"
cp -R "$root/frontends/blood" "$work/frontend"

(cd "$work/frontend" && blood --all-errors build --dev capture_cli.main -o "$work/capture")
sh "$root/build.sh" "$work/bin"
sh "$root/runtimes/endive/build.sh" "$work/endive" "$jars"
cli="$work/bin/vialcheck"
digest=$(shasum -a 256 "$compiler" | cut -d' ' -f1)

capture() {
    "$work/capture" "$compiler" "$clang" "$store" "$project/$1" inventory "$2" "$project/$3" "$digest" "(u32,u32) to u64"
}
proof() {
    "$cli" proof check --lean "$lean" --project "$project" --report "$1" --goal "$2" \
        --statement "$3" --specification source/Specification.lean "${@:4}"
}
replay() {
    python3 "$root/tests/user-project/replay.py" "$project/$1" "$project/source/Specification.lean" \
        "$compiler" "$wasmtime" "$work/endive/endive-call" "$lean"
}

"$cli" assess --project "$project/source" --source inventory.blood --entry consume --json > "$output/assessment.json"
"$cli" scope --project "$project/source" --source inventory.blood --function inventory.consume \
    --property inventory-write --contracts Contracts.json > "$output/scope.json"
"$cli" spec review --project "$project/source" --property inventory-write --source Specification.lean \
    --assumptions Assumptions.txt --evidence Review.lean --origin agent --lean "$lean" > "$output/spec-review.json"
if [ -f "$project/source/Approval.json" ]; then
    "$cli" spec check-approval --project "$project/source" --property inventory-write --source Specification.lean \
        --assumptions Assumptions.txt --approval Approval.json --profile release --origin agent > "$output/approval.json"
else
    "$cli" spec check-approval --project "$project/source" --property inventory-write --source Specification.lean \
        --assumptions Assumptions.txt --profile development --origin agent > "$output/approval.json"
fi

for profile in minimal production; do
    capture source "$profile" "$profile"
    replay "$profile" > "$output/$profile-runtime.json"
    python3 - "$project" "$profile" "$compiler" <<'PYTHON'
import json
from pathlib import Path
import sys
project, profile, compiler = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
for mode in ("manual", "auto"):
    request = {
        "version": 1, "capture_directory": profile, "source_directory": "source",
        "compiler": compiler, "package": "inventory", "export_name": "consume",
        "use_source_order": mode == "auto",
    }
    (project / f"{profile}-{mode}.json").write_text(json.dumps(request))
PYTHON
    "$cli" mapping inspect "$project" "$profile-auto.json" > "$output/$profile-mapping.json"
    "$cli" mapping unresolved "$project" "$profile-manual.json" > "$output/$profile-unresolved.json"
    python3 - "$project" "$profile" "$output/$profile-unresolved.json" <<'PYTHON'
import json
from pathlib import Path
import sys
project, profile, receipt = Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3])
binding = json.loads(receipt.read_text())["binding"]
authored = json.loads((project / "source/ManualMappings.json").read_text())
for index, choice in enumerate(authored):
    patch = {"version": 1, "binding": binding, **choice}
    (project / f"{profile}-manual-{index}.json").write_text(json.dumps(patch))
PYTHON
    for index in 0 1 2 3; do
        "$cli" mapping validate "$project" "$profile-manual.json" "$profile-manual-$index.json" \
            > "$output/$profile-repair-$index.json"
    done
    for target in bir wasm; do
        stem="$profile-$target"
        python3 "$project/source/prepare_goals.py" "$output/assessment.json" "$output/scope.json" "$output/$profile-mapping.json" \
            "$project/source/inventory.blood" "$project/source/Specification.lean" \
            "$project/source/Assumptions.txt" "$target" > "$output/$stem-descriptor.json"
        "$lean" --run "$root/lean/Obligations/Generate.lean" "$output/$stem-descriptor.json" > "$project/$stem-goals.json"
        cp "$project/$stem-goals.json" "$output/$stem-goals.json"
        prefix="inventory-write/$target/consume"
        status=0
        proof "$stem-goals.json" "$prefix/inventory-add/arithmetic" successfulUpdate > "$output/$stem-auto.json" || status=$?
        if [ "$status" -gt 1 ]; then cat "$output/$stem-auto.json" >&2; exit "$status"; fi
        proof "$stem-goals.json" "$prefix/overflow-branch/step" rejectedUpdate \
            --mode manual --assistance agent --proof source/Manual.lean --proof-symbol reject_overflow > "$output/$stem-overflow.json"
        proof "$stem-goals.json" "$prefix/inventory-add/arithmetic" successfulUpdate \
            --mode manual --assistance agent --proof source/Manual.lean > "$output/$stem-manual.json"
    done
done

python3 - "$project/seed/inventory.blood" <<'PYTHON'
import sys
from pathlib import Path
path = Path(sys.argv[1])
source = path.read_text()
old = "    return (reply.writes.to_u64() << 32) | reply.total.to_u64();"
new = """    let repeated = provide { Storage.Recorder } { Storage.persist(reply.total, reply.writes) };
    return (repeated.writes.to_u64() << 32) | repeated.total.to_u64();"""
assert source.count(old) == 1
path.write_text(source.replace(old, new))
PYTHON
cmp "$project/source/Specification.lean" "$project/seed/Specification.lean"
cmp "$project/source/Assumptions.txt" "$project/seed/Assumptions.txt"
capture seed minimal seeded
status=0
replay seeded > "$output/seeded-runtime.json" || status=$?
test "$status" -eq 1
python3 "$root/tests/user-project/report.py" "$output"
