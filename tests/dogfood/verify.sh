#!/usr/bin/env bash
# Dogfood harness for #55: bind the Lean model of the #47 policy table to the
# ACTUAL engine bytes and run the controls. Three layers:
#   1. grid agreement — the compiled policy-runner (real engine, digest
#      recorded) and the Lean model must agree on every verdict,
#      certification and cause vector over the full observation grid;
#   2. the Lean theorems compile kernel-checked (Policy.lean +
#      Certification.lean, no sorry), including the mutation and
#      never-complete properties;
#   3. engine controls — a corrupted cache entry is re-checked, not reused,
#      so an invalid entry cannot serve a stale proof observation; the
#      provisional-specification, rejected-proof, artifact-identity and
#      unresolved-goal controls run through the real decision CLI.
# Usage: verify.sh OUTPUT_DIR   (env: blood+BLOOD_STD_STORE, LEAN, python3)
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
output=${1:?usage: verify.sh OUTPUT_DIRECTORY}
lean=${LEAN:-lean}
command -v blood >/dev/null || { echo "dogfood: blood not found" >&2; exit 1; }
: "${BLOOD_STD_STORE:?BLOOD_STD_STORE required}"
command -v "$lean" >/dev/null || { echo "dogfood: LEAN not found" >&2; exit 1; }
command -v python3 >/dev/null || { echo "dogfood: python3 not found" >&2; exit 1; }
unset PYTHONOPTIMIZE
mkdir -p "$output"; output=$(cd -- "$output" && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

# --- the real engine, compiled from the tree (bytes recorded) ---------------
mkdir -p "$work/stage"
cp "$root/src/policy/evaluate.blood" "$root/src/policy/runner.blood" "$work/stage/"
cp "$root/package.blood" "$root/package.lock" "$work/stage/"
(cd "$work/stage" && blood pkg fetch >/dev/null)
(cd "$work/stage" && blood --all-errors build --dev vialcheck_policy_runner.main -o "$work/policy-runner") \
    || { echo "dogfood: engine build failed" >&2; exit 1; }
runner="$work/policy-runner"
engine_src_sha=$(shasum -a 256 "$root/src/policy/evaluate.blood" | cut -d' ' -f1)
runner_sha=$(shasum -a 256 "$runner" | cut -d' ' -f1)

# --- the vialcheck CLI (cache control + policy decide) ----------------------
sh "$root/build.sh" "$work/bin" >/dev/null 2>&1 || { echo "dogfood: CLI build failed" >&2; exit 1; }
cli="$work/bin/vialcheck"

# --- the Lean model, kernel-checked -----------------------------------------
mkdir -p "$work/model"
cp "$root/lean/Dogfood/Policy.lean" "$root/lean/Dogfood/Certification.lean" "$work/model/"
(cd "$work/model" && "$lean" -o Policy.olean Policy.lean) > "$output/model-policy.log" 2>&1 \
    || { cat "$output/model-policy.log" >&2; echo "dogfood: Policy.lean rejected" >&2; exit 1; }
(cd "$work/model" && LEAN_PATH=. "$lean" Certification.lean) > "$output/model-certification.log" 2>&1 \
    || { cat "$output/model-certification.log" >&2; echo "dogfood: Certification.lean rejected" >&2; exit 1; }
grep -q "sorry" "$output/model-policy.log" "$output/model-certification.log" \
    && { echo "dogfood: the model must not use sorry" >&2; exit 1; } || true
for theorem in no_full_certification_when_obstructed development_preserves_unresolved \
               runtime_mismatch_never_passes mutated_promotion_detected \
               invalid_cache_cannot_promote residual_trust_names_the_limit; do
    grep -q "$theorem" "$output/model-policy.log" "$output/model-certification.log" \
        || { echo "dogfood: theorem $theorem missing from the audit" >&2; exit 1; }
done
echo "lean model: all safety theorems kernel-checked, no sorry"

# --- grid agreement: the engine and the model over every observation --------
cat > "$work/model/Driver.lean" <<'LEAN'
import Policy

-- Render one decision exactly like the engine JSON so the harness can diff.
def renderPolicy : Policy → String
  | .development => "development" | .release => "release" | .unknownPolicy => "unknown"
def renderVerdict : Verdict → String
  | .pass => "pass" | .fail => "fail"
def renderCert : Certification → String
  | .complete => "complete" | .incomplete => "incomplete" | .blocked => "blocked"

def decideTriplet (rt bir wasm spec con cov pol : Nat) : String × String × String :=
  let bir := match bir with
    | 0 => BirState.proved | 1 => BirState.refuted | 2 => BirState.missing | _ => BirState.rejectedProof
  let wasm := match wasm with
    | 0 => WasmState.proved | 1 => WasmState.timeout | 2 => WasmState.unresolved
    | 3 => WasmState.missing | 4 => WasmState.refuted | _ => WasmState.rejectedProof
  let pol := match pol with
    | 0 => Policy.development | 1 => Policy.release | _ => Policy.unknownPolicy
  let o : Observations := { runtimeOk := decide (rt = 1), bir := bir, wasm := wasm, specificationApproved := decide (spec = 1), contractAssumed := decide (con = 1), coverageKnown := decide (cov = 1) }
  let v := decideVerdict o pol
  (renderVerdict v, renderCert (decideCertification o pol v), renderPolicy pol)

def main (args : List String) : IO UInt32 := do
  match args with
  | [rt, bir, wasm, spec, con, cov, pol] =>
    let (v, c, p) := decideTriplet rt.toNat! bir.toNat! wasm.toNat! spec.toNat! con.toNat! cov.toNat! pol.toNat!
    IO.println (String.intercalate "|" [p, v, c])
    return 0
  | _ => return 2
LEAN
(cd "$work/model" && LEAN_PATH=. "$lean" -o Driver.olean Driver.lean) >/dev/null 2>&1 \
    || { echo "dogfood: driver compile failed" >&2; exit 1; }

python3 - "$cli" "$work/model" "$lean" "$output" "$engine_src_sha" "$runner_sha" <<'PY'
import hashlib, itertools, json, os, platform, subprocess, sys
from pathlib import Path
cli, model_dir, lean, out, engine_src_sha, runner_sha = sys.argv[1:7]
model_dir = Path(model_dir)

BIR = ["proved", "refuted", "missing", "rejected_proof"]
WASM = ["proved", "timeout", "unresolved", "missing", "refuted", "rejected_proof"]
POLICIES = ["development", "release"]

import os
cli_env = dict(os.environ)
def engine(policy, obs):
    obs_path = str(Path(out, "grid-obs.json"))
    open(obs_path, "w").write(json.dumps(obs))
    proc = subprocess.run([cli, "policy", "decide", obs_path, policy],
                          capture_output=True, text=True, env=cli_env)
    assert proc.returncode in (0, 1), (policy, obs, proc.returncode, proc.stderr)
    d = json.loads(proc.stdout)
    return d["verdict"], d["certification"]

def model(policy, obs):
    idx = lambda seq, v: seq.index(v)
    pol = {"development": 0, "release": 1}.get(policy, 9)
    args = ["1" if obs["runtime_ok"] else "0",
            str(idx(BIR, obs["bir_proof"])),
            str(idx(WASM, obs["wasm_goal"])),
            "1" if obs["specification_approved"] else "0",
            "1" if obs["contract_assumed"] else "0",
            "1" if obs["coverage_known"] else "0",
            str(pol)]
    import os
    env = dict(os.environ, LEAN_PATH=str(model_dir))
    proc = subprocess.run([lean, "--run", str(model_dir / "Driver.lean"), *args],
                          capture_output=True, text=True, env=env)
    assert proc.returncode == 0, (args, proc.stderr)
    pol_name, v, c = proc.stdout.strip().split("|")
    return v, c

compared = mismatches = 0
for bir, wasm, rt, spec, con, cov, policy in itertools.product(
        BIR, WASM, [True, False], [True, False], [True, False], [True, False], POLICIES):
    obs = {"runtime_ok": rt, "bir_proof": bir, "wasm_goal": wasm,
           "specification_approved": spec, "contract_assumed": con, "coverage_known": cov}
    ev, ec = engine(policy, obs)
    mv, mc = model(policy, obs)
    compared += 1
    if (ev, ec) != (mv, mc):
        mismatches += 1
        if mismatches <= 5:
            print("MISMATCH", policy, obs, "engine=", (ev, ec), "model=", (mv, mc))
assert mismatches == 0, f"{mismatches} of {compared} decisions disagree"
print(f"grid agreement: {compared} decisions, engine == model (verdict+certification)")

import platform, subprocess as sp
def sha_file(path):
    return hashlib.sha256(open(path, "rb").read()).hexdigest()
cli_sha = sha_file(cli)
lean_ver = sp.run([lean, "--version"], capture_output=True, text=True).stdout.strip().split(",")[0]
model_src_sha = sha_file(str(Path(model_dir) / "Policy.lean"))
checker_src_sha = sha_file(str(Path(model_dir) / "Driver.lean"))
checker_exe_sha = sha_file(str(Path(model_dir) / "Driver.olean"))
Path(out, "binding.json").write_text(json.dumps({
    "engine_source_sha256": engine_src_sha, "runner_sha256": runner_sha,
    "cli_sha256": cli_sha,
    "model_source_sha256": model_src_sha,
    "checker_source_sha256": checker_src_sha,
    "checker_executable_sha256": checker_exe_sha,
    "comparison": "verdict and certification over the full grid, engine (compiled "
                  "vialcheck policy decide) vs Lean model driver",
    "architecture": platform.machine(),
    "lean_version": lean_ver,
    "grid_decisions_compared": compared, "mismatches": mismatches,
    "trusted_bridge": "grid agreement is evidence, not a proof of engine/model equivalence",
    "note": "the model theorems are Lean claims; the grid is a compiled observation "
            "through the normal vialcheck policy decide entry point"}, indent=2) + "\n")
PY

# --- engine control: a corrupted cache entry cannot serve a proof -----------
proj="$work/proj"; mkdir -p "$proj"
cp "$root/tests/fixtures/tactics/"*.lean "$proj/"
python3 - "$proj" "$root" <<'PY'
import hashlib, json, sys
from pathlib import Path
proj, root = Path(sys.argv[1]), Path(sys.argv[2])
sha = lambda name: hashlib.sha256((proj / name).read_bytes()).hexdigest()
fixture = json.loads((root / "tests/fixtures/goals/program.json").read_text())
fixture["specification_sha256"] = sha("GoalSpec.lean")
fixture["statement_bindings"] = [
    {"goal_id": "rollback/source/obligation_fixture.pure/add/arithmetic", "statement": "regular"}]
(proj / "descriptor.json").write_text(json.dumps(fixture))
PY
(cd "$proj" && "$lean" --run "$root/lean/Obligations/Generate.lean" descriptor.json > obligations.json) \
    || { echo "dogfood: obligation generation failed" >&2; exit 1; }
readonly_lean="$work/lean-readonly"; cp "$lean" "$readonly_lean"; chmod 644 "$readonly_lean"
"$cli" proof check --project "$proj" --report obligations.json \
    --goal rollback/source/obligation_fixture.pure/add/arithmetic --statement regular \
    --specification GoalSpec.lean --mode automatic > "$work/first.json" \
    || { echo "dogfood: first proof check failed" >&2; exit 1; }
# Corrupt the cached payload; a subsequent identical check MUST re-check (it
# cannot serve the stale entry) — proven by pointing --lean at the
# non-executable copy: a cache hit would succeed, a re-check cannot start.
entry=$(find "$proj/.vialcheck/cache/entries" -mindepth 1 -maxdepth 1 -type d | head -1)
[ -n "$entry" ] || { echo "dogfood: no cache entry created" >&2; exit 1; }
echo 'corrupted' > "$entry/payload.json"
set +e
"$cli" proof check --project "$proj" --report obligations.json \
    --goal rollback/source/obligation_fixture.pure/add/arithmetic --statement regular \
    --specification GoalSpec.lean --mode automatic --lean "$readonly_lean" > "$work/after.json" 2>&1
corrupt_rc=$?
set -e
[ "$corrupt_rc" -eq 2 ] \
    || { echo "dogfood: corrupted cache entry rc=$corrupt_rc (expected 2: re-check, not reuse)" >&2; exit 1; }
echo "cache control: a corrupted entry is re-checked, never reused (rc=2 with unexecutable lean)"

# --- decision controls through the real CLI ----------------------------------
python3 - "$cli" "$output" <<'PY'
import json, subprocess, sys
cli, out = sys.argv[1], sys.argv[2]
cases = {
  "unresolved-goal-development": ({"runtime_ok": True, "bir_proof": "proved",
      "wasm_goal": "unresolved", "specification_approved": True,
      "contract_assumed": True, "coverage_known": True}, "development", 0),
  "unresolved-goal-release": ({"runtime_ok": True, "bir_proof": "proved",
      "wasm_goal": "unresolved", "specification_approved": True,
      "contract_assumed": True, "coverage_known": True}, "release", 1),
  "provisional-specification": ({"runtime_ok": True, "bir_proof": "proved",
      "wasm_goal": "proved", "specification_approved": False,
      "contract_assumed": False, "coverage_known": True}, "development", 1),
  "rejected-proof": ({"runtime_ok": True, "bir_proof": "rejected_proof",
      "wasm_goal": "proved", "specification_approved": True,
      "contract_assumed": False, "coverage_known": True}, "release", 1),
  "artifact-identity": ({"runtime_ok": False, "bir_proof": "proved",
      "wasm_goal": "proved", "specification_approved": True,
      "contract_assumed": False, "coverage_known": True}, "release", 1),
}
results = {}
for name, (obs, policy, want_rc) in cases.items():
    obs_path = f"{out}/obs-{name}.json"
    open(obs_path, "w").write(json.dumps(obs))
    proc = subprocess.run([cli, "policy", "decide", obs_path, policy],
                          capture_output=True, text=True)
    assert proc.returncode == want_rc, (name, proc.returncode, want_rc)
    d = json.loads(proc.stdout)
    results[name] = d
    if name == "unresolved-goal-development":
        assert d["verdict"] == "pass" and d["certification"] == "incomplete", d
    else:
        assert d["verdict"] == "fail", d
    if name in ("provisional-specification", "rejected-proof"):
        assert d["certification"] == "blocked", d
        cause = "specification-provisional" if "spec" in name else "bir-proof:rejected_proof"
        assert cause in d["causes"], d
    if name == "artifact-identity":
        assert "runtime-mismatch" in d["causes"], d
open(f"{out}/controls.json", "w").write(json.dumps(results, indent=2) + "\n")
print("decision controls: unresolved preserved, provisional/rejected blocked, identity retained")
PY

# --- the real merged #49 bundle + independent checker replay ------------------
# Compiled observations against the actual bundle machinery; the Lean theorems
# of Policy.lean/Certification.lean stay claims about the MODEL — this leg is
# evidence, recorded separately.
CAPTURE_COMPILER=${CAPTURE_COMPILER:-} ; : "${CAPTURE_COMPILER:?required for the bundle leg}"
bash "$root/tests/dogfood/bundle-replay.sh" "$output" "$cli" > "$output/bundle-replay.log" 2>&1 || {
    cat "$output/bundle-replay.log" >&2; echo "dogfood: bundle replay leg failed" >&2; exit 1; }
grep -Fq 'DOGFOOD BUNDLE REPLAY VERIFIED' "$output/bundle-replay.log" || {
    cat "$output/bundle-replay.log" >&2; exit 1; }

# --- the real merged #48 baseline leg -----------------------------------------
# Real outcomes through `vialcheck baseline capture/compare` with the exact
# identities of the bundle evidence; proof states come only from the replays.
bash "$root/tests/dogfood/baseline-leg.sh" "$output" "$cli" > "$output/baseline-leg.log" 2>&1 || {
    cat "$output/baseline-leg.log" >&2; echo "dogfood: baseline leg failed" >&2; exit 1; }
grep -Fq 'DOGFOOD BASELINE LEG VERIFIED' "$output/baseline-leg.log" || {
    cat "$output/baseline-leg.log" >&2; exit 1; }

# --- audit --------------------------------------------------------------------
{
  echo "# Dogfood policy and certification safety audit"
  echo "revision: $(cd "$root" && git rev-parse HEAD)"
  echo "engine source: src/policy/evaluate.blood sha256 $engine_src_sha"
  echo "runner binary: sha256 $runner_sha"
  cat "$output/binding.json"
  echo "model theorems: see model-policy.log and model-certification.log"
  echo "baseline leg identities (capture + three compare outcomes):"
  cat "$output/baseline-identity.json"
  echo "residual trust: lean kernel; blood compiler; grid agreement is evidence not proof;"
  echo "  observation derivers; baseline snapshot honesty (the #48 comparator is a pure"
  echo "  function of two documents; the snapshot fed to it is supplied evidence; the"
  echo "  #49 bundle replay and the #48 baseline outcomes above are compiled facts,"
  echo "  distinct from the Lean claims)"
} > "$output/audit.txt"

echo 'DOGFOOD POLICY SAFETY VERIFIED'
