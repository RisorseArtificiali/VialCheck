#!/usr/bin/env bash
# Public acceptance entry point for issue #46 (E13 property extraction from
# the restricted toy budget generator). Takes inputs from the clean checkout
# and documented prerequisites. Uses an isolated output directory. Returns
# zero only when every expected result, including each negative control,
# matches.
#
# Prerequisites: blood (with BLOOD_STD_STORE), python3, and the paired
# capture toolchain (CAPTURE_COMPILER, CAPTURE_CLANG, CAPTURE_STD_STORE with
# wasm-ld visible beside CAPTURE_CLANG). See docs/contributors/e13.md.
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
cd "$root"

compiler=${CAPTURE_COMPILER:?set CAPTURE_COMPILER to the paired compiler}
clang=${CAPTURE_CLANG:?set CAPTURE_CLANG}
store=${CAPTURE_STD_STORE:?set CAPTURE_STD_STORE}

command -v blood >/dev/null || { echo "blood not found in PATH" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 not found in PATH" >&2; exit 1; }
unset PYTHONOPTIMIZE

# The capture build runs under "env -i PATH=<CAPTURE_CLANG dir>:/usr/bin:/bin";
# wasm-ld must resolve there or the inner build fails silently with exit 10.
if ! env -i PATH="$(dirname -- "$clang"):/usr/bin:/bin" sh -c 'command -v wasm-ld >/dev/null 2>&1'; then
    echo 'wasm-ld is not visible to the capture clean environment (PATH=<CAPTURE_CLANG dir>:/usr/bin:/bin).' >&2
    echo 'Put wasm-ld beside CAPTURE_CLANG or on /usr/bin; see docs/reference/capture.md for split installations.' >&2
    exit 10
fi

SEED=20261231
CASES=24
out=${1:-$(mktemp -d)}
mkdir -p "$out"
out=$(cd -- "$out" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# --- stage 1: the restricted generator produces the report -----------------
mkdir -p "$work/gen"
cp frontends/blood/generate.blood frontends/blood/shrink.blood "$work/gen/"
cat > "$work/gen/package.blood" <<'EOF'
Package {
    name: "vialcheck_generate",
    entry: "generate_cli.main",
    ffi: Ffi {}
}
EOF
(cd "$work/gen" && blood --all-errors build --dev generate_cli.main -o "$work/vialcheck-generate" >/dev/null)
"$work/vialcheck-generate" generate --seed "$SEED" --cases "$CASES" --out "$out/report.json" >/dev/null

# --- stage 2: capture the checked BIR of the same fixture -------------------
# Since #94 the frontend tree is independently loadable: shrink.blood ships
# inside frontends/blood, so staging the frontend alone builds any entry
# point. (Historical note: between #93 and #94, generate.blood referenced
# vialcheck_scenarios_shrink from src/scenarios/shrink.blood and a frontend
# tree copied without that file failed to load for every entry point; the
# study carried a temporary copy-side staging workaround. See
# docs/contributors/e13.md.)
cp -R frontends/blood "$work/frontend"
cp -R frontends/blood/examples/budget "$work/source"
(cd "$work/frontend" && blood --all-errors build --dev capture_cli.main -o "$work/capture" >/dev/null)
digest=$(shasum -a 256 "$compiler" | cut -d' ' -f1)
"$work/capture" "$compiler" "$clang" "$store" "$work/source" budget minimal "$work/bir" "$digest" "(u32,u32) to u64" > "$out/bir-capture.log"
# keep the capture record in the evidence directory; the capture itself runs
# in the scratch directory so reruns over the same output stay clean
mkdir -p "$out/bir"
cp "$work/bir/consume.bir" "$work/bir/capture.json" "$out/bir/"

"$compiler" --vialcheck-bir-debit "$work/bir/consume.bir" consume > "$out/debit.json"
"$compiler" --vialcheck-bir-layout "$out/bir/consume.bir" consume > "$out/layout.json"

# The operation answers outside the generator domain: observe both excluded
# pairs so the study can show behavior alone does not recover the domain.
probe_a=$("$compiler" --vialcheck-bir "$work/bir/consume.bir" consume 11 3)
probe_b=$("$compiler" --vialcheck-bir "$work/bir/consume.bir" consume 10 11)

python3 - "$out" "$compiler" "$probe_a" "$probe_b" <<'PY'
import hashlib, json, sys
from pathlib import Path
out, compiler, probe_a, probe_b = Path(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
debit = json.loads((out / "debit.json").read_text())
layout = json.loads((out / "layout.json").read_text())
capture = json.loads((out / "bir/capture.json").read_text())
version = "unknown"
import subprocess
version = subprocess.run([compiler, "--version"], capture_output=True, text=True).stdout.strip()
metadata = {
    "compiler_version": version,
    "compiler_sha256": capture["compiler_sha256"],
    "target": layout.get("target", "wasm32-unknown-unknown"),
    "layout_export": layout["export_name"],
    "layout_result_scalar": layout["result_scalar"],
    "probe_observations": [
        {"available": 11, "cost": 3, "value": int(probe_a)},
        {"available": 10, "cost": 11, "value": int(probe_b)},
    ],
}
(out / "metadata.json").write_text(json.dumps(metadata))
bir = {
    "debit_export": debit["export_name"],
    "debit_left_slot": debit["left_slot"],
    "debit_right_slot": debit["right_slot"],
    "layout_parameters": [
        {"ordinal": p["ordinal"], "slot": p["slot"], "scalar": p["scalar"]}
        for p in layout["parameters"]
    ],
}
(out / "bir.json").write_text(json.dumps(bir))
PY

# --- stage 3: the study extractor ------------------------------------------
mkdir -p "$work/e13"
cp experiments/e13/extract.blood experiments/e13/package.blood "$work/e13/"
(cd "$work/e13" && blood --all-errors build --dev e13_extract.main -o "$work/e13-extract" >/dev/null)
"$work/e13-extract" --report "$out/report.json" --metadata "$out/metadata.json" \
    --bir "$out/bir.json" --assisted tests/fixtures/e13/assisted-proposal.json \
    --out "$out/e13-report.json" > "$out/extract.log"

# --- negative controls ------------------------------------------------------
python3 - "$out" "$root" <<'PY'
import json, sys
from pathlib import Path
out, root = Path(sys.argv[1]), Path(sys.argv[2])
assisted = json.loads((root / "tests/fixtures/e13/assisted-proposal.json").read_text())
# nc1: a widened available bound accepts the excluded pair (11,3)
widened = json.loads(json.dumps(assisted))
widened["available_max"] = 11
(out / "nc1-widened-available.json").write_text(json.dumps(widened))
# nc2: a loosened cost rule accepts the excluded pair (10,11)
loosened = json.loads(json.dumps(assisted))
loosened["cost_rule"] = "cost <= available + 1"
(out / "nc2-loosened-cost-rule.json").write_text(json.dumps(loosened))
# nc3: a proposal whose every premise rests on agent inference
inferred = json.loads(json.dumps(assisted))
for premise in inferred["premises"]:
    premise["grounded_in"] = "agent inference from artifact behavior"
(out / "nc3-all-inferred.json").write_text(json.dumps(inferred))
# nc6 (positive): a genuine artifact citation with a DECLARED grounding
# category "bir" but rationale wording that contains none of the legacy
# keywords — the declared category must keep it supported (not flagged).
declared = json.loads(json.dumps(assisted))
for premise in declared["premises"]:
    premise["grounding"] = "bir"
    premise["grounded_in"] = "the checked subtraction operand slots"
(out / "nc6-declared-bir.json").write_text(json.dumps(declared))
# nc7 (negative): a premise that DECLARES the inference category while its
# rationale mentions an artifact ("BIR") — the declared inference category
# must win over the artifact mention and the premise must stay flagged.
inference_artifact = json.loads(json.dumps(assisted))
for premise in inference_artifact["premises"]:
    premise["grounding"] = "inference"
    premise["grounded_in"] = "the BIR underflow trap suggests the bound"
(out / "nc7-inference-mentions-bir.json").write_text(json.dumps(inference_artifact))
# nc8 (legacy fallback): no declared category, rationale both mentions BIR
# and declares agent inference — the fallback must flag it (inference first).
legacy = json.loads(json.dumps(assisted))
for premise in legacy["premises"]:
    premise["grounded_in"] = "agent inference: the BIR trap bounds cost"
(out / "nc8-legacy-inference-bir.json").write_text(json.dumps(legacy))
# nc4: malformed assisted input
(out / "nc4-malformed.json").write_text("{not json")
PY
status=0
"$work/e13-extract" --report "$out/report.json" --metadata "$out/metadata.json" \
    --bir "$out/bir.json" --assisted "$out/nc1-widened-available.json" \
    --out "$out/nc1-report.json" > /dev/null || status=$?
nc1_rc=$status
status=0
"$work/e13-extract" --report "$out/report.json" --metadata "$out/metadata.json" \
    --bir "$out/bir.json" --assisted "$out/nc2-loosened-cost-rule.json" \
    --out "$out/nc2-report.json" > /dev/null || status=$?
nc2_rc=$status
status=0
"$work/e13-extract" --report "$out/report.json" --metadata "$out/metadata.json" \
    --bir "$out/bir.json" --assisted "$out/nc3-all-inferred.json" \
    --out "$out/nc3-report.json" > /dev/null || status=$?
nc3_rc=$status
status=0
"$work/e13-extract" --report "$out/report.json" --metadata "$out/metadata.json" \
    --bir "$out/bir.json" --assisted "$out/nc4-malformed.json" \
    --out "$out/nc4-report.json" > /dev/null 2>"$out/nc4-err.txt" || status=$?
nc4_rc=$status
status=0
"$work/e13-extract" --report "$out/report.json" --metadata "$out/metadata.json" \
    --bir "$out/bir.json" > /dev/null 2>/dev/null || status=$?
nc5_rc=$status
status=0
"$work/e13-extract" --report "$out/report.json" --metadata "$out/metadata.json" \
    --bir "$out/bir.json" --assisted "$out/nc6-declared-bir.json" \
    --out "$out/nc6-report.json" > /dev/null || status=$?
nc6_rc=$status
status=0
"$work/e13-extract" --report "$out/report.json" --metadata "$out/metadata.json" \
    --bir "$out/bir.json" --assisted "$out/nc7-inference-mentions-bir.json" \
    --out "$out/nc7-report.json" > /dev/null || status=$?
nc7_rc=$status
status=0
"$work/e13-extract" --report "$out/report.json" --metadata "$out/metadata.json" \
    --bir "$out/bir.json" --assisted "$out/nc8-legacy-inference-bir.json" \
    --out "$out/nc8-report.json" > /dev/null || status=$?
nc8_rc=$status

# --- assertions --------------------------------------------------------------
python3 - "$out" <<'PY'
import json, sys
from pathlib import Path
out = Path(sys.argv[1])

report = json.loads((out / "e13-report.json").read_text())
assert report["version"] == 1 and report["study"] == "e13-property-extraction", report["version"]
assert report["generator_domain"] == {"available_max": 10, "cost_rule": "cost <= available"}

# The two excluded pairs: outside the generator domain, but observed answered.
pairs = {(p["available"], p["cost"]): p for p in report["probe_pairs"]}
assert (11, 3) in pairs and (10, 11) in pairs, pairs
for key, pair in pairs.items():
    assert pair["inside_generator_domain"] is False, pair
    assert pair["observed_operation_value"] is not None, pair

def by_origin(rows, origin):
    return next(row for row in rows if row["origin"] == origin)

# Deterministic candidates (2.5-16, 2.5-17, 2.5-18).
source = by_origin(report["deterministic_candidates"], "source")
assert source["domain_stated"] is True and source["available_max"] == 10
assert source["widened"] is False and source["provisional"] is True
assert all(p["mismatch"] is False for p in source["probes"]), source["probes"]
assert all(p["accepted_by_candidate"] is False for p in source["probes"]), source["probes"]
assert source["premises"] and all(p["test_ref"] for p in source["premises"])

metadata = by_origin(report["deterministic_candidates"], "metadata")
assert metadata["domain_stated"] is False, metadata
assert metadata["available_max"] is None and metadata["cost_rule"] is None
assert any("missing metadata" in u for u in metadata["unknowns"]), metadata["unknowns"]
assert all(p["accepted_by_candidate"] is None for p in metadata["probes"]), metadata["probes"]

bir = by_origin(report["deterministic_candidates"], "bir")
assert bir["domain_stated"] is False, bir
assert any("missing metadata" in u for u in bir["unknowns"]), bir["unknowns"]
assert any("cannot be inferred" in u for u in bir["unknowns"]), bir["unknowns"]
assert all(p["accepted_by_candidate"] is None for p in bir["probes"]), bir["probes"]

# Every candidate stays provisional (2.5-18) and traces premises to tests.
for row in report["deterministic_candidates"] + [report["assisted"]]:
    assert row["provisional"] is True, row["origin"]
    assert all(p["test_ref"] for p in row["premises"]), row["origin"]

# The assisted proposal is kept separate with its observed limits.
assisted = report["assisted"]
assert assisted["deterministic"] is False and assisted["origin"] == "assisted"
assert assisted["domain_stated"] is True and assisted["available_max"] == 10
assert assisted["widened"] is False, assisted
assert assisted["unsupported_dependent_bound"] is True, assisted
assert report["assisted_observed_limits"], report["assisted_observed_limits"]
assert any("flagged" in f for f in report["findings"]), report["findings"]
comparison = {row["origin"]: row for row in report["comparison"]}
assert set(comparison) == {"source", "metadata", "bir", "assisted"}, comparison
assert comparison["assisted"]["deterministic"] is False
assert comparison["source"]["probe_mismatches"] == 0, comparison["source"]
assert comparison["assisted"]["ungrounded_premises"] >= 1, comparison["assisted"]

# Negative controls: widened domains are exposed by the excluded pairs.
assert (nc1_r := json.loads((out / "nc1-report.json").read_text()))
assert nc1_r["assisted"]["widened"] is True, nc1_r["assisted"]
mismatches = [p for p in nc1_r["assisted"]["probes"] if p["mismatch"]]
assert any((p["available"], p["cost"]) == (11, 3) for p in mismatches), mismatches
assert (nc2_r := json.loads((out / "nc2-report.json").read_text()))
assert nc2_r["assisted"]["widened"] is True, nc2_r["assisted"]
mismatches = [p for p in nc2_r["assisted"]["probes"] if p["mismatch"]]
assert any((p["available"], p["cost"]) == (10, 11) for p in mismatches), mismatches
assert (nc3_r := json.loads((out / "nc3-report.json").read_text()))
assert nc3_r["assisted"]["unsupported_dependent_bound"] is True, nc3_r["assisted"]
assert nc3_r["assisted"]["widened"] is False, nc3_r["assisted"]

# Grounding-category controls: the declared category governs classification.
assert (nc6_r := json.loads((out / "nc6-report.json").read_text()))
assert nc6_r["assisted"]["unsupported_dependent_bound"] is False, nc6_r["assisted"]
comparison6 = {row["origin"]: row for row in nc6_r["comparison"]}
assert comparison6["assisted"]["ungrounded_premises"] == 0, comparison6["assisted"]
assert (nc7_r := json.loads((out / "nc7-report.json").read_text()))
assert nc7_r["assisted"]["unsupported_dependent_bound"] is True, nc7_r["assisted"]
comparison7 = {row["origin"]: row for row in nc7_r["comparison"]}
assert comparison7["assisted"]["ungrounded_premises"] >= 1, comparison7["assisted"]
assert (nc8_r := json.loads((out / "nc8-report.json").read_text()))
assert nc8_r["assisted"]["unsupported_dependent_bound"] is True, nc8_r["assisted"]
comparison8 = {row["origin"]: row for row in nc8_r["comparison"]}
assert comparison8["assisted"]["ungrounded_premises"] >= 1, comparison8["assisted"]

print("E13 STUDY VERIFIED")
PY

# The detection runs succeed; the malformed and usage controls are runtime errors.
test "$nc1_rc" -eq 0 || { echo "widened-available control run failed: $nc1_rc" >&2; exit 1; }
test "$nc2_rc" -eq 0 || { echo "loosened-cost control run failed: $nc2_rc" >&2; exit 1; }
test "$nc3_rc" -eq 0 || { echo "all-inferred control run failed: $nc3_rc" >&2; exit 1; }
test "$nc4_rc" -eq 2 || { echo "malformed assisted input returned $nc4_rc" >&2; exit 1; }
test "$nc5_rc" -eq 2 || { echo "missing option returned $nc5_rc" >&2; exit 1; }
test "$nc6_rc" -eq 0 || { echo "declared-bir control run failed: $nc6_rc" >&2; exit 1; }
test "$nc7_rc" -eq 0 || { echo "inference-mentions-bir control run failed: $nc7_rc" >&2; exit 1; }
test "$nc8_rc" -eq 0 || { echo "legacy-inference-bir control run failed: $nc8_rc" >&2; exit 1; }

echo "E13 PROPERTY EXTRACTION VERIFIED"
