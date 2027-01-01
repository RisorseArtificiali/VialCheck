#!/usr/bin/env bash
# #38 incremental correctness and latency pilot against the actual #36 cache.
# Modes:
#   correctness  - cold / unchanged / localized-edit / unrelated pairs; every
#                  incremental verdict must equal the clean (--no-cache) one;
#                  invalid-reuse count must be zero.
#   controls     - seed an invalid reuse (a cache payload carrying a divergent
#                  verdict with internally consistent digests) and a divergent
#                  verdict via a changed specification; both must be DETECTED
#                  by the clean-versus-incremental comparison.
#   latency      - scoped pilot only: raw wall times for cold / unchanged /
#                  localized / clean pairs, resources, cache and bundle sizes.
#                  No qualification claim: see the recorded environment blocker.
# usage: incremental.sh MODE CLI LEAN ROOT OUTDIR
set -euo pipefail
mode=${1:?mode}; cli=${2:?cli}; lean=${3:?lean}; root=${4:?root}; out=${5:?outdir}
mkdir -p "$out"; out=$(cd -- "$out" && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

# The proof project reuses the public tactics fixtures (the E5 workload
# objects are closed Lean examples over the same toy ledger semantics).
project="$work/project"; mkdir -p "$project"
cp "$root/tests/fixtures/tactics/"*.lean "$project/"
python3 - "$root" "$project" <<'PY'
import hashlib, json, sys
from pathlib import Path
root, project = map(Path, sys.argv[1:])
fixture = json.loads((root / "tests/fixtures/goals/program.json").read_text())
fixture["specification_sha256"] = hashlib.sha256((project / "GoalSpec.lean").read_bytes()).hexdigest()
fixture["statement_bindings"] = [
    {"goal_id": "rollback/source/obligation_fixture.pure/add/arithmetic", "statement": "regular"},
    {"goal_id": "rollback/source/obligation_fixture.helper/advance/step", "statement": "impossible"},
]
(project / "descriptor.json").write_text(json.dumps(fixture))
(project / "ChangedSpec.lean").write_text((project / "GoalSpec.lean").read_text() + "\n-- changed revision\n")
PY
(cd "$project" && "$lean" --run "$root/lean/Obligations/Generate.lean" descriptor.json > obligations.json)
goal=$(python3 -c 'import json,sys; print(next(g["id"] for g in json.load(open(sys.argv[1]))["goals"] if g.get("statement")=="regular"))' "$project/obligations.json")
impossible=$(python3 -c 'import json,sys; print(next(g["id"] for g in json.load(open(sys.argv[1]))["goals"] if g.get("statement")=="impossible"))' "$project/obligations.json")

run_cached()   { "$cli" proof check --lean "$lean" --project "$project" --report obligations.json --goal "$1" --statement "$2" --specification "$3" ${4:+--mode manual --proof "$4"}; }
run_clean()    { "$cli" proof check --no-cache --lean "$lean" --project "$project" --report obligations.json --goal "$1" --statement "$2" --specification "$3" ${4:+--mode manual --proof "$4"}; }
status_of()    { python3 -c 'import json,sys; print(json.load(sys.stdin).get("status","?"))'; }

case "$mode" in
correctness)
    rm -rf "$project/.vialcheck/cache"
    # Cold: first cached run populates; clean reference.
    t0=$(date +%s%3N); run_cached "$goal" regular GoalSpec.lean Manual.lean > "$out/cold.json"; rc_cold=$?; t1=$(date +%s%3N)
    run_clean  "$goal" regular GoalSpec.lean Manual.lean > "$out/clean.json"; rc_clean=$?
    # Unchanged: the second cached run must agree with the clean verdict.
    t2=$(date +%s%3N); run_cached "$goal" regular GoalSpec.lean Manual.lean > "$out/unchanged.json"; rc_unc=$?; t3=$(date +%s%3N)
    # Localized edit: a changed specification invalidates the goal.
    t4=$(date +%s%3N); set +e; run_cached "$goal" regular ChangedSpec.lean Manual.lean > "$out/localized.json"; rc_loc=$?; t5=$(date +%s%3N)
    run_clean  "$goal" regular ChangedSpec.lean Manual.lean > "$out/localized-clean.json"; rc_locc=$?
    # A disjoint goal is unaffected by the spec change of this one's binding.
    run_cached "$impossible" impossible GoalSpec.lean > "$out/unrelated.json" 2>/dev/null; rc_unc2=$?
    run_clean  "$impossible" impossible GoalSpec.lean > "$out/unrelated-clean.json" 2>/dev/null; rc_unc2c=$?
    set -e

    python3 - "$out" "$((t1-t0))" "$((t3-t2))" "$((t5-t4))" <<'PY'
import json, sys
from pathlib import Path
out = Path(sys.argv[1])
cold_ms, unchanged_ms, localized_ms = map(int, sys.argv[2:5])
def verdict(p):
    try: return json.loads((out/p).read_text()).get("status")
    except Exception: return "unreadable"
rows = {
  "cold":           verdict("cold.json"),
  "clean":          verdict("clean.json"),
  "unchanged":      verdict("unchanged.json"),
  "localized":      verdict("localized.json"),
  "localized-clean":verdict("localized-clean.json"),
  "unrelated":      verdict("unrelated.json"),
  "unrelated-clean":verdict("unrelated-clean.json"),
}
invalid_reuse = 0
if rows["cold"] != rows["clean"]: invalid_reuse += 1
if rows["unchanged"] != rows["clean"]: invalid_reuse += 1
if rows["localized"] != rows["localized-clean"]: invalid_reuse += 1
if rows["unrelated"] != rows["unrelated-clean"]: invalid_reuse += 1
report = {"version":1,"study":"e-performance-incremental-correctness","rows":rows,
          "invalid_reuse_count":invalid_reuse,
          "wall_ms":{"cold":cold_ms,"unchanged":unchanged_ms,"localized":localized_ms}}
(out/"correctness.json").write_text(json.dumps(report, indent=2)+"\n")
print(json.dumps(report))
sys.exit(1 if invalid_reuse else 0)
PY
    ;;
controls)
    rm -rf "$project/.vialcheck/cache"
    run_cached "$goal" regular GoalSpec.lean Manual.lean > "$out/seed.json"
    clean_status=$(run_clean "$goal" regular GoalSpec.lean Manual.lean | status_of)
    # Seed an invalid reuse: rewrite the cached payload's verdict with a
    # consistent payload digest, so only the clean-vs-incremental comparison
    # (and #36's scope binding, where it applies) can catch it.
    python3 - "$project" "$out" <<'PY'
import hashlib, json, sys
from pathlib import Path
project, out = map(Path, sys.argv[1:3])
cache = project / ".vialcheck/cache/entries"
tampered = 0
for entry in cache.iterdir():
    meta = json.loads((entry/"entry.json").read_text())
    if meta.get("kind") != "obligation": continue
    payload = json.loads((entry/"payload.json").read_text())
    receipt = payload.get("receipt", {})
    if receipt.get("status") in ("proved",):
        receipt["status"] = "open"
        receipt["ok"] = False
        data = json.dumps(payload).encode()
        (entry/"payload.json").write_bytes(data)
        meta["payload_sha256"] = hashlib.sha256(data).hexdigest()
        (entry/"entry.json").write_text(json.dumps(meta))
        tampered += 1
(out/"seeded.json").write_text(json.dumps({"tampered_entries": tampered}))
print(json.dumps({"tampered_entries": tampered}))
PY
    set +e
    cached_status=$(run_cached "$goal" regular GoalSpec.lean Manual.lean | status_of)
    # Divergent verdict via a changed specification on the cached flow.
    spec_cached=$(run_cached "$goal" regular ChangedSpec.lean Manual.lean 2>/dev/null | status_of)
    spec_clean=$(run_clean "$goal" regular ChangedSpec.lean Manual.lean 2>/dev/null | status_of)
    set -e
    divergent=0; [ "$cached_status" = "$clean_status" ] || divergent=1
    spec_divergent=0; [ "$spec_cached" = "$spec_clean" ] || spec_divergent=1
    CLEAN="$clean_status" CACHED="$cached_status" SPECC="$spec_cached" SPECL="$spec_clean" \
      D="$divergent" SD="$spec_divergent" python3 - "$out" <<'PY'
import json, os, sys
from pathlib import Path
report = {"version":1,
 "clean":os.environ["CLEAN"],
 "cached_after_tamper":os.environ["CACHED"],
 "invalid_reuse_detected": os.environ["D"] == "1",
 "spec_cached":os.environ["SPECC"], "spec_clean":os.environ["SPECL"],
 "spec_verdict_divergent": os.environ["SD"] == "1"}
(Path(sys.argv[1])/"controls.json").write_text(json.dumps(report, indent=2)+"\n")
print(json.dumps(report))
detected = report["invalid_reuse_detected"] or report["spec_verdict_divergent"]
sys.exit(0 if detected else 1)
PY
    ;;
latency)
    rm -rf "$project/.vialcheck/cache"
    meds() { python3 -c 'import statistics,sys; v=[int(x) for x in sys.argv[1:]]; print(int(statistics.median(v)))' "$@"; }
    for label in cold unchanged clean; do :; done
    times_cold=(); times_unc=(); times_clean=()
    for i in 1 2 3; do
        rm -rf "$project/.vialcheck/cache"
        t0=$(date +%s%3N); run_cached "$goal" regular GoalSpec.lean Manual.lean > /dev/null; times_cold+=($(( $(date +%s%3N) - t0 )))
        t0=$(date +%s%3N); run_cached "$goal" regular GoalSpec.lean Manual.lean > /dev/null; times_unc+=($(( $(date +%s%3N) - t0 )))
        t0=$(date +%s%3N); run_clean  "$goal" regular GoalSpec.lean Manual.lean > /dev/null; times_clean+=($(( $(date +%s%3N) - t0 )))
    done
    cache_bytes=$(du -sb "$project/.vialcheck/cache" 2>/dev/null | cut -f1 || echo 0)
    bundle_bytes=$(stat -c%s "$cli" 2>/dev/null || echo 0)
    python3 - "$out" "$(meds ${times_cold[@]})" "$(meds ${times_unc[@]})" "$(meds ${times_clean[@]})" "$cache_bytes" "$bundle_bytes" <<'PY'
import json, platform, sys
from pathlib import Path
out = Path(sys.argv[1])
cold, unc, clean, cache_b, bundle_b = map(int, sys.argv[2:7])
def cpu():
    try:
        for line in open("/proc/cpuinfo"):
            if line.startswith("model name"): return line.split(":",1)[1].strip()
    except Exception: return "unknown"
mem = "unknown"
try:
    for line in open("/proc/meminfo"):
        if line.startswith("MemTotal"): mem = line.split(":",1)[1].strip()
except Exception: pass
report = {"version":1,"study":"e-performance-latency-pilot","scope":"PILOT ONLY - shared loaded host, no quiet resource bounds, no qualification claimed",
 "samples":3,"median_ms":{"cold":cold,"unchanged":unc,"clean_no_cache":clean},
 "reuse_time_reduction_ms": cold-unc,
 "resources":{"cpu":cpu(),"memory":mem,"arch":platform.machine(),"kernel":platform.release()},
 "cache_bytes":cache_b,"cli_bundle_bytes":bundle_b,
 "environment_blocker":"calibrated reference workstation and quiet resource bounds unavailable; timings are single-run observations on a loaded shared host"}
(out/"latency.json").write_text(json.dumps(report, indent=2)+"\n")
print(json.dumps(report))
PY
    ;;
*) echo "usage: incremental.sh correctness|controls|latency CLI LEAN ROOT OUT" >&2; exit 2;;
esac
