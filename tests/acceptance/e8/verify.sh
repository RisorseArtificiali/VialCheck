#!/usr/bin/env bash
# Public acceptance entry point for issue #26 (E8 external counterexample
# search study). Takes inputs from the clean checkout and documented
# prerequisites. Uses an isolated output directory. Returns zero only when
# every expected result, including each negative control, matches.
#
# Prerequisites: python3, z3 on PATH, Lean 4 (LEAN, default `lean`).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"

LEAN=${LEAN:-lean}

command -v python3 >/dev/null || { echo "python3 not found in PATH" >&2; exit 1; }
command -v z3 >/dev/null || { echo "z3 not found in PATH" >&2; exit 1; }
command -v "$LEAN" >/dev/null || { echo "LEAN executable not found: $LEAN" >&2; exit 1; }

out=$(mktemp -d "${TMPDIR:-/tmp}/vialcheck-e8-test.XXXXXX")
trap 'rm -rf "$out"' EXIT HUP INT TERM

python3 experiments/e8/search.py --out "$out" >"$out/search.log" 2>&1 || {
    echo "e8: search harness failed" >&2
    cat "$out/search.log" >&2
    exit 1
}

python3 - "$out" "$LEAN" <<'PY'
import json, subprocess, sys
from pathlib import Path

out, lean = Path(sys.argv[1]), sys.argv[2]
report = json.loads((out / "report.json").read_text())

queries = {q["id"]: q for q in report["queries"]}
assert set(queries) == {"valid-debit-guarded", "faulty-refund-guarded",
                        "unguarded-valid-debit", "budget-limited-hard"}, sorted(queries)

# The solver identity and every per-run budget are recorded (2.2-28).
assert report["solver"]["name"] == "z3" and report["solver"]["version"], report["solver"]
for q in queries.values():
    assert q["budget"] and q["wall_ms"] > 0, q
    assert q["raw_output"].strip(), q

# The guarded valid debit admits no in-domain violation.
assert queries["valid-debit-guarded"]["solver_result"] == "unsat", queries["valid-debit-guarded"]
assert queries["valid-debit-guarded"]["verdict"] == "no-in-domain-violation"
assert queries["valid-debit-guarded"]["candidate"] is None

# The seeded faulty refund yields a candidate; only the Lean replay makes it
# a reproduced in-domain counterexample (2.2-30: raw output is kept separate).
refund = queries["faulty-refund-guarded"]
assert refund["solver_result"] == "sat" and refund["candidate"], refund
assert refund["verdict"] == "candidate-counterexample"
assert refund["precondition_recheck"] == "in-domain", refund
assert refund["raw_output"] != json.dumps(refund["candidate"]), refund
assert refund["replay"]["lean_exit"] == 0 and refund["replay"]["violation"] is True, refund
assert refund["replay"]["reproduced"] is True, refund

# An assignment exceeding the initial limit cannot refute the property: the
# unguarded search proposes it, the recheck rejects it, and the executable
# Lean model confirms no in-domain violation (2.2-29).
unguarded = queries["unguarded-valid-debit"]
assert unguarded["solver_result"] == "sat" and unguarded["candidate"], unguarded
assert unguarded["candidate"]["amount"] > unguarded["candidate"]["pre_available"], unguarded
assert unguarded["precondition_recheck"] == "outside-input-domain", unguarded
assert unguarded["verdict"] == "outside-input-domain"
assert unguarded["replay"]["lean_exit"] == 0 and unguarded["replay"]["violation"] is False, unguarded
assert unguarded["replay"]["reproduced"] is False, unguarded

# A budget-limited run leaves the obligation open (2.2-29).
hard = queries["budget-limited-hard"]
assert hard["solver_result"] in ("unknown", "timeout") and hard["verdict"] == "open", hard
assert "candidate" not in hard or hard["candidate"] is None, hard

# The counterexample ledger contains exactly the reproduced in-domain
# witness; open and out-of-domain outcomes are excluded.
counter = report["counterexamples"]
assert len(counter) == 1 and counter[0]["id"] == "faulty-refund-guarded", counter
assert counter[0]["status"] == "reproduced-in-domain", counter

# External proof reconstruction is deferred, not claimed (2.2-30).
assert report["external_proof_reconstruction"] == "deferred", report

print("E8 STUDY VERIFIED")
PY
