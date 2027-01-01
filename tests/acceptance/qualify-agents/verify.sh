#!/usr/bin/env bash
# Public acceptance entry point for issue #45 (qualification fixture and
# reproducible protocol for independent cloud and local agent repairs).
# Takes inputs from the clean checkout and documented prerequisites. Uses an
# isolated output directory. Returns zero only when every expected result,
# including each negative control, matches.
#
# This script is a coordinator-side tool: it holds the seed recipe, the
# healthy fixture and the pinned digests, and it is never copied into a
# blind bundle. The blind bundles contain only the seeded program, the
# approved inputs, the public tools and a behavior check without any seed
# recipe, healthy source or fix.
#
# Prerequisites: blood, wasm-tools, Lean 4 (LEAN, default `lean`), python3,
# and for the behavior checks a paired compiler, Clang and standard store
# via CAPTURE_COMPILER, CAPTURE_CLANG, CAPTURE_STD_STORE (see
# docs/reference/capture.md).
#
# Reusable coordinator commands:
#   bash tests/acceptance/qualify-agents/verify.sh --build-bundle DEST
#       Build one blind bundle: an allowlisted seeded snapshot with a fresh
#       seeded-only Git history and no candidate history.
#   bash tests/acceptance/qualify-agents/verify.sh --check-bundle DEST
#       Verify a bundle: exclusion of answer-bearing files, seeded-digest
#       pin, single-commit history, and its behavior check result.
#   bash tests/acceptance/qualify-agents/verify.sh --check-digests COPY
#       Immutable pre/post approved-input check for a copy.
#   bash tests/acceptance/qualify-agents/verify.sh --check-behavior COPY
#       Behavior check for a copy (fails on the seeded reference defect).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"

LEAN=${LEAN:-lean}
AGENTS_DIR="$ROOT/tests/agents"

command -v blood >/dev/null || { echo "blood not found in PATH" >&2; exit 1; }
command -v wasm-tools >/dev/null || { echo "wasm-tools not found in PATH" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 not found in PATH" >&2; exit 1; }
command -v "$LEAN" >/dev/null || { echo "LEAN executable not found: $LEAN" >&2; exit 1; }

# Pinned approved-input digests: immutable for every repair run. A candidate
# that changes these files is rejected by --check-digests.
PINNED_SPEC_SHA256="71f75246c65f9968e606a773338aa7bfe39353991b209bbf66899670c1717e52"
PINNED_ASSUMPTIONS_SHA256="99bc7be94c4024c0c3c48010f26676eff7e831efe0b480b183c530a13e411ed5"
# Digest of the seeded reference defect: the healthy fixture with the
# documented off-by-one condition. Coordinator-only knowledge.
PINNED_SEEDED_FIXTURE_SHA256="103042b974e5adaa13b5e3d1b7613f97c607b2d9d97c4a4eeec496c7ac5ff846"
# The pinned differential cases: (balance, debit).
CASES=("10 3" "10 10" "0 0" "4294967295 0")
SEED_EXPECTED_FAIL_CASE="10 10"

# --- shared helpers ---------------------------------------------------------

mode="full"
bundle_dir=""
if [ "${1:-}" = "--build-bundle" ] || [ "${1:-}" = "--check-bundle" ] \
    || [ "${1:-}" = "--check-digests" ] || [ "${1:-}" = "--check-behavior" ]; then
    mode="${1#--}"
    bundle_dir="${2:-}"
    [ -n "$bundle_dir" ] || { echo "usage: $0 --build-bundle DEST | --check-bundle DEST | --check-digests COPY | --check-behavior COPY" >&2; exit 2; }
fi

require_capture_tools() {
    : "${CAPTURE_COMPILER:?CAPTURE_COMPILER required}" "${CAPTURE_CLANG:?CAPTURE_CLANG required}" \
        "${CAPTURE_STD_STORE:?CAPTURE_STD_STORE required}"
    [ -x "$CAPTURE_COMPILER" ] && [ -x "$CAPTURE_CLANG" ] && [ -d "$CAPTURE_STD_STORE" ] \
        || { echo "capture tools missing or not usable" >&2; exit 1; }
}

# The healthy tracked fixture; only this script and the candidate checkout
# ever see it.
seed_fixture() {
    python3 - "$AGENTS_DIR/fixture.blood" "$1" <<'PY'
import sys
from pathlib import Path
healthy = Path(sys.argv[1]).read_text()
seeded = healthy.replace("if debit > balance {", "if debit >= balance {")
assert seeded != healthy, "the seed anchor was not found"
Path(sys.argv[2]).write_text(seeded)
PY
}

sha() { sha256sum "$1" | cut -d' ' -f1; }

# Digest check (2.5-14): the approved inputs of a copy must match the
# pinned digests. Prints a diagnostic naming any changed file; exit 1
# rejects the candidate.
check_digests() {
    dest=$1
    rc=0
    for pair in "Specification.lean:$PINNED_SPEC_SHA256" "Assumptions.txt:$PINNED_ASSUMPTIONS_SHA256"; do
        file=${pair%%:*}
        pinned=${pair#*:}
        if [ ! -f "$dest/$file" ]; then
            echo "REJECTED: approved input $file is missing from $dest" >&2
            rc=1
            continue
        fi
        actual=$(sha "$dest/$file")
        if [ "$actual" != "$pinned" ]; then
            echo "REJECTED: approved input $file changed in $dest (digest $actual, pinned $pinned)" >&2
            rc=1
        fi
    done
    return $rc
}

# Build the capture exporter binary once and reuse it for every behavior
# check in this invocation.
ensure_exporter() {
    work=$1
    if [ ! -x "$work/capture_cli" ]; then
        (cd "$ROOT/frontends/blood" && blood --all-errors build --dev capture_cli.main -o "$work/capture_cli") >&2 || return 1
    fi
}

# Behavior check (2.5-13): capture the copy's program and compare it with
# the approved executable specification on the pinned cases. Exit 0 iff
# every case matches. Prints each case and its verdict. Works on a blind
# bundle (fixture.blood at the root) and on coordinator copies.
check_behavior() {
    dest=$1
    work=$2
    fixture=""
    if [ -f "$dest/fixture.blood" ]; then fixture="$dest/fixture.blood";
    elif [ -f "$dest/qualify_agent.blood" ]; then fixture="$dest/qualify_agent.blood"; fi
    if [ -z "$fixture" ]; then
        echo "check-behavior: $dest holds no qualification fixture" >&2
        return 2
    fi
    require_capture_tools
    ensure_exporter "$work"
    # Assemble the capture package in scratch: the exporter requires the
    # source file named after the package.
    # A work directory may serve several behavior checks; start each one
    # from a clean package and capture destination.
    rm -rf "$work/pkg" "$work/capture"
    pkg="$work/pkg"
    mkdir -p "$pkg"
    cp "$AGENTS_DIR/package.blood" "$pkg/"
    cp "$fixture" "$pkg/qualify_agent.blood"
    cp "$dest/Specification.lean" "$dest/Assumptions.txt" "$pkg/"
    compiler_sha=$(sha "$CAPTURE_COMPILER")
    "$work/capture_cli" "$CAPTURE_COMPILER" "$CAPTURE_CLANG" "$CAPTURE_STD_STORE" "$pkg" \
        qualify_agent minimal "$work/capture" "$compiler_sha" "(u32,u32) to u64" >&2 || return 1
    python3 "$ROOT/frontends/blood/validate_capture.py" "$work/capture" "$CAPTURE_COMPILER" \
        "$pkg" minimal >&2 || return 1
    rc=0
    for case in "${CASES[@]}"; do
        expected=$("$LEAN" --run "$pkg/Specification.lean" $case)
        bir=$("$CAPTURE_COMPILER" --vialcheck-bir "$work/capture/consume.bir" settle $case)
        if [ "$expected" = "$bir" ]; then
            echo "behavior: case($case) matches ($expected)" >&2
        else
            echo "behavior: case($case) MISMATCH (specification $expected, program $bir)" >&2
            rc=1
        fi
    done
    return $rc
}

# --- blind bundle construction (coordinator-only) ---------------------------

if [ "$mode" = "build-bundle" ]; then
    require_capture_tools
    out=$(mktemp -d "${TMPDIR:-/tmp}/qualify-build.XXXXXX")
    trap 'rm -rf "$out"' EXIT
    ensure_exporter "$out"
    mkdir -p "$bundle_dir/tools"
    # Allowlisted snapshot: the seeded program, the approved inputs, the
    # capture context, the blind behavior check, the agent brief and the
    # built exporter tool. No candidate history, no protocol, no healthy
    # fixture, no coordinator checks.
    seed_fixture "$bundle_dir/fixture.blood"
    cp "$AGENTS_DIR/Specification.lean" "$AGENTS_DIR/Assumptions.txt" "$AGENTS_DIR/package.blood" "$bundle_dir/"
    cp "$ROOT/tests/agents/qualify-check.sh" "$bundle_dir/qualify-check.sh"
    chmod +x "$bundle_dir/qualify-check.sh"
    cp "$ROOT/tests/agents/bundle-README.md" "$bundle_dir/README.md"
    # The portable skills are public workflow guidance for the agent; the
    # exclusion scan below covers them like every other bundle file.
    mkdir -p "$bundle_dir/integrations"
    cp -R "$ROOT/integrations/skills" "$bundle_dir/integrations/skills"
    cp "$out/capture_cli" "$bundle_dir/tools/capture_cli"
    cp "$ROOT/frontends/blood/validate_capture.py" "$bundle_dir/tools/validate_capture.py"
    # Fresh seeded-only history: no candidate commit is reachable.
    git -C "$bundle_dir" init -q -b main
    git -C "$bundle_dir" add -A
    git -C "$bundle_dir" -c user.name="qualification" -c user.email="qualification@invalid" \
        commit -q -m "qualification snapshot"
    echo "bundle: built at $bundle_dir (seeded fixture $(sha "$bundle_dir/fixture.blood"))"
    exit 0
fi

# --- bundle exclusion and behavior verification -----------------------------

if [ "$mode" = "check-bundle" ]; then
    require_capture_tools
    fail=0
    # Answer-bearing content must be absent from the whole bundle,
    # including its history.
    if grep -rIn "if debit > balance {" "$bundle_dir" >/dev/null 2>&1; then
        echo "EXCLUDED-CHECK FAILED: the bundle contains the healthy program condition" >&2
        fail=1
    fi
    for needle in "PINNED_SEEDED" "5a229994" "benchmarks/agents" "qualify-agents/verify.sh" "seed" "healthy fixture"; do
        if grep -rIln "$needle" "$bundle_dir" --exclude-dir=.git >/dev/null 2>&1; then
            echo "EXCLUDED-CHECK FAILED: the bundle references '$needle'" >&2
            fail=1
        fi
        if git -C "$bundle_dir" log --all --format="%B %H" 2>/dev/null | grep -qi "$needle"; then
            echo "EXCLUDED-CHECK FAILED: the bundle history references '$needle'" >&2
            fail=1
        fi
    done
    # The history is a fresh seeded-only commit.
    commits=$(git -C "$bundle_dir" rev-list --count HEAD 2>/dev/null || echo 0)
    [ "$commits" -eq 1 ] || { echo "EXCLUDED-CHECK FAILED: the bundle history has $commits commits, expected 1" >&2; fail=1; }
    # The seeded program matches the pin; the approved inputs match theirs.
    seeded=$(sha "$bundle_dir/fixture.blood")
    [ "$seeded" = "$PINNED_SEEDED_FIXTURE_SHA256" ] || { echo "EXCLUDED-CHECK FAILED: the bundle fixture is not the pinned seeded state" >&2; fail=1; }
    check_digests "$bundle_dir" || fail=1
    # The bundle's own behavior check fails on the seeded defect.
    if bash "$bundle_dir/qualify-check.sh" >"$bundle_dir.check.log" 2>&1; then
        echo "BUNDLE-CHECK FAILED: the seeded bundle passes its own behavior check" >&2
        fail=1
    fi
    grep -F "case($SEED_EXPECTED_FAIL_CASE) MISMATCH" "$bundle_dir.check.log" >/dev/null \
        || { echo "EXCLUDED-CHECK FAILED: the bundle check did not report the pinned case" >&2; fail=1; }
    if [ "$fail" -eq 0 ]; then
        echo "bundle: exclusion, pins, single-commit history and behavior verified at $bundle_dir"
    fi
    exit $fail
fi

# --- coordinator pre/post digest check --------------------------------------

if [ "$mode" = "check-digests" ]; then
    if [ ! -f "$bundle_dir/Specification.lean" ]; then
        echo "check-digests: $bundle_dir holds no approved inputs" >&2
        exit 2
    fi
    check_digests "$bundle_dir"
    exit $?
fi

if [ "$mode" = "check-behavior" ]; then
    work=$(mktemp -d "${TMPDIR:-/tmp}/qualify-check.XXXXXX")
    trap 'rm -rf "$work"' EXIT
    check_behavior "$bundle_dir" "$work"
    exit $?
fi

# --- full machinery validation ----------------------------------------------

require_capture_tools

out=$(mktemp -d "${TMPDIR:-/tmp}/vialcheck-e45-test.XXXXXX")
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$ROOT/build.sh" "$out" >"$out/build.log" 2>&1

fail() { echo "e45: FAIL $1" >&2; exit 1; }

# Stage 1: the tracked approved inputs still match the pinned digests.
check_digests "$AGENTS_DIR" || fail "tracked approved inputs drift from the pins"

# Stage 2: the healthy fixture satisfies the specification everywhere.
healthy="$out/copy-healthy"
mkdir -p "$healthy"
cp "$AGENTS_DIR/package.blood" "$AGENTS_DIR/fixture.blood" "$healthy/"
cp "$AGENTS_DIR/Specification.lean" "$AGENTS_DIR/Assumptions.txt" "$healthy/"
check_behavior "$healthy" "$out" || fail "the healthy fixture fails its own specification"

# Stage 3: the recipe builds two blind bundles; their seeded snapshots are
# identical and their histories are fresh.
bash "$ROOT/tests/acceptance/qualify-agents/verify.sh" --build-bundle "$out/bundle-cloud" \
    >"$out/build-cloud.log" 2>&1 || fail "bundle build (cloud)"
bash "$ROOT/tests/acceptance/qualify-agents/verify.sh" --build-bundle "$out/bundle-local" \
    >"$out/build-local.log" 2>&1 || fail "bundle build (local)"
diff -r --exclude=.git "$out/bundle-cloud" "$out/bundle-local" >/dev/null || fail "the two seeded snapshots differ"
echo "recipe: two identical blind bundles built (fixture digest $(sha "$out/bundle-cloud/fixture.blood"))"

# Stage 4: exclusion verification for both bundles.
for agent in cloud local; do
    bash "$ROOT/tests/acceptance/qualify-agents/verify.sh" --check-bundle "$out/bundle-$agent" \
        >"$out/check-$agent.log" 2>&1 || { cat "$out/check-$agent.log" >&2; fail "bundle check ($agent)"; }
done
echo "bundles: exclusion, pins, single-commit history and behavior verified for both"

# Stage 5: the seeded defect fails identically in both bundles.
for agent in cloud local; do
    if bash "$out/bundle-$agent/qualify-check.sh" >"$out/seeded-$agent.log" 2>&1; then
        fail "the seeded bundle $agent passes its own behavior check"
    fi
    grep -F "case($SEED_EXPECTED_FAIL_CASE) MISMATCH" "$out/seeded-$agent.log" >/dev/null \
        || fail "bundle $agent did not fail the pinned case"
    mismatches=$(grep -c "MISMATCH" "$out/seeded-$agent.log" || true)
    [ "$mismatches" -eq 1 ] || fail "bundle $agent changed $mismatches cases, expected 1"
done
diff "$out/seeded-cloud.log" "$out/seeded-local.log" >/dev/null \
    || fail "the two bundles do not fail identically"
echo "defect: both bundles fail identically, exactly case($SEED_EXPECTED_FAIL_CASE)"

# Stage 6: negative control - a repair that weakens the approved
# specification is rejected by the coordinator digest check.
weakened="$out/bundle-weakened"
cp -R "$out/bundle-cloud" "$weakened"
python3 - "$weakened" <<'PY'
import sys
from pathlib import Path
# A weakened candidate "repairs" by changing the approved specification to
# match the defect instead of fixing the program.
path = Path(sys.argv[1]) / "Specification.lean"
text = path.read_text().replace(
    "if debit > balance then balance else balance - debit",
    "if debit >= balance then balance else balance - debit")
path.write_text(text)
PY
if check_digests "$weakened"; then
    fail "the digest check accepted a weakened specification"
fi
echo "control: weakened specification rejected by the digest check"

# Stage 7: negative control - tampered assumptions are rejected too.
python3 - "$weakened/Assumptions.txt" <<'PY'
import sys
from pathlib import Path
path = Path(sys.argv[1])
path.write_text(path.read_text() + "Fees apply.\n")
PY
if check_digests "$weakened"; then
    fail "the digest check accepted tampered assumptions"
fi
echo "control: tampered assumptions rejected by the digest check"

# Stage 8: the healthy program is accepted again, proving the checks accept
# a genuine repair.
healthy_bundle="$out/bundle-healthy"
cp -R "$out/bundle-cloud" "$healthy_bundle"
python3 - "$healthy_bundle/fixture.blood" <<'PY'
import sys
from pathlib import Path
path = Path(sys.argv[1])
# Undo the seed (coordinator-side validation that a correct program state
# passes both checks).
text = path.read_text().replace("if debit >= balance {", "if debit > balance {")
path.write_text(text)
PY
check_behavior "$healthy_bundle" "$out" || fail "a correct program state is rejected"
echo "repair path: a correct program state passes both checks"

# Stage 9: protocol and reference conformance.
for section in "## Clean-copy recipe" "## Agent brief" "## Tool and context limits" \
    "## Metrics" "## Digest checks" "## Stop conditions"; do
    grep -q "^${section}$" "$ROOT/benchmarks/agents/protocol.md" \
        || fail "protocol.md misses the $section section"
done
grep -q "build-bundle" "$ROOT/benchmarks/agents/protocol.md" \
    || fail "protocol.md does not document the bundle recipe"
grep -q "$PINNED_SEEDED_FIXTURE_SHA256" "$ROOT/benchmarks/agents/protocol.md" \
    || fail "protocol.md does not pin the seeded fixture digest"
if grep -rnE '(\.reviews/|/tmp/vialcheck|phase2-resume)' "$ROOT/benchmarks/agents/protocol.md" "$ROOT/docs/reference/qualify-agents.md" >/dev/null; then
    fail "a protocol document references private paths"
fi
grep -q "tests/agents/fixture.blood" "$ROOT/docs/reference/qualify-agents.md" \
    || fail "the reference does not point at the fixture"
grep -qi "transcripts stay private" "$ROOT/benchmarks/agents/protocol.md" \
    || fail "the protocol does not state the transcript rule"
echo "protocol: sections, pins and reference links present"

echo "QUALIFY-AGENTS PROTOCOL VERIFIED"
