#!/usr/bin/env bash
set -euo pipefail

# Focused regression for the portable proof bundle layer (issue 50): build a
# synthetic but internally consistent evidence bundle, pack it portably with
# an explicit exclusion, and require the defensive checks to refuse a
# missing mandatory file, a digest mismatch and an unsafe manifest path.
#
# Prerequisites: blood 0.0.26 on PATH with BLOOD_STD_STORE set, python3.

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)
CLI=${CLI:-}
out=${1:-$(mktemp -d)}
mkdir -p "$out"
out=$(cd -- "$out" && pwd)
unset PYTHONOPTIMIZE

if [ -z "$CLI" ]; then
    (cd "$ROOT" && sh build.sh "$out/bin")
    CLI="$out/bin/vialcheck"
fi
test -x "$CLI"

fail() {
    echo "FAIL: $1" >&2
    exit 1
}

revision=$(cd "$ROOT" && git rev-parse HEAD)

# --- synthetic but internally consistent evidence project --------------------
project="$out/project"
mkdir -p "$project"
cp "$ROOT/tests/fixtures/trust/Model.lean" "$project/Model.lean"
cp "$ROOT/tests/acceptance/foundation/empty.wasm" "$project/consume.wasm"

python3 - "$project" <<'PY'
import hashlib
import json
import sys
from pathlib import Path

project = Path(sys.argv[1])
sha = lambda name: hashlib.sha256((project / name).read_bytes()).hexdigest()

import shutil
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

# --- the issue 49 bundle -------------------------------------------------------
"$CLI" bundle create "$project" trust.json ledger-transitions wasm "$out/bundle" \
    > "$out/create.json" || { cat "$out/create.json" >&2; fail "bundle create"; }

# The restricted snapshot must never enter the portable archive: it is not a
# bundle member, and pack records it as explicitly excluded.
mkdir -p "$out/bundle/restricted"
cp "$ROOT/tests/fixtures/trust/Proof.lean" "$out/bundle/restricted/snapshot.secret"
python3 - "$out/bundle/bundle-excludes.json" <<'PY'
import json
import sys
excludes = {"excludes": [{"path": "restricted/snapshot.secret",
                          "reason": "restricted producer snapshot"}]}
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    json.dump(excludes, handle, indent=2)
PY

# --- pack and check the portable layer ----------------------------------------
"$CLI" bundle portable pack "$out/bundle" "$out/bundle/bundle-excludes.json" \
    "$out/portable" "$revision" > "$out/pack.json" \
    || { cat "$out/pack.json" >&2; fail "portable pack"; }
"$CLI" bundle portable check "$out/portable" > "$out/portable-check.json" \
    || { cat "$out/portable-check.json" >&2; fail "portable check"; }

# The restricted snapshot stays outside the portable archive.
if [ -e "$out/portable/restricted" ]; then
    fail "the restricted snapshot entered the portable archive"
fi
python3 - "$out/portable/portable.json" <<'PY'
import json
import sys
p = json.load(open(sys.argv[1], encoding="utf-8"))
assert p["interface"] == "vialcheck.bundle.portable.v1", p
excluded = [e["path"] for e in p["excluded"]]
assert "restricted/snapshot.secret" in excluded, p
assert all(e["present"] for e in p["excluded"]), p
assert p["external_inputs"], "the declared external inputs are missing"
assert all(e["digest"] for e in p["external_inputs"]), p
included = [e["stored"] for e in p["included"]]
assert "bundle.json" in included, p
assert any("wasm-proof.json" in stored for stored in included), p
print("portable manifest verified")
PY

# The minimal verdict is reproduced from the portable directory alone.
"$CLI" bundle check "$out/portable" > "$out/check-portable.json" \
    || { cat "$out/check-portable.json" >&2; fail "bundle check on the portable directory"; }
python3 - "$out/portable-check.json" <<'PY'
import json
import sys
report = json.load(open(sys.argv[1], encoding="utf-8"))
assert report["ok"] and report["included_count"] > 0, report
PY

# --- defensive controls ---------------------------------------------------------
# Keep all bytes and the source manifest intact for both inventory controls.
cp -R "$out/portable" "$out/truncated-inventory"
: > "$out/truncated-inventory/SHA256SUMS"
status=0
"$CLI" bundle portable check "$out/truncated-inventory" > "$out/truncated-inventory.json" 2>&1 || status=$?
test "$status" -eq 2 || fail "truncated SHA256SUMS was not refused with exit 2"
grep -Fq 'SHA256SUMS does not match the complete portable inventory' "$out/truncated-inventory.json" \
    || fail "the truncated-inventory diagnostic is not specific"

cp -R "$out/portable" "$out/omitted-member-declaration"
python3 - "$out/omitted-member-declaration" <<'PYTHON'
import json
import sys
from pathlib import Path

directory = Path(sys.argv[1])
path = directory / "portable.json"
manifest = json.loads(path.read_text(encoding="utf-8"))
removed = manifest["included"].pop()
assert (directory / removed["stored"]).is_file(), removed
path.write_text(json.dumps(manifest), encoding="utf-8")
(directory / "SHA256SUMS").write_text(
    "".join(f"{e['sha256']}  {e['stored']}\n" for e in manifest["included"]),
    encoding="utf-8",
)
PYTHON
status=0
"$CLI" bundle portable check "$out/omitted-member-declaration" > "$out/omitted-member-declaration.json" 2>&1 || status=$?
test "$status" -eq 2 || fail "omitted member declaration was not refused with exit 2"
grep -Fq 'the portable inventory does not cover the source bundle members' "$out/omitted-member-declaration.json" \
    || fail "the omitted-member diagnostic is not specific"


# A missing mandatory file.
rm "$out/portable/bundle.json"
status=0
"$CLI" bundle portable check "$out/portable" > "$out/missing.json" 2>&1 || status=$?
test "$status" -eq 2 || fail "missing bundle.json was not refused with exit 2"
grep -q 'mandatory file missing: bundle.json' "$out/missing.json" \
    || fail "the missing-file diagnostic is not specific"

# A digest mismatch.
mkdir -p "$out/mismatch"
cp -R "$out/bundle" "$out/mismatch/bundle"
python3 - "$out/mismatch/bundle/bundle-excludes.json" <<'PY'
import json
import sys
json.dump({"excludes": []}, open(sys.argv[1], "w"), indent=2)
PY
mkdir -p "$out/mismatch/portable"
"$CLI" bundle portable pack "$out/mismatch/bundle" "$out/mismatch/bundle/bundle-excludes.json" \
    "$out/mismatch/portable" "$revision" > /dev/null
proof_member=$(python3 -c 'import json,sys; p=json.load(open(sys.argv[1])); print([e["stored"] for e in p["included"] if "wasm-proof.json" in e["stored"]][0])' "$out/mismatch/portable/portable.json")
printf 'x' >> "$out/mismatch/portable/$proof_member"
status=0
"$CLI" bundle portable check "$out/mismatch/portable" > "$out/mismatch.json" 2>&1 || status=$?
test "$status" -eq 2 || fail "a digest mismatch was not refused with exit 2"
grep -q 'digest mismatch' "$out/mismatch.json" || fail "the mismatch diagnostic is not specific"

# An unsafe manifest path.
mkdir -p "$out/unsafe/portable"
cp "$out/bundle/bundle.json" "$out/unsafe/portable/bundle.json" 2>/dev/null || true
python3 - "$out/unsafe/portable/portable.json" <<'PY'
import json
import sys
p = {
    "version": 1,
    "interface": "vialcheck.bundle.portable.v1",
    "property_id": "ledger-transitions",
    "target": "wasm",
    "source_bundle_sha256": "0" * 64,
    "producer_revision": "0" * 40,
    "included": [{"stored": "../escape", "role": "escape", "sha256": "0" * 64}],
    "excluded": [],
    "external_inputs": [],
    "notices": "",
}
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    json.dump(p, handle, indent=2)
PY
status=0
"$CLI" bundle portable check "$out/unsafe/portable" > "$out/unsafe.json" 2>&1 || status=$?
test "$status" -eq 2 || fail "an unsafe manifest path was not refused with exit 2"
grep -q 'unsafe path' "$out/unsafe.json" || fail "the unsafe-path diagnostic is not specific"

echo "PORTABLE BUNDLE REGRESSION VERIFIED"
