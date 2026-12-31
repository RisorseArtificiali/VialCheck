#!/usr/bin/env bash
set -euo pipefail

script_dir=$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
checkout=$(CDPATH= cd -- "$script_dir/../../.." && pwd)

out=$(mktemp -d)
trap 'rm -rf -- "$out"' EXIT
sh "$checkout/build.sh" "$out/bin"

project="$out/project with spaces"
mkdir -p "$project/src/core"
cat > "$project/src/core/scheduler.blood" <<'BLOOD'
namespace scheduler;
pub fn dispatch(key: u32) -> u32 { return storage.helper.persist(key); }
BLOOD
cat > "$project/src/core/helper.blood" <<'BLOOD'
namespace storage.helper;
extern service Storage { fn read(key: u32) -> u32 = "storage_read"; }
pub fn persist(key: u32) -> u32 needs { Storage } { return Storage.read(key); }
BLOOD
printf '%s\n' '{"schema_version":1,"contracts":[{"operation":"storage.helper.Storage.read","contract_id":"storage-read-v1"}]}' > "$project/contracts.json"
vialcheck="$out/bin/vialcheck"
"$vialcheck" scope --project "$project" --source src/core/scheduler.blood --source src/core/helper.blood \
    --function scheduler.dispatch --property p1 --contracts contracts.json > "$out/bound.json"
"$vialcheck" scope --project "$project" --source src/core/scheduler.blood --source src/core/helper.blood \
    --function scheduler.dispatch --property p1 > "$out/unbound.json"
"$vialcheck" scope --project "$project" --source src/core/scheduler.blood \
    --function scheduler.dispatch --property p1 --contracts contracts.json > "$out/unresolved.json"
"$vialcheck" scope --project "$project" --source src/core/scheduler.blood --source src/core/helper.blood \
    --module scheduler > "$out/module.json"
"$vialcheck" scope --project "$project" --source src/core/scheduler.blood --source src/core/helper.blood \
    --path src/core > "$out/path.json"
if "$vialcheck" scope --project "$project" --source src/core/scheduler.blood --source src/core/helper.blood \
    --function missing.dispatch > "$out/invalid.json" 2> "$out/invalid.err"; then
    echo 'invalid selector unexpectedly succeeded' >&2
    exit 1
fi
sed -e 's/extern service/service/' -e 's/= "storage_read";/;/' \
    "$project/src/core/helper.blood" > "$project/src/core/internal_helper.blood"
"$vialcheck" scope --project "$project" --source src/core/scheduler.blood --source src/core/internal_helper.blood \
    --function scheduler.dispatch --property p1 --contracts contracts.json > "$out/internal.json"
python3 - "$out" <<'PYTHON'
import json
from pathlib import Path
import sys

out = Path(sys.argv[1])

def finding(name):
    value = json.loads((out / (name + ".json")).read_text())
    assert value["schema_version"] == 1 and value["ok"], value
    assert len(value["findings"]) == 1, value
    row, = value["findings"]
    assert row["property_id"] == "p1", row
    return row

bound = finding("bound")
assert bound["operation"] == "storage.helper.Storage.read" and bound["caller"] == "storage.helper.persist", bound
assert bound["path"] == "src/core/helper.blood" and bound["status"] == "contract_bound", bound
assert bound["contract_id"] == "storage-read-v1", bound
missing = finding("unbound")
assert missing["status"] == "missing_contract" and missing["contract_id"] == "", missing
unresolved = finding("unresolved")
assert unresolved["status"] == "unresolved_boundary" and unresolved["contract_id"] == "", unresolved
internal = finding("internal")
assert internal["operation"] == "storage.helper.Storage.read", internal
assert internal["status"] == "contract_bound", internal
assert internal["evidence_status"] == "assumed", internal

for row in (bound, missing, unresolved):
    expected_evidence_status = "assumed" if row["status"] == "contract_bound" else "unresolved"
    assert row["evidence_status"] == expected_evidence_status, row

bound_response = json.loads((out / "bound.json").read_text())
unbound_response = json.loads((out / "unbound.json").read_text())
unresolved_response = json.loads((out / "unresolved.json").read_text())
assert bound_response["contract_coverage_complete"] is True, bound_response
assert unbound_response["contract_coverage_complete"] is False, unbound_response
assert unresolved_response["contract_coverage_complete"] is False, unresolved_response
internal_response = json.loads((out / "internal.json").read_text())
assert internal_response["contract_coverage_complete"] is True, internal_response

module = json.loads((out / "module.json").read_text())
assert module["schema_version"] == 1 and module["ok"], module
assert module["roots"] == ["scheduler.dispatch"], module

path = json.loads((out / "path.json").read_text())
assert path["schema_version"] == 1 and path["ok"], path
assert path["roots"] == ["scheduler.dispatch", "storage.helper.persist"], path
PYTHON
echo PROJECT SCOPE CLI VERIFIED

storage="$out/storage-contract-cases"
mkdir -p "$storage"
cp "$checkout/tests/contracts/storage.blood" "$storage/"
cd "$storage"
printf '%s\n' 'Package { name: "storage_contract_cases", entry: "storage_contract_cases.main", ffi: Ffi {} }' > package.blood
for test_case in storage-write-persists storage-atomic-failure-preserves storage-timeout-indeterminate storage-ack-without-write-fails; do
    blood test --offline --engine vm --exact -k "$test_case" > check.log 2>&1 || { cat check.log; exit 1; }
    cat check.log
    grep -F 'picked=1 executed=1 passed=1' check.log >/dev/null
done
echo STORAGE PROVIDER CONTRACT CASES VERIFIED
echo SCOPE ACCEPTANCE VERIFIED
