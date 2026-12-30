#!/bin/sh
set -eu

if [ "$#" -ne 4 ]; then
  echo "usage: coverage-controls.sh PRODUCT_ROOT WASM REPLAY_REPORT OUTPUT_DIR" >&2
  exit 2
fi

PRODUCT_ROOT=$1
WASM=$2
REPLAY_REPORT=$3
OUTPUT_DIR=$4

for f in "$PRODUCT_ROOT" "$WASM" "$REPLAY_REPORT"; do
  if [ ! -e "$f" ]; then
    echo "missing input: $f" >&2
    exit 2
  fi
done

mkdir -p "$OUTPUT_DIR"
OUTPUT_DIR=$(CDPATH= cd -- "$OUTPUT_DIR" && pwd)

WASM_SHA=$(shasum -a 256 "$WASM" | cut -d' ' -f1)
ARTIFACT_ID=$(basename "$WASM")

# Build policy once under absolute OUTPUT_DIR using scoped build dirs.
BUILD_DIR="$OUTPUT_DIR/.policy-build"
mkdir -p "$BUILD_DIR/policy-src"
cp "$PRODUCT_ROOT/src/comparison/effects/policy/"*.blood "$BUILD_DIR/policy-src/"
(cd "$BUILD_DIR/policy-src" && blood build --dev policy.main -o "$OUTPUT_DIR/policy")

if [ ! -x "$OUTPUT_DIR/policy" ]; then
  echo "policy build did not produce executable: $OUTPUT_DIR/policy" >&2
  exit 2
fi

for rt in bir wasmtime endive; do
  code=$(jq -r --arg rt "$rt" '
    .paths[]
    | select(.runtime==$rt)
    | select(.status=="pass")
    | .observations[0].delivery_code
  ' "$REPLAY_REPORT")
  if [ -z "$code" ] || [ "$code" = "null" ]; then
    echo "no successful first observation for runtime $rt" >&2
    exit 2
  fi
  case "$code" in
    ''|*[!0-9]*) echo "invalid delivery_code for $rt: $code" >&2; exit 2 ;;
  esac

  expected_mismatch=1001

  # Gap control: one actual measured effect, externally unqualified -> INCONCLUSIVE.
  jq -n \
    --arg artifact_id "$ARTIFACT_ID" \
    --arg wasm_sha256 "$WASM_SHA" \
    --arg observed "$code" \
    '{
      schema_version: 1,
      coverage: {schema_version: 1, records: []},
      selected_artifact: {artifact_id: $artifact_id, wasm_sha256: $wasm_sha256},
      results: [
        {artifact_id: $artifact_id, op: "replay", symbol: "effect.replay", result_kind: "match", expected: $observed, observed: $observed}
      ],
      required_effects: [
        {artifact_id: $artifact_id, op: "replay", symbol: "effect.replay"}
      ]
    }' > "$OUTPUT_DIR/$rt-gap-input.json"

  # Mismatch control: expected one higher than observed -> FAIL.
  jq -n \
    --arg artifact_id "$ARTIFACT_ID" \
    --arg wasm_sha256 "$WASM_SHA" \
    --arg observed "$code" \
    --arg expected "$expected_mismatch" \
    '{
      schema_version: 1,
      coverage: {schema_version: 1, records: []},
      selected_artifact: {artifact_id: $artifact_id, wasm_sha256: $wasm_sha256},
      results: [
        {artifact_id: $artifact_id, op: "replay", symbol: "effect.replay", result_kind: "match", expected: $expected, observed: $observed}
      ],
      required_effects: [
        {artifact_id: $artifact_id, op: "replay", symbol: "effect.replay"}
      ]
    }' > "$OUTPUT_DIR/$rt-mismatch-input.json"

  for mode in gap mismatch; do
    input="$OUTPUT_DIR/$rt-$mode-input.json"
    raw="$OUTPUT_DIR/$rt-$mode.json"
    rc=0
    "$OUTPUT_DIR/policy" "$input" > "$raw" 2>&1 || rc=$?
    if [ "$mode" = "gap" ]; then
      if [ "$rc" -ne 0 ]; then
        echo "unexpected policy exit code $rc for $rt gap control" >&2
        exit 2
      fi
      jq -e '.status=="INCONCLUSIVE" and .coverage_gap_count==1 and .mismatch_count==0' "$raw" >/dev/null || {
        echo "unexpected gap verdict for $rt" >&2
        exit 2
      }
    else
      if [ "$rc" -ne 1 ]; then
        echo "unexpected policy exit code $rc for $rt mismatch control" >&2
        exit 2
      fi
      jq -e '.status=="FAIL" and .mismatch_count==1' "$raw" >/dev/null || {
        echo "unexpected mismatch verdict for $rt" >&2
        exit 2
      }
    fi
  done
done
