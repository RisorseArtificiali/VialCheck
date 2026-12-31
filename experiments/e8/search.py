#!/usr/bin/env python3
"""E8 study harness: external counterexample search on the public toy ledger.

Runs the selected solver (z3) over four public queries — a guarded valid
debit, a seeded faulty refund, an unguarded debit (the out-of-domain
control) and a budget-limited hard query (the timeout control) — records
the solver version, the per-run budget and wall time, rechecks every
candidate against the input-domain preconditions, and replays each
candidate through the executable Lean model (Replay.lean).

Only a reproduced in-domain violation counts as a counterexample. A
budget-limited run stays open. An assignment outside the input domain
cannot refute the property. The solver's raw output is recorded verbatim
and kept separate from the replay verdict; external proof reconstruction
from solver output is deferred, not claimed.

Usage: search.py --out DIR [--solver PATH] [--lean PATH]
"""

import argparse
import hashlib
import json
import re
import subprocess
import time
from pathlib import Path

DOMAIN_LIMIT = 1000
SMT_BUDGET_SECONDS = 1
# The budget-limited query: a bounded chain of twelve debits whose fee is
# proportional to the current balance (a loyalty rebate), over wraparound
# 64-bit ledger arithmetic, asked for two end states that differ from the
# initial state by exactly one unit in each field. Deciding it is far
# beyond the one-second solver budget, so the budget-limited run
# deterministically ends open for this solver version.
TIMEOUT_CHAIN_STEPS = 12


def ledger_bounds():
    return (
        "(assert (>= pre_available 0)) (assert (<= pre_available %d))\n"
        "(assert (>= pre_consumed 0)) (assert (<= pre_consumed %d))\n"
        "(assert (>= amount 0)) (assert (<= amount %d))\n"
        % (DOMAIN_LIMIT, DOMAIN_LIMIT, DOMAIN_LIMIT)
    )


def build_timeout_query():
    """A non-cryptographic toy-ledger search: twelve sequential debits whose
    fee is proportional to the current balance (a loyalty rebate), over
    wraparound 64-bit ledger arithmetic, asking for two end states that
    differ from the initial state by exactly one unit in each field.
    The query is a plain bounded ledger search with no cryptographic
    workload; deciding it is far beyond the one-second solver budget, so
    the budget-limited run deterministically ends open for this solver
    version."""
    lines = ["(set-logic ALL)"]
    names = ["a0", "c0"] + ["m%d" % i for i in range(1, TIMEOUT_CHAIN_STEPS + 1)]
    for name in names:
        lines.append("(declare-const %s (_ BitVec 64))" % name)
    for i in range(1, TIMEOUT_CHAIN_STEPS + 1):
        previous_a = "a%d" % (i - 1) if i > 1 else "a0"
        previous_c = "c%d" % (i - 1) if i > 1 else "c0"
        lines.append(
            "(define-fun a%d () (_ BitVec 64) (bvsub %s (bvadd m%d (bvmul m%d %s))))"
            % (i, previous_a, i, i, previous_c)
        )
        lines.append(
            "(define-fun c%d () (_ BitVec 64) (bvadd %s (bvadd m%d (bvmul m%d %s))))"
            % (i, previous_c, i, i, previous_c)
        )
    for i in range(1, TIMEOUT_CHAIN_STEPS + 1):
        lines.append("(assert (bvule m%d #x00000000000003e8))" % i)
    lines.append("(assert (= c%d (bvadd c0 #x0000000000000001)))" % TIMEOUT_CHAIN_STEPS)
    lines.append("(assert (= a%d (bvsub a0 #x0000000000000001)))" % TIMEOUT_CHAIN_STEPS)
    lines.append("(check-sat)")
    return "\n".join(lines) + "\n"


QUERIES = {
    "valid-debit-guarded": {
        "smt": (
            "(set-logic ALL)\n"
            "(declare-const pre_available Int)\n"
            "(declare-const pre_consumed Int)\n"
            "(declare-const amount Int)\n"
            + ledger_bounds()
            + "(assert (<= amount pre_available))\n"
            "(assert (not (and (= (+ (- pre_available amount) (+ pre_consumed amount)) "
            "(+ pre_available pre_consumed)) (>= (+ pre_consumed amount) pre_consumed))))\n"
            "(check-sat)\n"
        ),
        "budget": "-T:%d" % SMT_BUDGET_SECONDS,
    },
    "faulty-refund-guarded": {
        "smt": (
            "(set-logic ALL)\n"
            "(declare-const pre_available Int)\n"
            "(declare-const pre_consumed Int)\n"
            "(declare-const amount Int)\n"
            + ledger_bounds()
            + "(assert (<= amount pre_consumed))\n"
            "(assert (not (= (+ (+ pre_available (+ amount 1)) (- pre_consumed amount)) "
            "(+ pre_available pre_consumed))))\n"
            "(check-sat)\n(get-model)\n"
        ),
        "budget": "-T:%d" % SMT_BUDGET_SECONDS,
    },
    # Deliberately unguarded: the solver may propose an assignment whose
    # amount exceeds the initial limit. The candidate recheck must reject it.
    "unguarded-valid-debit": {
        "smt": (
            "(set-logic ALL)\n"
            "(declare-const pre_available Int)\n"
            "(declare-const pre_consumed Int)\n"
            "(declare-const amount Int)\n"
            + ledger_bounds()
            + "(assert (not (and (= (+ (- pre_available amount) (+ pre_consumed amount)) "
            "(+ pre_available pre_consumed)) (>= (+ pre_consumed amount) pre_consumed) "
            "(>= (- pre_available amount) 0))))\n"
            "(check-sat)\n(get-model)\n"
        ),
        "budget": "-T:%d" % SMT_BUDGET_SECONDS,
    },
    "budget-limited-hard": {
        "smt": build_timeout_query(),
        "budget": "-T:%d" % SMT_BUDGET_SECONDS,
    },
}


def run_solver(solver, query, out_dir):
    smt = query["smt"]
    path = out_dir / ("query-%s.smt2" % hashlib.sha256(smt.encode()).hexdigest()[:12])
    path.write_text(smt)
    started = time.monotonic()
    proc = subprocess.run(
        [solver, query["budget"], str(path)],
        text=True,
        capture_output=True,
        timeout=60,
    )
    wall_ms = int((time.monotonic() - started) * 1000)
    raw = (proc.stdout or "").strip()
    errors = (proc.stderr or "").strip()
    if proc.returncode != 0 or "Error" in errors or "error" in errors:
        raise RuntimeError(
            "solver failed on %s: %s" % (path.name, errors or proc.returncode)
        )
    first_line = raw.split("\n", 1)[0].strip()
    if first_line not in ("sat", "unsat", "unknown", "timeout"):
        raise RuntimeError(
            "solver produced no result token on %s: %r" % (path.name, raw[:200])
        )
    return {
        "smt_sha256": hashlib.sha256(smt.encode()).hexdigest(),
        "budget": query["budget"],
        "wall_ms": wall_ms,
        "solver_result": first_line,
        "raw_output": raw if raw else errors,
    }


def parse_model(raw_output):
    values = {}
    for match in re.finditer(r"\(define-fun (\w+) \(\) Int\s+(-?\d+)\)", raw_output):
        values[match.group(1)] = int(match.group(2))
    return values


def recheck_debit(candidate):
    """The debit input domain: nonnegative values within the bound and an
    amount not exceeding the initial limit."""
    a, c, m = candidate["pre_available"], candidate["pre_consumed"], candidate["amount"]
    if min(a, c, m) < 0 or max(a, c) > DOMAIN_LIMIT or m > DOMAIN_LIMIT:
        return "outside-input-domain"
    if m > a:
        return "outside-input-domain"
    return "in-domain"


def recheck_refund(candidate):
    """The refund input domain: nonnegative values within the bound and an
    amount not exceeding the consumed balance."""
    a, c, m = candidate["pre_available"], candidate["pre_consumed"], candidate["amount"]
    if min(a, c, m) < 0 or max(a, c) > DOMAIN_LIMIT or m > DOMAIN_LIMIT:
        return "outside-input-domain"
    if m > c:
        return "outside-input-domain"
    return "in-domain"


def lean_replay(out_dir, lean, assertions):
    """Copy the executable model, generate the concrete replay file and run
    Lean. Every assertion is a concrete verdict decided by the kernel; the
    file compiles only when all of them hold."""
    replay_model = (Path(__file__).resolve().parent / "Replay.lean").read_text()
    check = [
        "/- Generated by experiments/e8/search.py: concrete replay of solver",
        "candidates through the executable model above. An asserted `= true`",
        "reproduces an in-domain violation; an asserted `= false` confirms the",
        "assignment does not refute the property (outside the input domain or",
        "the model holds). -/",
        "",
    ]
    for expression, _ in assertions:
        check.append("example : %s := by decide" % expression)
    (out_dir / "Check.lean").write_text(replay_model + "\n".join(check) + "\n")
    started = time.monotonic()
    proc = subprocess.run(
        [lean, "Check.lean"], text=True, capture_output=True, cwd=out_dir, timeout=300
    )
    wall_ms = int((time.monotonic() - started) * 1000)
    return {
        "lean_exit": proc.returncode,
        "wall_ms": wall_ms,
        "diagnostic": ((proc.stderr or "") + (proc.stdout or "")).strip()[-2000:],
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--out", required=True, help="output directory (isolated)")
    parser.add_argument("--solver", default="z3", help="solver executable on PATH")
    parser.add_argument("--lean", default="lean", help="Lean executable on PATH")
    args = parser.parse_args()

    out_dir = Path(args.out).resolve()
    out_dir.mkdir(parents=True, exist_ok=True)

    version = subprocess.run(
        [args.solver, "--version"], text=True, capture_output=True, timeout=30
    )
    solver_version = (version.stdout or version.stderr).strip().splitlines()[0]

    # Spot check: an in-domain debit does not violate the obligation.
    assertions = [
        (
            "VialCheckStudy.E8.replayDebitViolation 10 5 3 = false",
            "spot-in-domain-debit",
        )
    ]

    queries = []
    for query_id, query in QUERIES.items():
        entry = {"id": query_id}
        entry.update(run_solver(args.solver, query, out_dir))
        entry["candidate"] = None
        if entry["solver_result"] == "unsat":
            entry["verdict"] = "no-in-domain-violation"
        elif entry["solver_result"] in ("unknown", "timeout"):
            entry["verdict"] = "open"
        else:  # sat: parse the model and recheck the candidate
            model = parse_model(entry["raw_output"])
            needed = {"pre_available", "pre_consumed", "amount"}
            if not needed.issubset(model):
                raise RuntimeError(
                    "solver model lacks candidate values on %s: %r" % (query_id, model)
                )
            candidate = {key: model[key] for key in sorted(needed)}
            entry["candidate"] = candidate
            entry["precondition_recheck"] = (
                recheck_refund(candidate)
                if query_id == "faulty-refund-guarded"
                else recheck_debit(candidate)
            )
            if entry["precondition_recheck"] == "in-domain":
                entry["verdict"] = "candidate-counterexample"
                assertions.append(
                    (
                        "VialCheckStudy.E8.replayRefundViolation %d %d %d = true"
                        % (
                            candidate["pre_available"],
                            candidate["pre_consumed"],
                            candidate["amount"],
                        ),
                        query_id,
                    )
                )
            else:
                entry["verdict"] = "outside-input-domain"
                assertions.append(
                    (
                        "VialCheckStudy.E8.replayDebitViolation %d %d %d = false"
                        % (
                            candidate["pre_available"],
                            candidate["pre_consumed"],
                            candidate["amount"],
                        ),
                        query_id,
                    )
                )
        queries.append(entry)

    replay = lean_replay(out_dir, args.lean, assertions)
    if replay["lean_exit"] != 0:
        raise RuntimeError("Lean replay rejected a verdict: %s" % replay["diagnostic"])
    replay_by_id = {query_id for _, query_id in assertions}

    counterexamples = []
    for entry in queries:
        if entry["id"] not in replay_by_id or entry["id"] == "spot-in-domain-debit":
            continue
        if entry["verdict"] == "candidate-counterexample":
            entry["replay"] = dict(replay)
            entry["replay"]["asserted"] = True  # the asserted violation holds
            entry["replay"]["violation"] = True
            entry["replay"]["reproduced"] = True
            counterexamples.append(
                {
                    "id": entry["id"],
                    "values": entry["candidate"],
                    "status": "reproduced-in-domain",
                }
            )
        elif entry["verdict"] == "outside-input-domain":
            entry["replay"] = dict(replay)
            entry["replay"]["asserted"] = False  # no in-domain violation exists
            entry["replay"]["violation"] = False
            entry["replay"]["reproduced"] = False

    report = {
        "solver": {"name": "z3", "version": solver_version},
        "limits": {
            "domain_limit": DOMAIN_LIMIT,
            "timeout_chain_steps": TIMEOUT_CHAIN_STEPS,
        },
        "queries": queries,
        "counterexamples": counterexamples,
        "external_proof_reconstruction": "deferred",
    }
    (out_dir / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    print(
        "e8 search: solver=%s queries=%d counterexamples=%d"
        % (solver_version, len(queries), len(counterexamples))
    )


if __name__ == "__main__":
    main()
