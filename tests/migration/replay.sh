#!/bin/bash
set -euo pipefail

: "${REPLAY_TOOL:?REPLAY_TOOL required}"
: "${PORTABLE_TOOL:?PORTABLE_TOOL required}"
: "${REPLAY_PACKAGE:?REPLAY_PACKAGE required}"
: "${REPLAY_DEP_ROOT:?REPLAY_DEP_ROOT required}"

for p in "$REPLAY_TOOL" "$PORTABLE_TOOL" "$REPLAY_PACKAGE" "$REPLAY_DEP_ROOT"; do
  if [[ "$p" != /* ]]; then
    echo "FAIL: path must be absolute: $p" >&2
    exit 1
  fi
done

for f in "$REPLAY_TOOL" "$PORTABLE_TOOL"; do
  if [[ ! -f "$f" ]]; then
    echo "FAIL: missing file: $f" >&2
    exit 1
  fi
done
if [[ ! -e "$REPLAY_PACKAGE" ]]; then
  echo "FAIL: missing package: $REPLAY_PACKAGE" >&2
  exit 1
fi
if [[ ! -d "$REPLAY_DEP_ROOT" ]]; then
  echo "FAIL: missing directory: $REPLAY_DEP_ROOT" >&2
  exit 1
fi

work="$(mktemp -d /tmp/replay-verify.XXXXXX)"
trap 'rm -rf "$work"' EXIT

light_log="$work/light.log"
portable_log="$work/portable.log"
neg_log="$work/negative.log"

python3 "$REPLAY_TOOL" replay "$REPLAY_PACKAGE" "$REPLAY_DEP_ROOT" "$work/light" >"$light_log" 2>&1

python3 "$PORTABLE_TOOL" export "$REPLAY_PACKAGE" "$REPLAY_DEP_ROOT" "$work/complete" --include-all >"$portable_log" 2>&1

portable_dir="$work/portable-run"
mkdir -p "$portable_dir"
(
  cd "$portable_dir"
  python3 "$work/complete/runner/portable.py" replay "$work/complete" "$work/portable" >"$portable_log.run" 2>&1
)

cmp "$work/light/report.json" "$work/portable/report.json"

python3 "$PORTABLE_TOOL" export "$REPLAY_PACKAGE" "$REPLAY_DEP_ROOT" "$work/limited" --include-all --withhold evaluator=local-only >"$neg_log" 2>&1

neg_dir="$work/negative-run"
mkdir -p "$neg_dir"
set +e
(
  cd "$neg_dir"
  python3 "$work/limited/runner/portable.py" replay "$work/limited" "$work/negative-out" >"$neg_log.run" 2>&1
)
neg_code=$?
set -e

if [[ "$neg_code" -ne 2 ]]; then
  echo "FAIL: expected exit 2 from limited bundle, got $neg_code" >&2
  cat "$neg_log.run" >&2
  exit 1
fi

# Require the complete negative diagnostic line: missing required dependencies: evaluator (<64 lowercase hex digest>)
if ! grep -qiE "^missing required dependencies: evaluator \([0-9a-f]{64}\)$" "$neg_log.run"; then
  echo "FAIL: diagnostic missing required dependencies line" >&2
  cat "$neg_log.run" >&2
  exit 1
fi

if [[ -e "$work/negative-out" ]]; then
  echo "FAIL: limited bundle published replay output" >&2
  exit 1
fi

echo "PASS REPLAY PACKAGES"
