#!/usr/bin/env bash
set -euo pipefail

# E14 comparison legs against the real merged #50 portable result.
#
# Produces a REAL #50 portable bundle: the reference project (pinned
# Rollback.wat compiled with wasm-tools) receives a kernel-checked proof
# receipt via `vialcheck proof check` under the pinned Lean, then the bundle
# is packed with the explicit exclusion. The recipient procedure —
# structural bundle check plus the kernel replay compile (the bundled
# specification with the bundled replay source, the receipt statement
# checked against its proof symbol, axioms printed) — runs ONCE ordinarily
# on the host and ONCE inside a network-disabled namespace (unshare -rn),
# retaining the actual exit codes, Lean outputs and digests of both legs.
# If the isolated replay cannot run, that leg is recorded unavailable with
# its reason and no matched-results claim is made.
#
# The comparison records land in OUT/comparison.json and OUT/inventory.json.
#
# Requires: experiments/e14/offline.sh has already produced OUT/inventory.json.

runtime=${1:?usage: compare-50.sh RUNTIME OUT_DIR}
out=${2:?usage: compare-50.sh RUNTIME OUT_DIR}
out=$(cd -- "$out" && pwd)
root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
test -f "$out/inventory.json" || {
    if [ -f "$out/study/inventory.json" ]; then
        cp "$out/study/inventory.json" "$out/inventory.json"
    else
        echo "run experiments/e14/offline.sh first (inventory.json missing)" >&2; exit 2
    fi
}
revision=$(cd "$root" && git rev-parse HEAD)

LEAN=${LEAN:-lean}
lean_bin=$(command -v "$LEAN") || { echo "LEAN not found: $LEAN" >&2; exit 1; }
lean_bin="$(cd -- "$(dirname -- "$lean_bin")" && pwd)/$(basename -- "$lean_bin")"
wasm_tools=$(command -v wasm-tools) || { echo "wasm-tools not found on PATH" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 not found on PATH" >&2; exit 1; }
command -v "$runtime" >/dev/null || { echo "runtime not found: $runtime" >&2; exit 1; }

work=$(mktemp -d "$out/compare-work.XXXXXX")
lean_prefix=$("$lean_bin" --print-prefix)
lean_runtime_bytes=$(du -sb "$lean_prefix" | cut -f1)

# --- the reference project with a kernel-checked receipt ---------------------
proj="$work/project"
mkdir -p "$proj"
cp "$root/tests/fixtures/trust/Model.lean" "$root/tests/fixtures/trust/Proof.lean" \
   "$root/tests/fixtures/trust/Assumptions.txt" "$proj/"
"$wasm_tools" parse "$root/tests/fixtures/trust/Rollback.wat" -o "$proj/consume.wasm"
"$lean_bin" --version > "$proj/lean-version.txt"

python3 - "$proj" <<'PY'
import hashlib, json, sys
from pathlib import Path
project = Path(sys.argv[1])
sha = lambda name: hashlib.sha256((project / name).read_bytes()).hexdigest()
descriptor = {
    "version": 1, "property_id": "ledger-transitions", "profile": "development",
    "target": "wasm", "target_digest": sha("consume.wasm"),
    "specification_sha256": sha("Model.lean"), "assumptions_sha256": sha("Assumptions.txt"),
    "entrypoints": ["debit"], "functions": [{
        "id": "debit", "operations": [{
            "id": "anchor", "kind": "arithmetic",
            "source": {"path": "consume.wasm", "line": 3, "column": 1},
            "bound": None, "callee": None, "contract": None, "premises": [],
            "dependencies": []}]}],
    "statement_bindings": [
        {"goal_id": "ledger-transitions/wasm/debit/anchor/arithmetic",
         "statement": "rollbackKeeps"}],
}
(project / "descriptor-wasm.json").write_text(json.dumps(descriptor, indent=2) + "\n")
PY

if [ -z "${CLI:-}" ]; then
    (cd "$root" && sh build.sh "$work/bin") > "$work/cli-build.log" 2>&1
    CLI="$work/bin/vialcheck"
fi
CLI="$(cd -- "$(dirname -- "$CLI")" && pwd)/$(basename -- "$CLI")"
test -x "$CLI"

(cd "$proj" && "$lean_bin" --run "$root/lean/Obligations/Generate.lean" \
    descriptor-wasm.json > obligations-wasm.json) \
    || { echo "FAIL: obligation generation" >&2; exit 1; }

"$CLI" proof check --project "$proj" --report obligations-wasm.json \
    --goal "ledger-transitions/wasm/debit/anchor/arithmetic" --statement rollbackKeeps \
    --specification Model.lean --mode manual --assistance human --proof Proof.lean \
    --proof-symbol rollback_projection --lean "$lean_bin" > "$proj/wasm-proof.json" \
    || { cat "$proj/wasm-proof.json" >&2; echo "FAIL: proof check" >&2; exit 1; }
python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); assert r["status"]=="proved" and r["outcome"]["audit"]["kind"]=="proof", r' \
    "$proj/wasm-proof.json" || { echo "FAIL: the receipt is not a kernel-checked proof" >&2; exit 1; }

# --- the trust graph binding the receipt ---------------------------------------
python3 - "$proj" "$lean_bin" <<'PY'
import hashlib, json, sys
from pathlib import Path
project = Path(sys.argv[1])
sha = lambda name: hashlib.sha256((project / name).read_bytes()).hexdigest()
def node(id, kind, label, status, evidence="", deps=()):
    return {"id": id, "kind": kind, "label": label, "status": status,
            "evidence": evidence,
            "evidence_sha256": sha(evidence) if evidence else "",
            "depends_on": list(deps)}
graph = {"version": 1,
         "roots": [{"property_id": "ledger-transitions", "target": "wasm",
                    "artifact": "consume.wasm",
                    "artifact_sha256": sha("consume.wasm"), "node": "wasm.root"}],
         "nodes": [
             node("specification", "specification", "Bound specification",
                  "checked", "Model.lean"),
             node("wasm.root", "artifact", "Compiled rollback dispatch",
                  "checked", "consume.wasm", ("specification", "wasm.proof", "replay.sources", "provider")),
             node("wasm.proof", "proof", "Kernel-checked rollback projection",
                  "proved", "wasm-proof.json", ("specification",)),
             node("replay.sources", "check", "Kernel replay sources",
                  "checked", "Proof.lean", ("specification",)),
             node("provider", "contract", "Assumed provider contract",
                  "assumed", "Assumptions.txt"),
         ]}
(project / "trust.json").write_text(json.dumps(graph, indent=2, sort_keys=True) + "\n")
tools = {"tools": [{"name": "Lean kernel checker", "path": sys.argv[2],
                    "note": "Obtain the pinned Lean release independently with its runtime."}]}
(project / "bundle-tools.json").write_text(json.dumps(tools) + "\n")
PY

# --- the #49 bundle and the #50 portable layer ---------------------------------
bundle="$work/bundle"; portable="$work/portable"
"$CLI" bundle create "$proj" trust.json ledger-transitions wasm "$bundle" \
    > "$out/create.json"
mkdir -p "$bundle/restricted"
cp "$root/tests/fixtures/trust/Proof.lean" "$bundle/restricted/snapshot.secret"
python3 - "$bundle/bundle-excludes.json" <<'PY'
import json, sys
json.dump({"excludes": [{"path": "restricted/snapshot.secret",
                         "reason": "restricted producer snapshot"}]},
          open(sys.argv[1], "w"), indent=2)
PY
"$CLI" bundle portable pack "$bundle" "$bundle/bundle-excludes.json" \
    "$portable" "$revision" > "$out/pack.json"

bundle_bytes=$(du -sb "$portable" | cut -f1)

# Both subprocesses use the exact same recipient entry point and tool paths.
# Put the entire isolated invocation inside the new network namespace.
namespace=$(readlink /proc/self/ns/net)
recipient="$root/experiments/e14/replay-portable.py"
mkdir -p "$work/ordinary" "$work/isolated"
ordinary_exit=0
python3 "$recipient" "$portable" "$CLI" "$lean_bin" "$wasm_tools" \
    "$work/ordinary" ordinary "$namespace" > "$work/ordinary/session.log" 2>&1 || ordinary_exit=$?
isolated_exit=0
if command -v unshare >/dev/null 2>&1 && unshare -rn true > "$work/namespace.log" 2>&1; then
    unshare -rn python3 "$recipient" "$portable" "$CLI" "$lean_bin" "$wasm_tools" \
        "$work/isolated" isolated "$namespace" > "$work/isolated/session.log" 2>&1 || isolated_exit=$?
    isolation=available
else
    isolation=unavailable
    isolated_exit=3
fi

python3 - "$out" "$work" "$bundle_bytes" "$lean_runtime_bytes" "$isolation" \
    "$ordinary_exit" "$isolated_exit" <<'PY'
import json
import sys
from pathlib import Path

out, work = map(Path, sys.argv[1:3])
bundle_bytes, lean_runtime_bytes = map(int, sys.argv[3:5])
isolation, ordinary_exit, isolated_exit = sys.argv[5], int(sys.argv[6]), int(sys.argv[7])

def load_leg(mode, exit_code):
    path = work / mode / "result.json"
    if path.is_file():
        result = json.loads(path.read_text())
    elif mode == "isolated" and isolation == "unavailable":
        path = work / "namespace.log"
        detail = path.read_text().strip() if path.is_file() else "unshare is missing"
        result = {"outcome": "unavailable", "reason": detail or "could not create network namespace"}
    else:
        result = {"outcome": "rejected", "reason": (work / mode / "session.log").read_text().strip()}
    result["exit"] = exit_code
    return result

ordinary = load_leg("ordinary", ordinary_exit)
isolated = load_leg("isolated", isolated_exit)
matched = (
    ordinary_exit == isolated_exit == 0
    and ordinary["outcome"] == isolated["outcome"] == "accepted"
    and ordinary["input_sha256"] == isolated["input_sha256"]
    and ordinary["network_namespace"] != isolated["network_namespace"]
    and isolated["interfaces"] == ["lo"]
)
status = "measured" if matched else ("unavailable" if isolation == "unavailable" else "failed")
comparison = {
    "status": status,
    "input": "portable WASM reference bundle with a kernel-checked receipt",
    "ordinary_leg": ordinary,
    "isolated_leg": isolated,
    "legs_match": matched,
    "portable_bundle_bytes": bundle_bytes,
    "external_lean_installation_bytes": lean_runtime_bytes,
    "lean_runtime_supplied_by_host": True,
    "isolated_network_fetch": False if matched else None,
    "evidence_directory": work.name,
}
inv_path = out / "inventory.json"
inventory = json.loads(inv_path.read_text(encoding="utf-8"))
inventory["comparison_to_portable_mode"] = comparison
if matched:
    inventory["blockers"] = [b for b in inventory["blockers"] if "portable replay comparison" not in b]
inv_path.write_text(json.dumps(inventory, indent=2, sort_keys=True) + "\n", encoding="utf-8")
(out / "comparison.json").write_text(json.dumps(comparison, indent=2, sort_keys=True) + "\n",
                                     encoding="utf-8")
print("portable comparison:", status)
sys.exit(0 if matched else 3 if isolation == "unavailable" else 1)
PY
