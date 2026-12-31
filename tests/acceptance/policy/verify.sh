#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
output=${1:-$(mktemp -d)}
unset PYTHONOPTIMIZE
mkdir -p "$output"
output=$(cd -- "$output" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# The wired vialcheck CLI, built through the standard staging so the pure
# policy module and the policy command are part of the product build. The
# normal built command drives every case and grid decision.
(cd "$root" && sh build.sh "$work/bin")
cli="$work/bin/vialcheck"
test -x "$cli"

# The reviewed decision table: curated rows with exact expected decisions for
# both policies, from tests/fixtures/policy/rows.json.
python3 - "$root/tests/fixtures/policy/rows.json" "$output" "$cli" <<'PYTHON'
import itertools
import json
import subprocess
import sys

rows_path, out_dir = sys.argv[1], sys.argv[2]
cli = sys.argv[3]
fixture = json.load(open(rows_path, encoding="utf-8"))

DIMENSIONS = {
    "runtime_ok": [True, False],
    "bir_proof": ["proved", "refuted", "missing", "rejected_proof"],
    "wasm_goal": ["proved", "timeout", "unresolved", "missing", "refuted", "rejected_proof"],
    "specification_approved": [True, False],
    "contract_assumed": [True, False],
    "coverage_known": [True, False],
}
POLICIES = ["development", "release"]

obs_file = f"{out_dir}/observations.json"

def run(policy, observations):
    with open(obs_file, "w", encoding="utf-8") as handle:
        json.dump(observations, handle)
    proc = subprocess.run([cli, "policy", "decide", obs_file, policy],
                          capture_output=True, text=True)
    if proc.returncode not in (0, 1):
        raise SystemExit(f"policy decide failed on {policy} {observations}: {proc.stderr}")
    return json.loads(proc.stdout)

def causes_for(obs):
    causes = []
    if not obs["runtime_ok"]:
        causes.append("runtime-mismatch")
    if obs["bir_proof"] != "proved":
        causes.append(f"bir-proof:{obs['bir_proof']}")
    if obs["wasm_goal"] != "proved":
        causes.append(f"wasm-goal:{obs['wasm_goal']}")
    if not obs["specification_approved"]:
        causes.append("specification-provisional")
    if obs["contract_assumed"]:
        causes.append("contract-assumed")
    if not obs["coverage_known"]:
        causes.append("coverage-unavailable")
    return causes

failures = []
decisions_log = open(f"{out_dir}/decisions.jsonl", "w", encoding="utf-8")

def check(label, condition, detail):
    if not condition:
        failures.append(f"{label}: {detail}")

# --- curated reviewed rows: exact comparison on all three dimensions -------
for row in fixture["rows"]:
    obs = row["observations"]
    for policy in POLICIES:
        expected = row["expected"][policy]
        got = run(policy, obs)
        decisions_log.write(json.dumps({"row": row["name"], "policy": policy,
                                        "decision": got}) + "\n")
        for field in ("verdict", "certification", "causes"):
            check(f"row {row['name']} [{policy}] {field}",
                  got[field] == expected[field],
                  f"expected {expected[field]!r} got {got[field]!r}")
        check(f"row {row['name']} [{policy}] causes-order",
              got["causes"] == causes_for(obs),
              f"expected order {causes_for(obs)!r} got {got['causes']!r}")

# --- full enumeration: the decision table invariants over 96 combinations ---
grid = list(itertools.product(*DIMENSIONS.values()))
counts = {"dev_pass": 0, "blocked": 0, "release_complete": 0, "total": 0}
for combo in grid:
    obs = dict(zip(DIMENSIONS.keys(), combo))
    for policy in POLICIES:
        d = run(policy, obs)
        counts["total"] += 1
        decisions_log.write(json.dumps({"row": "grid", "policy": policy,
                                        "observations": obs, "decision": d}) + "\n")
        # 2.6-01: a development pass with an unresolved WASM goal while
        # certification stays incomplete.
        if (obs["runtime_ok"] and obs["bir_proof"] == "proved"
                and obs["specification_approved"]
                and obs["wasm_goal"] in ("unresolved", "timeout")):
            if policy == "development":
                counts["dev_pass"] += 1
                check("2.6-01 dev", d["verdict"] == "pass" and d["certification"] == "incomplete",
                      f"{obs} -> {d}")
        # 2.6-02: refutation, missing proof or unapproved premise blocks full
        # certification under both policies.
        if (obs["bir_proof"] in ("refuted", "missing", "rejected_proof")
                or obs["wasm_goal"] in ("refuted", "missing", "rejected_proof")
                or not obs["specification_approved"]):
            counts["blocked"] += 1
            check("2.6-02 blocked", d["certification"] == "blocked" and d["verdict"] == "fail",
                  f"{obs} -> {d}")
            check("2.6-02 never-full", d["certification"] != "complete",
                  f"blocked row certified: {obs} -> {d}")
        # 2.6-03: any negative dimension leaves a retained cause.
        expected_causes = causes_for(obs)
        check("2.6-03 causes", d["causes"] == expected_causes,
              f"{obs} -> expected {expected_causes!r} got {d['causes']!r}")
        # release completes only on the fully green observation.
        if policy == "release" and d["certification"] == "complete":
            counts["release_complete"] += 1
            check("release-complete", obs == {"runtime_ok": True, "bir_proof": "proved",
                                              "wasm_goal": "proved",
                                              "specification_approved": True,
                                              "contract_assumed": False,
                                              "coverage_known": True}, f"{obs} -> {d}")

# determinism: the same evidence twice produces the same decision.
obs = fixture["rows"][0]["observations"]
first = run("development", obs)
second = run("development", obs)
check("determinism", first == second, f"{first} vs {second}")

# malformed observations stay distinct from established states: an unknown
# proof state is rejected as invalid input rather than decided.
with open(obs_file, "w", encoding="utf-8") as handle:
    json.dump({"runtime_ok": True, "bir_proof": "kind-of-proved",
               "wasm_goal": "proved", "specification_approved": True,
               "contract_assumed": False, "coverage_known": True}, handle)
proc = subprocess.run([cli, "policy", "decide", obs_file, "development"],
                      capture_output=True, text=True)
check("malformed-invalid", proc.returncode == 2, f"exit {proc.returncode}")

# CLI view: the vialcheck policy command renders the same decision document
# with the verdict as the exit status, for pass and blocked evidence alike.
import os
obs_path = f"{out_dir}/cli-observations.json"
for probe in fixture["rows"]:
    if probe["name"] in ("dev-unresolved-wasm", "all-green", "bir-refuted"):
        expected = probe["expected"]["development"]
        obs_path = f"{out_dir}/cli-{probe['name']}.json"
        with open(obs_path, "w", encoding="utf-8") as handle:
            json.dump(probe["observations"], handle)
        proc = subprocess.run([cli, "policy", "decide", obs_path, "development"],
                              capture_output=True, text=True)
        want_status = 0 if expected["verdict"] == "pass" else 1
        check(f"cli {probe['name']} status", proc.returncode == want_status,
              f"expected {want_status} got {proc.returncode}: {proc.stderr}")
        try:
            got = json.loads(proc.stdout)
        except ValueError:
            check(f"cli {probe['name']} json", False, f"unparseable: {proc.stdout[:120]}")
            continue
        for field in ("verdict", "certification", "causes"):
            check(f"cli {probe['name']} {field}", got.get(field) == expected[field],
                  f"expected {expected[field]!r} got {got.get(field)!r}")

decisions_log.close()

if counts["dev_pass"] == 0 or counts["blocked"] == 0 or counts["release_complete"] != 1:
    failures.append(f"invariant coverage degenerate: {counts}")

# --- audit -------------------------------------------------------------------
with open(f"{out_dir}/audit.txt", "w", encoding="utf-8") as audit:
    audit.write("# Verification, policy and certification decision audit\n")
    audit.write("policy: pure decision table over observations, proof states, coverage,\n")
    audit.write("  approvals and contracts; evaluation has no side effects\n")
    audit.write("reviewed rows: " + str(len(fixture["rows"])) + " (exact comparison on verdict,\n")
    audit.write("  certification and causes for both policies)\n")
    audit.write("enumeration: " + str(counts["total"]) + " decisions over the full dimension grid\n")
    audit.write("dev passes with unresolved wasm: " + str(counts["dev_pass"]) + " combinations\n")
    audit.write("blocked combinations: " + str(counts["blocked"]) + "\n")
    audit.write("release-complete combinations: " + str(counts["release_complete"]) + "\n")
    audit.write("decisions log: decisions.jsonl\n")

if failures:
    for failure in failures:
        print("FAIL:", failure)
    raise SystemExit(1)
print("POLICY DECISION TABLE ACCEPTANCE VERIFIED")
PYTHON
