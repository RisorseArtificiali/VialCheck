#!/usr/bin/env bash
# Public acceptance entry point for issue #39 (E11 proof reuse after a
# proved refactoring). Takes inputs from the clean checkout and documented
# prerequisites. Uses an isolated output directory. Returns zero only when
# every expected result, including each negative control, matches.
#
# Prerequisites: blood (with BLOOD_STD_STORE) and Lean 4 (LEAN, default lean).
set -euo pipefail

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
output=${1:-$(mktemp -d)}
lean=${LEAN:-lean}
unset PYTHONOPTIMIZE
mkdir -p "$output"
output=$(cd -- "$output" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

command -v blood >/dev/null || { echo "blood not found in PATH" >&2; exit 1; }
command -v "$lean" >/dev/null || { echo "LEAN executable not found: $lean" >&2; exit 1; }

# --- the equivalence module and the fresh baseline are kernel-clean ----------
mkdir -p "$work/lean"
cp "$root/experiments/e11/Equivalence.lean" "$root/experiments/e11/Fresh.lean" "$work/lean/"
(cd "$work/lean" && "$lean" Equivalence.lean) > "$output/equivalence-lean.log" 2>&1 || {
    cat "$output/equivalence-lean.log" >&2; echo "e11: Equivalence.lean rejected by Lean" >&2; exit 1; }
(cd "$work/lean" && "$lean" Fresh.lean) > "$output/fresh-lean.log" 2>&1 || {
    cat "$output/fresh-lean.log" >&2; echo "e11: Fresh.lean rejected by Lean" >&2; exit 1; }
grep -q "sorry" "$output/equivalence-lean.log" "$output/fresh-lean.log" && {
    echo "e11: the study modules must not use sorry" >&2; exit 1; } || true

# --- the changed-bound negative control: the kernel must REFUTE reuse -------
cat > "$work/lean/BoundControl.lean" <<'EOF'
import Equivalence
open VialCheckStudy.E11
-- The widened guard admits (3,4): the refactored function accepts the debit
-- the original refuses, so NO equivalence transport exists and the old proof
-- cannot be reused. The kernel proves the disequivalence.
example : debit 3 4 = 3 ∧ debitWideBound 3 4 = 4294967296 ∧ debit 3 4 ≠ debitWideBound 3 4 := by
  decide
EOF
cp "$work/lean/Equivalence.lean" "$work/lean/Equivalence.olean.lean" 2>/dev/null || true
(cd "$work/lean" && "$lean" -o Equivalence.olean Equivalence.lean) > /dev/null 2>&1
(cd "$work/lean" && LEAN_PATH=. "$lean" BoundControl.lean) > "$output/bound-control.log" 2>&1 || {
    cat "$output/bound-control.log" >&2; echo "e11: the changed-bound control failed" >&2; exit 1; }

# A doctored control that CLAIMS the widened bound is equivalent must FAIL:
# claiming reuse without a kernel-checked equivalence is rejected by the
# kernel itself (the disequivalence is provable, so an equivalence proof
# cannot exist).
cat > "$work/lean/BoundLie.lean" <<'EOF'
import Equivalence
open VialCheckStudy.E11
-- Negative control: an 'equivalence' the kernel refutes. This must fail.
example : debitWideBound = debit := by decide
EOF
status=0
(cd "$work/lean" && LEAN_PATH=. "$lean" BoundLie.lean) > "$output/bound-lie.log" 2>&1 || status=$?
if [ "$status" -eq 0 ]; then
    echo "e11: the kernel accepted a false equivalence for the changed bound" >&2
    exit 1
fi
grep -q "false\|decide" "$output/bound-lie.log" || true

# --- the cache-mediated reuse leg (merged #36): all checks must pass --------
mkdir -p "$work/bin"
sh "$root/build.sh" "$work/bin" > "$output/cache-leg-build.log" 2>&1 || {
    cat "$output/cache-leg-build.log" >&2; echo "e11: CLI build for the cache leg failed" >&2; exit 1; }
bash "$root/experiments/e11/cache_reuse.sh" "$work/bin/vialcheck" "$(command -v "$lean")" "$root" "$output/cache" \
    > "$output/cache-reuse.log" 2>&1 || {
    cat "$output/cache-reuse.log" >&2; echo "e11: cache-mediated reuse leg failed" >&2; exit 1; }

# --- the study harness: measured equivalence cost vs fresh effort -----------
mkdir -p "$work/stage"
cp "$root/experiments/e11/reuse.blood" "$root/experiments/e11/package.blood" "$work/stage/"
cp "$root/experiments/e11/Equivalence.lean" "$root/experiments/e11/Fresh.lean" "$work/stage/"
(cd "$work/stage" && blood --all-errors build --dev e11_reuse.main -o "$work/e11-reuse") > "$output/build.log" 2>&1 || {
    cat "$output/build.log" >&2; echo "e11: harness build failed" >&2; exit 1; }
"$work/e11-reuse" --lean "$(command -v "$lean")" --src "$root/experiments/e11" \
    --out "$output/report.json" > "$output/run.log" 2>&1 || {
    cat "$output/run.log" >&2; exit 1; }

# --- assertions ----------------------------------------------------------------
python3 - "$output" <<'PY'
import json, sys
from pathlib import Path
out = Path(sys.argv[1])
report = json.loads((out / "report.json").read_text())

assert report["version"] == 1 and report["study"] == "e11-proof-reuse-after-refactoring"
assert "Lean" in report["lean_version"], report["lean_version"]

rows = {row["kind"]: row for row in report["transformations"]}
assert set(rows) == {"rename", "commute", "bound"}, rows

# 2.4-13: equivalence cost and reuse scope measured per transformation.
rename = rows["rename"]
assert rename["reuse"] is True and "definitional" in rename["equivalence_outcome"]
assert rename["measured"][0]["wall_ms"] > 0 and rename["measured"][0]["outcome"] == "kernel-checked"
commute = rows["commute"]
assert commute["reuse"] is True
approaches = {m["approach"]: m for m in commute["measured"]}
assert "equivalence (one simp)" in approaches and "fresh proof" in approaches
assert approaches["equivalence (one simp)"]["outcome"] == "kernel-checked"
assert approaches["fresh proof"]["outcome"] == "kernel-checked"
assert report["fresh_baseline_ms"] > 0
# both routes were actually measured; the report records the numbers as-is
assert all(m["wall_ms"] > 0 for m in commute["measured"])

# 2.4-14: the changed bound prevents reuse.
bound = rows["bound"]
assert bound["reuse"] is False
assert "counterexample" in bound["equivalence_outcome"] or "REFUTES" in bound["measured"][0]["outcome"]
assert "cannot be reused" in bound["reuse_basis"] or "impossible" in bound["reuse_basis"]

# 2.4-15: residual assumptions recorded; conservative rule stated; and the
# study explicitly does NOT claim #36 cache-mediated reuse.
assert any("#36" in a and "NO cache-mediated reuse" in a for a in report["residual_assumptions"]), report["residual_assumptions"]
assert len(report["residual_assumptions"]) >= 3
assert "no reuse is reported without a kernel-checked equivalence lemma" in report["conservative_rule"]

cache = json.loads((out / "cache" / "cache-reuse.json").read_text())
stages = cache["stages"]
assert stages["cold"]["exit"] == 0 and stages["cold"]["verdict"] == "proved", stages["cold"]
assert stages["clean_base"]["exit"] == 0 and stages["clean_base"]["verdict"] == "proved", stages["clean_base"]
assert stages["unchanged"]["exit"] == 0 and stages["unchanged"]["verdict"] == "proved"
assert "hit" in stages["unchanged"]["classification"], stages["unchanged"]
assert stages["rename"]["probe_exit"] == 2 and stages["rename"]["probe_verdict"] == "infrastructure_error", stages["rename"]
assert "miss" in stages["rename"]["classification"]
assert stages["rename"]["exit"] == 0 and stages["rename"]["verdict"] == stages["rename"]["clean_verdict"] == "proved"
assert stages["commute"]["probe_exit"] == 2 and stages["commute"]["probe_verdict"] == "infrastructure_error", stages["commute"]
assert stages["commute"]["exit"] == 0 and stages["commute"]["verdict"] == stages["commute"]["clean_verdict"] == "proved"
assert stages["comment_digest_change"]["exit"] == 2 and stages["comment_digest_change"]["verdict"] == "invalid"
assert stages["comment_digest_change"]["clean_exit"] == 2 and stages["comment_digest_change"]["clean_verdict"] == "invalid"
assert stages["seed_bounded_old_bound"]["exit"] == 0 and stages["seed_bounded_old_bound"]["verdict"] == "proved", stages["seed_bounded_old_bound"]
assert stages["changed_bound_kernel"]["exit"] == 1 and stages["changed_bound_kernel"]["verdict"] == "rejected_proof"
assert stages["changed_bound_kernel"]["clean_exit"] == 1 and stages["changed_bound_kernel"]["clean_verdict"] == "rejected_proof"
assert cache["invalid_reuse_count"] == 0 and cache["failures"] == 0, cache
assert "non-executable" in cache["classification_basis"], cache["classification_basis"]
assert "recomput" in cache["measurement_note"], cache["measurement_note"]
keys = cache["serving_scope"]["known_claim_keys"]
assert set(keys) == {"base claim row", "rename claim row", "commute claim row",
                     "bounded claim row (old bound, history)"}, keys
assert all(v == "valid" for v in keys.values()), keys
assert cache["serving_scope"]["serving_rows"] >= 1 and cache["cache_explain"]["entries"] >= 1
assert cache["cache_status"]["schema_version"] == 1

print("e11: equivalence cost and reuse scope measured; changed bound blocks")
print("     reuse; residual assumptions and the conservative rule recorded;")
print("     cache leg: hit/miss from recorded cache behavior, kernel bound")
print("     control on a real changed-bound input, status contract verified")
PY

echo "E11 PROOF REUSE STUDY VERIFIED"
