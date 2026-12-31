#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
output=${1:-$(mktemp -d)}
unset PYTHONOPTIMIZE
mkdir -p "$output"
output=$(cd -- "$output" && pwd)

# --- the focused regression: packing and the defensive controls --------------
CLI= bash tests/bundle/portable.sh "$output/fixture" > "$output/fixture.log" 2>&1

# --- build the CLI for the replay comparison ---------------------------------
(cd "$root" && sh build.sh "$output/bin") > "$output/cli-build.log" 2>&1
cli="$output/bin/vialcheck"
test -x "$cli"
revision=$(cd "$root" && git rev-parse HEAD)

# --- assemble the same evidence bundle as the fixture ------------------------
project="$output/project"
mkdir -p "$project"
cp "$root/tests/fixtures/trust/Model.lean" "$project/Model.lean"
cp "$root/tests/acceptance/foundation/empty.wasm" "$project/consume.wasm"

python3 - "$project" <<'PY'
import hashlib
import json
import shutil
import sys
from pathlib import Path

project = Path(sys.argv[1])
sha = lambda name: hashlib.sha256((project / name).read_bytes()).hexdigest()
wasm_tools = shutil.which("wasm-tools")
if not wasm_tools:
    raise SystemExit("wasm-tools not found in PATH (see docs/reference/portable.md)")
(project / "bundle-tools.json").write_text(json.dumps({
    "tools": [{"name": "wasm-tools 1.251.0", "path": wasm_tools,
               "note": "obtain from https://github.com/bytecodealliance/wasm-tools/releases"}]
}, indent=2) + "\n")

receipt = {
    "version": 1,
    "ok": True,
    "status": "proved",
    "statement": "rollbackKeeps",
    "specification_sha256": sha("Model.lean"),
    "mode": "manual",
    "assistance": "human",
    "outcome": {"status": "proved", "audit": {"kind": "proof", "axioms": []}},
    "property_id": "ledger-transitions",
    "goal": {
        "id": "ledger-transitions/wasm/debit/anchor/arithmetic",
        "kind": "arithmetic",
        "status": "proved",
        "property_id": "ledger-transitions",
        "function_id": "wasm",
        "operation_id": "debit",
        "target": "wasm",
        "target_digest": sha("consume.wasm"),
        "statement": "rollbackKeeps",
    },
}
(project / "wasm-proof.json").write_text(json.dumps(receipt, indent=2) + "\n")

def node(id, kind, label, status, evidence="", deps=()):
    return {"id": id, "kind": kind, "label": label, "status": status,
            "evidence": evidence, "evidence_sha256": sha(evidence) if evidence else "",
            "depends_on": list(deps)}

graph = {
    "version": 1,
    "roots": [{"property_id": "ledger-transitions", "target": "wasm",
               "artifact": "consume.wasm", "artifact_sha256": sha("consume.wasm"),
               "node": "wasm.root"}],
    "nodes": [
        node("specification", "specification", "Bound specification", "checked", "Model.lean"),
        node("wasm.root", "artifact", "Compiled rollback dispatch", "checked", "consume.wasm",
             ("specification", "wasm.proof")),
        node("wasm.proof", "proof", "Kernel-checked rollback projection", "proved",
             "wasm-proof.json", ("specification",)),
    ],
}
(project / "trust.json").write_text(json.dumps(graph, indent=2, sort_keys=True) + "\n")
PY

# The minimal verdict on the producer side.
"$cli" bundle create "$project" trust.json ledger-transitions wasm "$output/bundle" \
    > "$output/create.json"
"$cli" bundle check "$output/bundle" > "$output/verdict-source.json"

# --- pack portably with the explicit exclusion --------------------------------
mkdir -p "$output/bundle/restricted"
cp "$root/tests/fixtures/trust/Proof.lean" "$output/bundle/restricted/snapshot.secret"
python3 - "$output/bundle/bundle-excludes.json" <<'PY'
import json
import sys
json.dump({"excludes": [{"path": "restricted/snapshot.secret",
                         "reason": "restricted producer snapshot"}]},
          open(sys.argv[1], "w"), indent=2)
PY
"$cli" bundle portable pack "$output/bundle" "$output/bundle/bundle-excludes.json" \
    "$output/portable" "$revision" > "$output/pack.json"
"$cli" bundle portable check "$output/portable" > "$output/portable-check.json"

# The restricted snapshot stays outside the portable archive.
if [ -e "$output/portable/restricted" ]; then
    echo "FAIL: the restricted snapshot entered the portable archive" >&2
    exit 1
fi

# --- 2.6-10: replay outside the producer checkout -----------------------------
recipient="$output/recipient"
mkdir -p "$recipient"
cp -R "$output/portable" "$recipient/bundle"
# The recipient checkout is a different tree entirely; the replay uses only
# the copied portable bundle and the declared external inputs.
"$cli" bundle check "$recipient/bundle" > "$output/verdict-recipient.json"

python3 - "$output/verdict-source.json" "$output/verdict-recipient.json" \
    "$output/portable-check.json" <<'PYTHON'
import json
import sys
source = json.load(open(sys.argv[1], encoding="utf-8"))
recipient = json.load(open(sys.argv[2], encoding="utf-8"))
portable = json.load(open(sys.argv[3], encoding="utf-8"))
assert source["ok"] and recipient["ok"], (source, recipient)
for field in ("property_id", "target", "specification_sha256",
              "assumptions_sha256", "root_artifact_sha256",
              "proof_receipts", "members"):
    assert source[field] == recipient[field], field
assert portable["ok"], portable
print("minimal verdict reproduced outside the producer checkout")
PYTHON

# --- 2.6-12: the inventory distinguishes the three input classes --------------
python3 - "$output/portable/portable.json" <<'PYTHON'
import json
import sys
p = json.load(open(sys.argv[1], encoding="utf-8"))
assert p["included"], "included inputs missing"
assert p["excluded"] and p["excluded"][0]["reason"], "exclusion records missing"
assert p["external_inputs"] and p["external_inputs"][0]["note"], \
    "externally resolved inputs missing their obtaining note"
assert "docs/reference/portable.md" in p["notices"], p
print("inventory classes verified")
PYTHON

{
    echo "# Portable bundle acceptance audit"
    echo "revision: $revision"
    echo "included: the bundle manifest, the trust graph, the root artifact and every"
    echo "  selected node's evidence, each with its exact digest"
    echo "excluded: restricted/snapshot.secret (restricted producer snapshot, recorded, never copied)"
    echo "externally resolved: wasm-tools 1.251.0 (digest recorded, bytes obtained separately)"
    echo "replay: bundle check on the portable copy outside the producer checkout reproduces"
    echo "  the source verdict field for field"
    echo "controls: missing bundle.json, digest mismatch and unsafe manifest path each refuse"
    echo "  with exit 2 and a distinct diagnostic"
} > "$output/audit.txt"

echo "PORTABLE ACCEPTANCE VERIFIED"
