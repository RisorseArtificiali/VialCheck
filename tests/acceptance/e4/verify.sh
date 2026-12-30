#!/bin/bash
# VialCheck issue #5 acceptance entry point
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

: "${TALOS_ROOT:?TALOS_ROOT required}"
: "${WASM:?WASM required}"
: "${VERIFIER:?VERIFIER required}"
: "${REFERENCE_LEAN:?REFERENCE_LEAN required}"
: "${PROOFS_DIR:?PROOFS_DIR required}"

# Prerequisites
command -v lean >/dev/null 2>&1 || { echo "FAIL: lean not found" >&2; exit 1; }
[ -d "$TALOS_ROOT" ] || { echo "FAIL: TALOS_ROOT not found: $TALOS_ROOT" >&2; exit 1; }
[ -f "$WASM" ] || { echo "FAIL: reference WASM missing: $WASM" >&2; exit 1; }
[ -f "$VERIFIER" ] || { echo "FAIL: verifier missing: $VERIFIER" >&2; exit 1; }
[ -f "$REFERENCE_LEAN" ] || { echo "FAIL: REFERENCE_LEAN missing: $REFERENCE_LEAN" >&2; exit 1; }
[ -d "$PROOFS_DIR" ] || { echo "FAIL: PROOFS_DIR missing: $PROOFS_DIR" >&2; exit 1; }

# Run replay
bash "$ROOT/experiments/e4/replay.sh" "$TALOS_ROOT" "$WASM" "$VERIFIER" "$OUT"

# Check replay exit code
REPLAY_EXIT=$(cat "$OUT/replay-exit.txt")
[ "$REPLAY_EXIT" = "0" ] || { echo "FAIL: replay exit=$REPLAY_EXIT" >&2; exit 1; }

# Check negative control 1
[ "$(cat "$OUT/negative-control.txt")" = "detected" ] || { echo "FAIL: negative control 1 not detected" >&2; exit 1; }

# Check negative control 2 (nested)
[ "$(cat "$OUT/negative-control-nested.txt")" = "detected" ] || { echo "FAIL: negative control 2 not detected" >&2; exit 1; }

# Archive audit: clean staging tree must ACCEPT (exit 0)
CLEAN="$OUT/clean-staging"
mkdir -p "$CLEAN"
cp "$REFERENCE_LEAN" "$CLEAN/"
cp "$PROOFS_DIR"/*.lean "$CLEAN/"
set +e
CLEAN_OUT=$(bash "$ROOT/experiments/e4/audit.sh" "$CLEAN" 2>&1)
CLEAN_EXIT=$?
set -e
[ "$CLEAN_EXIT" -eq 0 ] || { echo "FAIL: clean staging audit exit=$CLEAN_EXIT: $CLEAN_OUT" >&2; exit 1; }

# Archive audit: same tree + seeded Generated.olean must REJECT (exit 1)
SEEDED="$OUT/seeded-staging"
cp -r "$CLEAN" "$SEEDED"
printf 'dummy-olean-bytes' > "$SEEDED/Generated.olean"
set +e
SEEDED_OUT=$(bash "$ROOT/experiments/e4/audit.sh" "$SEEDED" 2>&1)
SEEDED_EXIT=$?
set -e
[ "$SEEDED_EXIT" -eq 1 ] || { echo "FAIL: seeded Generated.olean audit exit=$SEEDED_EXIT (expected 1): $SEEDED_OUT" >&2; exit 1; }

# Archive audit: nested Interpreter/Unexpected.olean must REJECT (exit 1)
NESTED="$OUT/nested-staging"
cp -r "$CLEAN" "$NESTED"
mkdir -p "$NESTED/Interpreter"
printf 'dummy-olean-bytes' > "$NESTED/Interpreter/Unexpected.olean"
set +e
NESTED_OUT=$(bash "$ROOT/experiments/e4/audit.sh" "$NESTED" 2>&1)
NESTED_EXIT=$?
set -e
[ "$NESTED_EXIT" -eq 1 ] || { echo "FAIL: nested Interpreter/Unexpected.olean audit exit=$NESTED_EXIT (expected 1): $NESTED_OUT" >&2; exit 1; }

# Archive audit: symlink root to seeded dir must REJECT (exit 1)
LINKROOT="$OUT/link-staging"
ln -s "$SEEDED" "$LINKROOT"
set +e
LINK_OUT=$(bash "$ROOT/experiments/e4/audit.sh" "$LINKROOT" 2>&1)
LINK_EXIT=$?
set -e
[ "$LINK_EXIT" -eq 1 ] || { echo "FAIL: symlink-root audit exit=$LINK_EXIT (expected 1): $LINK_OUT" >&2; exit 1; }

# Archive audit: unreadable child must FAIL (exit 2), not silently ACCEPT
UNREADABLE="$OUT/unreadable-staging"
mkdir -p "$UNREADABLE/locked"
cp "$REFERENCE_LEAN" "$UNREADABLE/"
printf 'dummy-olean-bytes' > "$UNREADABLE/locked/Hidden.olean"
chmod 000 "$UNREADABLE/locked"
set +e
UNREADABLE_OUT=$(bash "$ROOT/experiments/e4/audit.sh" "$UNREADABLE" 2>&1)
UNREADABLE_EXIT=$?
set -e
chmod 755 "$UNREADABLE/locked"
[ "$UNREADABLE_EXIT" -eq 2 ] || { echo "FAIL: unreadable child audit exit=$UNREADABLE_EXIT (expected 2): $UNREADABLE_OUT" >&2; exit 1; }

echo "PASS: E4 acceptance"
