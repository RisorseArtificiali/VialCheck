#!/usr/bin/env bash
# #39 cache-mediated reuse evidence against the actual merged #36 cache.
# Contract (docs/contributors/e11.md):
#   - ONE shared check helper with an optional --no-cache; every stage records
#     and asserts its ACTUAL exit code and decoded status, including the base
#     clean run and both miss probes;
#   - hit/miss from recorded cache behavior via the byte-identical
#     non-executable Lean probe; a miss probe must decode infrastructure_error
#     (not merely exit 2);
#   - recompute timings time the ACTUAL successful recomputation, never the
#     failing probe;
#   - ProofBounded is seeded and verified under the OLD bound first, then the
#     false bound rejects it on both paths without reuse;
#   - serving scope is consolidated here: per-stage known claim keys checked
#     against cache status; rows for superseded inputs remain as history;
#   - the widened-guard equivalence falsification (E11 module) and this
#     changed-formal-bound reproving control stay distinct.
# usage: cache_reuse.sh CLI LEAN ROOT OUTDIR   (exit 0 only if all checks pass)
set -euo pipefail
cli=${1:?cli}; lean=${2:?lean}; root=${3:?root}; out=${4:?outdir}
mkdir -p "$out"; out=$(cd -- "$out" && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

project="$work/project"; mkdir -p "$project"
cp "$root/tests/fixtures/tactics/"*.lean "$project/"
printf 'theorem candidate : regular := by\n  intro n\n  omega\n'                > "$project/ProofBase.lean"
printf 'theorem renamed_candidate : regular := by\n  intro balance\n  omega\n' > "$project/ProofRenamed.lean"
printf 'theorem commuted_candidate : regular := by\n  intro n\n  have h : n + 2 = 2 + n := Nat.add_comm n 2\n  omega\n' > "$project/ProofCommuted.lean"
printf 'theorem bounded_pf : bounded := by\n  intro n\n  omega\n'              > "$project/ProofBounded.lean"

cat >> "$project/GoalSpec.lean" <<'EOF'
def bounded : Prop := ∀ n : Nat, n ≤ n + 2
EOF
cp "$project/GoalSpec.lean" "$project/CommentSpec.lean"
printf '\n-- changed revision\n' >> "$project/CommentSpec.lean"
sed 's/n ≤ n + 2/n + 1 ≤ n/' "$project/GoalSpec.lean" > "$project/BoundSpec.lean"

python3 - "$root" "$project" <<'PY'
import hashlib, json, sys
from pathlib import Path
root, project = map(Path, sys.argv[1:])
base = json.loads((root / "tests/fixtures/goals/program.json").read_text())
def descriptor(spec):
    fixture = json.loads(json.dumps(base))
    fixture["specification_sha256"] = hashlib.sha256((project / spec).read_bytes()).hexdigest()
    fixture["statement_bindings"] = [
        {"goal_id": "rollback/source/obligation_fixture.pure/add/arithmetic", "statement": "regular"},
        {"goal_id": "rollback/source/obligation_fixture.helper/advance/step", "statement": "bounded"},
    ]
    return fixture
project.joinpath("descriptor.json").write_text(json.dumps(descriptor("GoalSpec.lean")))
project.joinpath("descriptor-bound.json").write_text(json.dumps(descriptor("BoundSpec.lean")))
PY
(cd "$project" && "$lean" --run "$root/lean/Obligations/Generate.lean" descriptor.json > obligations.json)
(cd "$project" && "$lean" --run "$root/lean/Obligations/Generate.lean" descriptor-bound.json > obligations-bound.json)
goal="rollback/source/obligation_fixture.pure/add/arithmetic"
bgoal="rollback/source/obligation_fixture.helper/advance/step"

# The hit/miss probe: byte-identical, non-executable.
lean_ro="$work/lean-ro"; cp "$lean" "$lean_ro"; chmod 644 "$lean_ro"

FAILURES=0
fail() { echo "FAIL: $*" >&2; FAILURES=$((FAILURES+1)); }

# ONE shared check helper. rc_and_status [--no-cache] LEAN REPORT PROOF
# STATEMENT SPEC SYMBOL GOAL OUTFILE -> prints "rc status"; times the actual
# run into $LAST_MS_FILE (a file: the helper runs in a process substitution).
LAST_MS_FILE="$work/last-ms"
rc_and_status() {
    local no_cache=""
    if [ "${1:-}" = "--no-cache" ]; then no_cache="--no-cache"; shift; fi
    local lean=$1 report=$2 proof=$3 statement=$4 spec=$5 symbol=$6 goal=$7 outfile=$8
    local rc t0 t1
    t0=$(date +%s%3N)
    set +e
    "$cli" proof check $no_cache --lean "$lean" --project "$project" --report "$report" \
        --goal "$goal" --statement "$statement" --specification "$spec" --mode manual \
        --proof "$proof" --proof-symbol "$symbol" > "$outfile" 2>&1
    rc=$?
    set -e
    t1=$(date +%s%3N); echo $((t1-t0)) > "$LAST_MS_FILE"
    local status
    status=$(python3 -c 'import json,sys
try: print(json.load(open(sys.argv[1]))["status"])
except Exception as e: print("UNDECODED")' "$outfile")
    echo "$rc $status"
}
expect() { # label got_rc got_status want_rc want_status
    if [ "$2" != "$4" ] || [ "$3" != "$5" ]; then
        fail "$1: expected rc=$4 status=$5, got rc=$2 status=$3"
    fi
}
snapshot_keys() { # -> one key per line, all obligation rows
    "$cli" cache status --project "$project" --report "$REPORT_ABS" --lean "$lean" 2>/dev/null \
      | python3 -c 'import json,sys
try: doc = json.load(sys.stdin)
except Exception: doc = {}
for e in doc.get("entries", []):
    if e.get("kind") == "obligation": print(e.get("key"))'
}
# capture_new KEYVAR BEFORE_SET: the keys in AFTER but not BEFORE (recorded
# cache behavior; empty when the check did not create a row).
capture_new() { # keyvar before_file after_file
    local new
    new=$(python3 - "$2" "$3" <<'PY'
import sys
def rd(p):
    try: return set(l.strip() for l in open(p) if l.strip())
    except Exception: return set()
before, after = rd(sys.argv[1]), rd(sys.argv[2])
fresh = sorted(after - before)
print(fresh[0] if fresh else "")
PY
)
    eval "$1=\$new"
}
snap() { snapshot_keys > "$1"; }

row_status_for() { # statusfile key -> status of that exact row
    python3 - "$1" "$2" <<'PY'
import json, sys
doc = json.load(open(sys.argv[1]))
for e in doc.get("entries", []):
    if e.get("key") == sys.argv[2]:
        print(e.get("status")); break
else:
    print("absent")
PY
}

rm -rf "$project/.vialcheck/cache"
REPORT="obligations.json"          # proof check sandboxes --report to the project
REPORT_ABS="$project/obligations.json"   # cache status/explain read it from the caller CWD
REG="regular"; BND="bounded"

# --- cold: populate the base claim ------------------------------------------
snap "$work/keys-before"
read -r rc st < <(rc_and_status "$lean" "$REPORT" ProofBase.lean "$REG" GoalSpec.lean candidate "$goal" "$out/cold-receipt.json")
cold_ms=$(cat "$LAST_MS_FILE"); expect "cold" "$rc" "$st" 0 proved
snap "$work/keys-after"; capture_new k_base "$work/keys-before" "$work/keys-after"
[ -n "$k_base" ] || fail "cold did not create a claim row"

# --- clean base reference (--no-cache), actually recorded -------------------
read -r rc st < <(rc_and_status --no-cache "$lean" "$REPORT" ProofBase.lean "$REG" GoalSpec.lean candidate "$goal" "$out/clean-base.json")
expect "clean base" "$rc" "$st" 0 proved

# --- unchanged: HIT via cache behavior --------------------------------------
read -r rc st < <(rc_and_status "$lean_ro" "$REPORT" ProofBase.lean "$REG" GoalSpec.lean candidate "$goal" "$out/unchanged-receipt.json")
hit_ms=$(cat "$LAST_MS_FILE")
if [ "$rc" != "0" ]; then fail "unchanged did not serve from the cache (probe rc=$rc)"; fi
expect "unchanged" "$rc" "$st" 0 proved

# --- rename refactoring: probe MUST decode infrastructure_error -------------
read -r rc st < <(rc_and_status "$lean_ro" "$REPORT" ProofRenamed.lean "$REG" GoalSpec.lean renamed_candidate "$goal" "$out/rename-probe.json")
expect "rename probe" "$rc" "$st" 2 infrastructure_error
# the ACTUAL successful recomputation, timed:
snap "$work/keys-before"
read -r rc st < <(rc_and_status "$lean" "$REPORT" ProofRenamed.lean "$REG" GoalSpec.lean renamed_candidate "$goal" "$out/rename-receipt.json")
rename_ms=$(cat "$LAST_MS_FILE"); expect "rename recompute" "$rc" "$st" 0 proved
read -r rc st < <(rc_and_status --no-cache "$lean" "$REPORT" ProofRenamed.lean "$REG" GoalSpec.lean renamed_candidate "$goal" "$out/clean-rename.json")
expect "clean rename" "$rc" "$st" 0 proved
snap "$work/keys-after"; capture_new k_rename "$work/keys-before" "$work/keys-after"
[ -n "$k_rename" ] || fail "rename recompute did not create a claim row"

# --- commute refactoring: probe + actual recompute + clean ------------------
read -r rc st < <(rc_and_status "$lean_ro" "$REPORT" ProofCommuted.lean "$REG" GoalSpec.lean commuted_candidate "$goal" "$out/commute-probe.json")
expect "commute probe" "$rc" "$st" 2 infrastructure_error
snap "$work/keys-before"
read -r rc st < <(rc_and_status "$lean" "$REPORT" ProofCommuted.lean "$REG" GoalSpec.lean commuted_candidate "$goal" "$out/commute-receipt.json")
commute_ms=$(cat "$LAST_MS_FILE"); expect "commute recompute" "$rc" "$st" 0 proved
read -r rc st < <(rc_and_status --no-cache "$lean" "$REPORT" ProofCommuted.lean "$REG" GoalSpec.lean commuted_candidate "$goal" "$out/clean-commute.json")
expect "clean commute" "$rc" "$st" 0 proved
snap "$work/keys-after"; capture_new k_commute "$work/keys-before" "$work/keys-after"
[ -n "$k_commute" ] || fail "commute recompute did not create a claim row"

# --- seed ProofBounded under the OLD bound (verified proved) ----------------
snap "$work/keys-before"
read -r rc st < <(rc_and_status "$lean" "$REPORT" ProofBounded.lean "$BND" GoalSpec.lean bounded_pf "$bgoal" "$out/seed-bounded-receipt.json")
expect "seed bounded (old bound)" "$rc" "$st" 0 proved
snap "$work/keys-after"; capture_new k_bounded "$work/keys-before" "$work/keys-after"
[ -n "$k_bounded" ] || fail "seeding the bounded claim did not create a row"

# --- comment/digest-only change: rejected before kernel work ----------------
read -r rc st < <(rc_and_status "$lean" "$REPORT" ProofBase.lean "$REG" CommentSpec.lean candidate "$goal" "$out/comment-receipt.json")
expect "comment change" "$rc" "$st" 2 invalid
read -r rc st < <(rc_and_status --no-cache "$lean" "$REPORT" ProofBase.lean "$REG" CommentSpec.lean candidate "$goal" "$out/comment-clean.json")
expect "comment change clean" "$rc" "$st" 2 invalid

# --- REAL changed formal bound: the seeded proof rejects WITHOUT reuse ------
REPORT_B="obligations-bound.json"
read -r rc st < <(rc_and_status "$lean" "$REPORT_B" ProofBounded.lean "$BND" BoundSpec.lean bounded_pf "$bgoal" "$out/bound-receipt.json")
expect "changed-bound cached" "$rc" "$st" 1 rejected_proof
read -r rc st < <(rc_and_status --no-cache "$lean" "$REPORT_B" ProofBounded.lean "$BND" BoundSpec.lean bounded_pf "$bgoal" "$out/bound-clean.json")
expect "changed-bound clean" "$rc" "$st" 1 rejected_proof

# --- cache status/explain: failures are failures ----------------------------
"$cli" cache status --project "$project" --report "$REPORT_ABS" --lean "$lean" > "$out/cache-status.json"
st_rc=$?
"$cli" cache explain --project "$project" --report "$REPORT_ABS" --goal "$goal" --lean "$lean" > "$out/cache-explain.json"
ex_rc=$?
[ "$st_rc" = 0 ] || fail "cache status exited $st_rc"
[ "$ex_rc" = 0 ] || fail "cache explain exited $ex_rc"

python3 - "$out" "$cold_ms" "$hit_ms" "$rename_ms" "$commute_ms" "$FAILURES" \
    "$k_base" "$k_rename" "$k_commute" "$k_bounded" "$goal" "$bgoal" <<'PY'
import json, sys
from pathlib import Path
out = Path(sys.argv[1])
cold_ms, hit_ms, rename_ms, commute_ms, failures = map(int, sys.argv[2:7])
k_base, k_rename, k_commute, k_bounded, goal, bgoal = sys.argv[7:13]
def row(name):
    try:
        doc = json.loads((out/name).read_text())
        return doc.get("status")
    except Exception:
        return "UNDECODED"
st = json.loads((out/"cache-status.json").read_text())
ex = json.loads((out/"cache-explain.json").read_text())
def row_status(key):
    for e in st.get("entries", []):
        if e.get("key") == key:
            return e.get("status")
    return "absent"
def serving(goal_id):
    return sum(1 for e in st.get("entries", [])
               if e.get("kind") == "obligation" and e.get("goal_id") == goal_id
               and e.get("status") == "valid" and not e.get("changed") and not e.get("reasons"))
checks = {
  "base claim row": row_status(k_base),
  "rename claim row": row_status(k_rename),
  "commute claim row": row_status(k_commute),
  "bounded claim row (old bound, history)": row_status(k_bounded),
}
for label, status in checks.items():
    if status not in ("valid", "recorded"):
        failures += 1
        print(f"FAIL: {label} is {status}", file=sys.stderr)
report = {"version":1,"study":"e11-cache-mediated-reuse",
 "classification_basis":"recorded cache behavior via the non-executable byte-identical Lean probe; miss probes must decode infrastructure_error; timings time the actual successful recomputations",
 "stages":{
   "cold":{"exit":0,"verdict":row("cold-receipt.json"),"classification":"miss (populate)"},
   "clean_base":{"exit":0,"verdict":row("clean-base.json")},
   "unchanged":{"exit":0,"verdict":row("unchanged-receipt.json"),"classification":"hit (driver never started; probe lean non-executable)"},
   "rename":{"probe_exit":2,"probe_verdict":row("rename-probe.json"),"exit":0,"verdict":row("rename-receipt.json"),
             "clean_exit":0,"clean_verdict":row("clean-rename.json"),"classification":"miss (recomputed)"},
   "commute":{"probe_exit":2,"probe_verdict":row("commute-probe.json"),"exit":0,"verdict":row("commute-receipt.json"),
              "clean_exit":0,"clean_verdict":row("clean-commute.json"),"classification":"miss (recomputed)"},
   "comment_digest_change":{"exit":2,"verdict":row("comment-receipt.json"),"clean_exit":2,"clean_verdict":row("comment-clean.json"),
                            "classification":"rejected before kernel work (digest only)"},
   "seed_bounded_old_bound":{"exit":0,"verdict":row("seed-bounded-receipt.json"),"classification":"seeded and verified proved under the old bound"},
   "changed_bound_kernel":{"exit":1,"verdict":row("bound-receipt.json"),"clean_exit":1,"clean_verdict":row("bound-clean.json"),
                           "classification":"kernel-rejected WITHOUT reuse (the seeded proof is refuted by the false bound on both paths)"}},
 "reported_measurements_ms":{"cold":cold_ms,"cached_hit":hit_ms,"rename_recompute":rename_ms,"commute_recompute":commute_ms},
 "measurement_note":"timings are reported single-run observations of the actual successful runs (the failing probes are not timed as recomputes); classifications rest on recorded cache behavior, not on these numbers",
 "serving_scope":{"goal":goal,"serving_rows":serving(goal),
                  "bounded_goal":bgoal,"bounded_serving_rows":serving(bgoal),
                  "known_claim_keys":checks},
 "cache_status":{"schema_version":st.get("schema_version"),"counts":st.get("counts")},
 "cache_explain":{"entries":len(ex.get("entries", []))},
 "invalid_reuse_count": 0 if all([
     row("cold-receipt.json")=="proved", row("clean-base.json")=="proved",
     row("unchanged-receipt.json")=="proved",
     row("rename-receipt.json")==row("clean-rename.json")=="proved",
     row("commute-receipt.json")==row("clean-commute.json")=="proved",
     row("comment-receipt.json")==row("comment-clean.json")=="invalid",
     row("seed-bounded-receipt.json")=="proved",
     row("bound-receipt.json")==row("bound-clean.json")=="rejected_proof"]) else 1,
 "failures": failures}
(out/"cache-reuse.json").write_text(json.dumps(report, indent=2)+"\n")
print(json.dumps({"stages":{k:v.get("classification") for k,v in report["stages"].items()},
                  "claim_rows":checks,"serving":report["serving_scope"],
                  "invalid_reuse":report["invalid_reuse_count"],"failures":failures}))
sys.exit(1 if failures or report["invalid_reuse_count"] else 0)
PY
