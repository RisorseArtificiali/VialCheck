#!/bin/sh
set -eu
OUT_DIR="$1"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
mkdir -p "$OUT_DIR"
OUT_ABS="$(cd "$OUT_DIR" && pwd)/vialcheck"
STAGE="$(mktemp -d)"
trap 'rm -rf "$STAGE"' EXIT
for f in "$SCRIPT_DIR"/src/cli/*.blood; do
  cp "$f" "$STAGE/"
done
# Copied under distinct stage names: src/toolchains/store.blood would collide.
cp "$SCRIPT_DIR/src/cache/store.blood" "$STAGE/cache_store.blood"
cp "$SCRIPT_DIR/src/cache/dependencies.blood" "$STAGE/cache_dependencies.blood"
for f in "$SCRIPT_DIR"/src/core/*.blood; do
  cp "$f" "$STAGE/"
done
for f in "$SCRIPT_DIR"/src/verification/*.blood; do
  cp "$f" "$STAGE/"
done
for f in "$SCRIPT_DIR"/src/bundle/*.blood; do
  cp "$f" "$STAGE/"
done
for f in "$SCRIPT_DIR"/src/spec/*.blood; do
  cp "$f" "$STAGE/"
done
cp "$SCRIPT_DIR/src/policy/evaluate.blood" "$STAGE/evaluate.blood"
cp "$SCRIPT_DIR/src/policy/baseline.blood" "$STAGE/baseline.blood"
cp "$SCRIPT_DIR/src/toolchains/resolve.blood" "$STAGE/resolve.blood"
cp "$SCRIPT_DIR/src/toolchains/pin.blood" "$STAGE/pin.blood"
cp "$SCRIPT_DIR/src/toolchains/stage.blood" "$STAGE/stage.blood"
cp "$SCRIPT_DIR/src/toolchains/commands.blood" "$STAGE/commands.blood"
cp "$SCRIPT_DIR/src/toolchains/store.blood" "$STAGE/store.blood"
cp "$SCRIPT_DIR/src/toolchains/probe.blood" "$STAGE/probe.blood"
cp "$SCRIPT_DIR/package.blood" "$STAGE/package.blood"
cp "$SCRIPT_DIR/package.lock" "$STAGE/package.lock"
cp "$SCRIPT_DIR/frontends/blood/capture.blood" "$STAGE"/
cp "$SCRIPT_DIR/frontends/blood/capture_contract.blood" "$STAGE"/
cp "$SCRIPT_DIR/frontends/blood/project.blood" "$STAGE"/
cp "$SCRIPT_DIR/frontends/blood/assess_lex.blood" "$STAGE/"
cp "$SCRIPT_DIR/frontends/blood/import.blood" "$STAGE/"
B64="$(base64 < "$SCRIPT_DIR/frontends/blood/validate_capture.py" | tr -d "\n")"
cat > "$STAGE/capture_validation_source.blood" <<EOF
namespace vialcheck_capture_validation_source;

pub const B64: str = "$B64";
EOF
PROOF_DRIVER_B64="$(
  {
    printf 'import Lean\n'
    for module in Process Diagnostics Job Check Driver; do
      sed -n '2,$p' "$SCRIPT_DIR/lean/Tactics/$module.lean"
      printf '\n'
    done
  } | base64 | tr -d '\n'
)"
PROOF_STRATEGIES_B64="$(base64 < "$SCRIPT_DIR/lean/Tactics/Strategies.lean" | tr -d '\n')"
PROOF_AUDIT_B64="$(base64 < "$SCRIPT_DIR/lean/Tactics/Audit.lean" | tr -d '\n')"
cat > "$STAGE/proof_assets_source.blood" <<EOF
namespace vialcheck_proof_assets_source;

pub const DRIVER: str = "$PROOF_DRIVER_B64";
pub const STRATEGIES: str = "$PROOF_STRATEGIES_B64";
pub const AUDIT: str = "$PROOF_AUDIT_B64";
EOF
cd "$STAGE"
blood pkg fetch
blood --all-errors build --dev vialcheck.main -o "$OUT_ABS"
echo "built $OUT_ABS"
