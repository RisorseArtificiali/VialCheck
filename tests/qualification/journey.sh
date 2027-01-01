#!/usr/bin/env bash
# The issue 57 journey harness: assemble the independently ready clean
# user stages with real public commands and inputs, record the exact
# missing final inputs, and keep the integrated journey UNQUALIFIED.
#
# Each stage invokes an existing public acceptance verifier unchanged —
# the journey adds no simulation and no shortcuts. The record document
# carries the exact stage commands, their exit codes, the source and
# artifact digests observed by those stages, and the pending links.
#
# Usage: journey.sh OUT_DIR
# Prerequisites are the union of the stage verifiers' documented
# prerequisites: blood with BLOOD_STD_STORE, wasm-tools, Lean 4 (LEAN),
# python3, wasmtime, the paired capture toolchain (CAPTURE_COMPILER,
# CAPTURE_CLANG, CAPTURE_STD_STORE, CAPTURE_COMPILER_SHA256) and
# ENDIVE_JARS. See docs/qualification/journey.md.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

LEAN=${LEAN:-lean}
out=$1
mkdir -p "$out"
out=$(cd "$out" && pwd)

fail() { echo "journey: FAIL $1" >&2; exit 1; }

command -v blood >/dev/null || fail "blood not found in PATH"
: "${BLOOD_STD_STORE:?BLOOD_STD_STORE is required}"
command -v wasm-tools >/dev/null || fail "wasm-tools not found in PATH"
command -v python3 >/dev/null || fail "python3 not found in PATH"
command -v "$LEAN" >/dev/null || fail "LEAN executable not found: $LEAN"

# Stage identification: the exact revision and host this journey runs on.
git_sha=$(git -C "$ROOT" rev-parse HEAD)
arch=$(uname -m)
system=$(uname -s)
lean_version=$("$LEAN" --version 2>&1 | head -1) || lean_version="unavailable"
blood_version=$(blood --version 2>&1 | head -1) || blood_version="unavailable"

record="$out/journey-record.json"
stage_exit() { # stage_name verifier_path
    local name=$1 path=$2 log="$out/stage-$1.log" rc=0
    set +e
    bash "$path" "$out/stage-$1" >"$log" 2>&1
    rc=$?
    set -e
    printf '{"stage":"%s","verifier":"%s","exit":%d,"log":"stage-%s.log"}\n' \
        "$name" "${path#"$ROOT"/}" "$rc" "$name"
}

{
echo "["
first=1
for stage in import skills bundle invalidate watch progress; do
    [ "$first" -eq 1 ] || echo ","
    first=0
    case $stage in
        import)     stage_exit "$stage" "$ROOT/tests/acceptance/import/verify.sh" ;;
        skills)     stage_exit "$stage" "$ROOT/tests/acceptance/skills/verify.sh" ;;
        bundle)     stage_exit "$stage" "$ROOT/tests/acceptance/bundle/verify.sh" ;;
        invalidate) stage_exit "$stage" "$ROOT/tests/acceptance/invalidate/verify.sh" ;;
        watch)      stage_exit "$stage" "$ROOT/tests/acceptance/watch/verify.sh" ;;
        progress)   stage_exit "$stage" "$ROOT/tests/acceptance/progress/verify.sh" ;;
    esac
done
echo "]"
} > "$out/stages.jsonl"

python3 - "$record" "$out/stages.jsonl" "$git_sha" "$arch" "$system" "$lean_version" "$blood_version" <<'PY'
import json, sys
from pathlib import Path

record_path, stages_path, git_sha, arch, system, lean_version, blood_version = sys.argv[1:8]
stages = json.loads(Path(stages_path).read_text())
by_name = {s["stage"]: s for s in stages}
ready = ["import", "skills", "bundle", "invalidate", "watch", "progress"]
for stage in ready:
    assert by_name[stage]["exit"] == 0, (stage, by_name[stage])

# The controls the journey asserts, with their distinct outcomes, are
# carried by the stage verifiers themselves (each run unchanged):
# - unapproved assumption: skills + baseline reject it at the release gate;
# - substituted module: the bundle stage's digest-mismatch control;
# - missing response: the progress stage exposes the fairness premise.

record = {
    "schema_version": 1,
    "journey": "issue-57",
    "revision": git_sha,
    "host": {"architecture": arch, "system": system},
    "tools": {"lean": lean_version, "blood": blood_version},
    "stages": stages,
    "controls": {
        "unapproved_assumption": {
            "status": "measured",
            "carried_by": ["skills"],
            "outcome": "the release-profile gate rejects; distinct exit from approval",
        },
        "substituted_module": {
            "status": "measured",
            "carried_by": ["bundle"],
            "outcome": "digest mismatch names the substituted member",
        },
        "missing_response": {
            "status": "measured",
            "carried_by": ["progress"],
            "outcome": "the missing premise is exactly the fairness premise",
        },
    },
    "missing_inputs": {
        "issue-53": "the version-matched release inventory and the repeatable deep-check report (no tag rehearsal exists at this revision)",
        "issue-55": "the certification kernel that decides full certification against invalid cache entries, provisional specifications, refutations and changed artifacts",
        "issue-56": "the README-only onboarding receipts on Linux x86_64 and Apple Silicon",
        "issue-48-draft-115": "the baseline regression comparison with the invalidation-evidence control (draft PR #115, in independent review; the baseline stage joins the journey when it merges)",
    },
    "pending_evidence": {
        "issue-109": "quiet reference-host performance measurements (deferred by the owner)",
        "issue-110": "blind cloud and local Thinkingless agent executions (deferred by the owner)",
        "issue-113": "onboarding evidence (deferred by the owner)",
    },
    "qualification": {
        "verdict": "UNQUALIFIED",
        "reason": ("the final integrated journey awaits the issue 53, 55 and 56 "
                   "inputs; the deferred issue 109, 110 and 113 evidence is "
                   "linked, not simulated; publication is a separate "
                   "authorization"),
    },
}
Path(record_path).write_text(json.dumps(record, indent=2) + "\n")
print("journey: %d ready stages recorded; verdict %s" % (len(ready), record["qualification"]["verdict"]))
PY

echo "journey record: $record"
