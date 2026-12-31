#!/usr/bin/env bash
# Public acceptance entry point for issue #36 (transitive invalidation and
# reuse explanations). Takes inputs from the clean checkout and documented
# prerequisites. Uses an isolated output directory. Returns zero only when
# every expected result, including each negative control, matches.
#
# Prerequisites: blood, wasm-tools (CLI build), Lean 4 (LEAN, default
# `lean`), python3. The obligation cache needs no paired capture tools.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"

LEAN=${LEAN:-lean}

command -v blood >/dev/null || { echo "blood not found in PATH" >&2; exit 1; }
command -v wasm-tools >/dev/null || { echo "wasm-tools not found in PATH" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 not found in PATH" >&2; exit 1; }
command -v "$LEAN" >/dev/null || { echo "LEAN executable not found: $LEAN" >&2; exit 1; }

out=$(mktemp -d "${TMPDIR:-/tmp}/vialcheck-e36-test.XXXXXX")
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$ROOT/build.sh" "$out" >"$out/build.log" 2>&1
cli="$out/vialcheck"

fail() { echo "e36: FAIL $1" >&2; exit 1; }

# Fixture project: the diamond dependency (root premise -> left and right
# -> top) with a disjoint function, its approved specification and the
# descriptor. The seed edits live in this verifier; the repair is the
# program side only.
project="$out/project"
mkdir -p "$project"
cp "$ROOT/tests/fixtures/invalidate/GoalSpec.lean" "$project/"
python3 - "$ROOT" "$project" <<'PY'
import json, shutil, sys
from pathlib import Path
root, project = Path(sys.argv[1]), Path(sys.argv[2])
descriptor = json.loads((root / "tests/fixtures/invalidate/descriptor.json").read_text())
for b in descriptor["statement_bindings"]:
    b["statement"] = {"left": "leafRegular"}.get(b["goal_id"].split("/")[2].split(".")[-1], b["statement"])
(project / "descriptor.json").write_text(json.dumps(descriptor))
shutil.copy(root / "tests/fixtures/invalidate/program.blood", project / "program.blood")
PY

# The Lean tool identity enters the cache claims: a byte-identical
# non-executable copy serves hits without running the driver.
lean_ro="$out/lean-ro"
cp "$LEAN" "$lean_ro"
chmod 644 "$lean_ro"
lean_wrapper="$out/lean-wrapper.sh"
{ echo "#!/bin/sh"; echo "exec $LEAN \"\$@\""; } > "$lean_wrapper"
chmod 755 "$lean_wrapper"

gen() {
    "$LEAN" --run "$ROOT/lean/Obligations/Generate.lean" "$project/descriptor.json" \
        > "$project/obligations.json" 2>"$out/gen.err" || { cat "$out/gen.err" >&2; fail "obligation generation"; }
}

check() { # goal statement lean -> exit code
    (cd "$project" && "$cli" proof check --project . --report obligations.json \
        --goal "$1" --statement "$2" --specification GoalSpec.lean --lean "$3")
}

goals_of() {
    python3 - "$project/obligations.json" <<'PY'
import json, sys
report = json.load(open(sys.argv[1]))
for g in report["goals"]:
    fn = g["id"].split("/")[2].split(".")[-1]
    print(fn, g["id"], g["statement"])
PY
}

digests() { # print fn -> status map from broken-lean probes (0 served, 2 invalidated)
    python3 - "$cli" "$project" "$lean_ro" <<'PY'
import json, subprocess, sys
cli, project, lean_ro = sys.argv[1], sys.argv[2], sys.argv[3]
out = {}
for g in json.load(open(project + "/obligations.json"))["goals"]:
    fn = g["id"].split("/")[2].split(".")[-1]
    proc = subprocess.run([cli, "proof", "check", "--project", project, "--report", "obligations.json",
                           "--goal", g["id"], "--statement", g["statement"],
                           "--specification", "GoalSpec.lean", "--lean", lean_ro],
                          capture_output=True, text=True, timeout=300)
    out[fn] = proc.returncode
print(json.dumps(out))
PY
}

# Stage 1: cold run publishes all five goals (diamond + disjoint).
gen
cold_ok=0
while read -r fn goal statement; do
    rc=0
    check "$goal" "$statement" "$LEAN" >"$out/cold-$fn.json" || rc=$?
    [ "$rc" -eq 0 ] || fail "cold check failed for $fn (exit $rc)"
done < <(goals_of)
counts=$("$cli" cache report --project "$project" | python3 -c 'import json,sys; print(json.load(sys.stdin)["counts"]["obligation"])')
[ "$counts" -eq 5 ] || fail "expected 5 cached obligations, got $counts"
echo "cold run: five goals published"

# Stage 2: every goal is served without Lean on the unchanged inputs.
served=$(digests)
python3 -c '
import json, sys
served = json.loads(sys.argv[1])
expected = {"top": 0, "left": 0, "right": 0, "root": 0, "disjoint": 0}
assert served == expected, served
' "$served" || fail "the unchanged run did not serve every goal from cache"
echo "reuse: all five served after restart"

# Stage 3: the indirect premise edit invalidates the diamond and preserves
# the disjoint function.
python3 - "$project/descriptor.json" <<'PY'
import json, sys
from pathlib import Path
d = json.loads(Path(sys.argv[1]).read_text())
for f in d["functions"]:
    if f["id"] == "qualify_fixture.root":
        for op in f["operations"]:
            op["premises"] = ["P1", "P3"]
Path(sys.argv[1]).write_text(json.dumps(d))
PY
gen
served=$(digests)
python3 -c '
import json, sys
served = json.loads(sys.argv[1])
expected = {"top": 2, "left": 2, "right": 2, "root": 2, "disjoint": 0}
assert served == expected, served
' "$served" || fail "the indirect premise edit did not invalidate exactly the diamond"
echo "diamond: indirect premise edit invalidates top/left/right/root; disjoint survives"

# Stage 4: the chain explanations name both diamond branches.
"$cli" cache explain --project "$project" --report "$project/obligations.json" \
    --goal "invalidate/source/qualify_fixture.top/combine/arithmetic" --lean "$LEAN" \
    >"$out/explain-top.json"
python3 - "$out/explain-top.json" <<'PY'
import json, sys
report = json.load(open(sys.argv[1]))
invalidated = [e for e in report["entries"] if e["status"] == "invalidated"]
assert invalidated, report
chains = [tuple(c) for e in invalidated for c in e["chains"]]
assert len(chains) == 2, chains
for chain in chains:
    assert chain[0].endswith("top/combine/arithmetic"), chain
    assert chain[-1].endswith("root/premise/arithmetic"), chain
    assert len(chain) == 3, chain
changed = {c for e in invalidated for c in e["changed"]}
assert any(c.endswith("root/premise/arithmetic") for c in changed), changed
PY
echo "explain: both diamond branches explained to the edited premise"

# Stage 5: recompute; the rebuilt entries serve again.
while read -r fn goal statement; do
    rc=0
    check "$goal" "$statement" "$LEAN" >"$out/recompute-$fn.json" || rc=$?
    [ "$rc" -eq 0 ] || fail "recompute failed for $fn"
done < <(goals_of)
served=$(digests)
python3 -c '
import json, sys
served = json.loads(sys.argv[1])
assert all(v == 0 for v in served.values()), served
' "$served" || fail "the recomputed entries do not serve"

# Stage 6: the leaf edit invalidates the leaf and its dependent only.
python3 - "$project/descriptor.json" <<'PY'
import json, sys
from pathlib import Path
d = json.loads(Path(sys.argv[1]).read_text())
for b in d["statement_bindings"]:
    if "left/step" in b["goal_id"]:
        b["statement"] = "rootRegular" if b["statement"] == "leafRegular" else "leafRegular"
Path(sys.argv[1]).write_text(json.dumps(d))
PY
gen
served=$(digests)
python3 -c '
import json, sys
served = json.loads(sys.argv[1])
expected = {"top": 2, "left": 2, "right": 0, "root": 0, "disjoint": 0}
assert served == expected, served
' "$served" || fail "the leaf edit did not invalidate exactly leaf and top"
while read -r fn goal statement; do
    rc=0
    check "$goal" "$statement" "$LEAN" >"$out/leaf-$fn.json" || rc=$?
    [ "$rc" -eq 0 ] || fail "leaf recompute failed for $fn"
done < <(goals_of)
echo "leaf edit: leaf and top invalidated; right, root and disjoint preserved"

# Stage 7: the tool identity edit invalidates every obligation.
served=$(digests)  # warm the current identity first (no-op)
served=$(python3 - "$cli" "$project" "$lean_wrapper" <<'PY'
import json, subprocess, sys
cli, project, wrapper = sys.argv[1], sys.argv[2], sys.argv[3]
# Recompute once under the wrapper so the cache holds the wrapper identity.
for g in json.load(open(project + "/obligations.json"))["goals"]:
    rc = subprocess.run([cli, "proof", "check", "--project", project, "--report", "obligations.json",
                         "--goal", g["id"], "--statement", g["statement"],
                         "--specification", "GoalSpec.lean", "--lean", wrapper],
                        capture_output=True, text=True, timeout=300).returncode
    assert rc == 0, g["id"]
# A byte-identical non-executable wrapper copy carries the same identity.
import shutil, os
ro = project + "/wrapper-ro.sh"
shutil.copy(wrapper, ro)
os.chmod(ro, 0o644)
out = {}
for g in json.load(open(project + "/obligations.json"))["goals"]:
    rc = subprocess.run([cli, "proof", "check", "--project", project, "--report", "obligations.json",
                         "--goal", g["id"], "--statement", g["statement"],
                         "--specification", "GoalSpec.lean", "--lean", ro],
                        capture_output=True, text=True, timeout=300).returncode
    out[g["id"].split("/")[2].split(".")[-1]] = rc
# Now swap the wrapper body (a new tool identity) and probe through a
# byte-identical copy of the new wrapper.
with open(wrapper, "a") as fh:
    fh.write(": identity change\n")
shutil.copy(wrapper, ro)
os.chmod(ro, 0o644)
out2 = {}
for g in json.load(open(project + "/obligations.json"))["goals"]:
    rc = subprocess.run([cli, "proof", "check", "--project", project, "--report", "obligations.json",
                         "--goal", g["id"], "--statement", g["statement"],
                         "--specification", "GoalSpec.lean", "--lean", ro],
                        capture_output=True, text=True, timeout=300).returncode
    out2[g["id"].split("/")[2].split(".")[-1]] = rc
print(json.dumps({"before": out, "after": out2}))
PY
)
python3 -c '
import json, sys
r = json.loads(sys.argv[1])
assert all(v == 0 for v in r["before"].values()), r["before"]
assert all(v == 2 for v in r["after"].values()), r["after"]
' "$served" || fail "the tool identity edit did not invalidate every obligation"
echo "tool identity: every obligation invalidated by the changed tool"

# Stage 8: an unresolvable dependency forces conservative recomputation.
python3 - "$project/descriptor.json" <<'PY'
import json, sys
from pathlib import Path
d = json.loads(Path(sys.argv[1]).read_text())
for f in d["functions"]:
    if f["id"] == "qualify_fixture.top":
        for op in f["operations"]:
            op["dependencies"].append("external:mystery")
Path(sys.argv[1]).write_text(json.dumps(d))
PY
gen
served=$(digests)
python3 -c '
import json, sys
served = json.loads(sys.argv[1])
assert served["top"] == 2, served
assert served["disjoint"] == 0 and served["left"] == 0 and served["right"] == 0, served
' "$served" || fail "unknown scope did not force conservative recomputation"
"$cli" cache status --project "$project" --report "$project/obligations.json" --lean "$LEAN" \
    >"$out/status-unknown.json"
python3 - "$out/status-unknown.json" <<'PY'
import json, sys
report = json.load(open(sys.argv[1]))
top = [e for e in report["entries"] if e["goal_id"].endswith("top/combine/arithmetic")]
assert any(e["status"] == "unknown" for e in top), top
PY
echo "unknown scope: affected goal recomputed conservatively, others served"

# Stage 9: the unknown edge is restored; every goal then has a serving
# entry, and a run without cache agrees with the cached verdicts.
python3 - "$project/descriptor.json" <<'PY'
import json, sys
from pathlib import Path
d = json.loads(Path(sys.argv[1]).read_text())
for f in d["functions"]:
    if f["id"] == "qualify_fixture.top":
        for op in f["operations"]:
            op["dependencies"] = [x for x in op["dependencies"] if not x.startswith("external:")]
Path(sys.argv[1]).write_text(json.dumps(d))
PY
gen
while read -r fn goal statement; do
    rc=0
    check "$goal" "$statement" "$LEAN" >"$out/restore-$fn.json" || rc=$?
    [ "$rc" -eq 0 ] || fail "restore recompute failed for $fn"
done < <(goals_of)
while read -r fn goal statement; do
    rc=0
    check "$goal" "$statement" "$LEAN" >"$out/unknown-$fn.json" || rc=$?
    [ "$rc" -eq 0 ] || fail "conservative recompute failed for $fn"
done < <(goals_of)
"$cli" cache status --project "$project" --report "$project/obligations.json" --lean "$LEAN" \
    >"$out/status-final.json"
python3 - "$out/status-final.json" <<'PY'
import json, sys
report = json.load(open(sys.argv[1]))
by_goal = {}
for e in report["entries"]:
    if e["kind"] != "obligation":
        continue
    by_goal.setdefault(e["goal_id"], []).append(e["status"])
# Superseded entries stay retained for their explanations; every goal must
# have at least one serving (valid) entry at the current inputs.
for goal_id, statuses in by_goal.items():
    assert "valid" in statuses, (goal_id, statuses)
PY
echo "status: every obligation entry valid after recomputation"

# Stage 10: a run without cache agrees with the cached verdicts, and a
# disposable fixture with a removed dependency edge keeps the clean-run
# agreement.
disposable="$out/disposable"
cp -R "$project" "$disposable"
python3 - "$disposable/descriptor.json" <<'PY'
import json, sys
from pathlib import Path
d = json.loads(Path(sys.argv[1]).read_text())
for f in d["functions"]:
    if f["id"] == "qualify_fixture.top":
        for op in f["operations"]:
            op["dependencies"] = [x for x in op["dependencies"] if not x.startswith("goal:invalidate/source/qualify_fixture.left")]
Path(sys.argv[1]).write_text(json.dumps(d))
PY
"$LEAN" --run "$ROOT/lean/Obligations/Generate.lean" "$disposable/descriptor.json" \
    > "$disposable/obligations.json"
while read -r fn goal statement; do
    rc=0
    (cd "$disposable" && "$cli" proof check --project . --report obligations.json \
        --goal "$goal" --statement "$statement" --specification GoalSpec.lean --lean "$LEAN") \
        >"$out/disposable-$fn.json" || rc=$?
    [ "$rc" -eq 0 ] || fail "edge-removed clean run failed for $fn"
    nrc=0
    (cd "$disposable" && "$cli" proof check --project . --report obligations.json \
        --goal "$goal" --statement "$statement" --specification GoalSpec.lean --lean "$LEAN" \
        --no-cache) >"$out/nocache-$fn.json" || nrc=$?
    [ "$nrc" -eq "$rc" ] || fail "no-cache verdict differs from the cached run for $fn"
done < <(goals_of "$disposable")
echo "clean agreement: cached, no-cache and edge-removed verdicts agree"

echo "INVALIDATION AND REUSE VERIFIED"
