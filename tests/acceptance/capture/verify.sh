#!/bin/sh
set -eu

die() { echo "FAIL capture acceptance: $*" >&2; exit 1; }

: "${CAPTURE_COMPILER:?CAPTURE_COMPILER required}"
: "${CAPTURE_CLANG:?CAPTURE_CLANG required}"
: "${CAPTURE_STD_STORE:?CAPTURE_STD_STORE required}"
: "${CAPTURE_COMPILER_SHA256:?CAPTURE_COMPILER_SHA256 required}"
: "${BIR_EVALUATOR:?BIR_EVALUATOR required}"

for v in CAPTURE_COMPILER CAPTURE_CLANG CAPTURE_STD_STORE BIR_EVALUATOR; do
  eval "p=\${$v}"
  case "$p" in
    /*) ;;
    *) die "$v must be an absolute path: $p" ;;
  esac
  [ -e "$p" ] || die "$v not found: $p"
done

command -v blood >/dev/null 2>&1 || die "stock blood not on PATH"
command -v wasm-tools >/dev/null 2>&1 || die "wasm-tools not on PATH"

ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"

WORK="$(mktemp -d /tmp/capture-acceptance.XXXXXX)"
trap 'rm -rf "$WORK"' EXIT

actual_sha="$(python3 -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$CAPTURE_COMPILER")"
[ "$actual_sha" = "$CAPTURE_COMPILER_SHA256" ] || die "compiler SHA mismatch: expected $CAPTURE_COMPILER_SHA256 got $actual_sha"

EXPORTER="$WORK/capture_cli"
(cd frontends/blood && blood --all-errors build --dev capture_cli.main -o "$EXPORTER") || die "failed to build capture exporter"
[ -x "$EXPORTER" ] || die "exporter not produced"

SRC_DIR="$ROOT/frontends/blood/examples/budget"
PKG="budget"

MIN_DIR="$WORK/capture-minimal"
PROD_DIR="$WORK/capture-production"

run_capture() {
  "$EXPORTER" "$CAPTURE_COMPILER" "$CAPTURE_CLANG" "$CAPTURE_STD_STORE" "$SRC_DIR" "$PKG" "$1" "$2" "$CAPTURE_COMPILER_SHA256" "(u32,u32) to u64"
}
run_capture minimal "$MIN_DIR" || die "minimal capture failed ($?)"
run_capture production "$PROD_DIR" || die "production capture failed ($?)"

python3 frontends/blood/validate_capture.py "$MIN_DIR" "$CAPTURE_COMPILER" "$SRC_DIR" minimal || die "minimal capture validation failed"
python3 frontends/blood/validate_capture.py "$PROD_DIR" "$CAPTURE_COMPILER" "$SRC_DIR" production || die "production capture validation failed"
set +e
PROFILE_OUT="$(python3 frontends/blood/validate_capture.py "$PROD_DIR" "$CAPTURE_COMPILER" "$SRC_DIR" minimal 2>&1)"
PROFILE_RC=$?
set -e
[ "$PROFILE_RC" -ne 0 ] || die "expected requested profile mismatch for production capture with minimal profile"
printf '%s\n' "$PROFILE_OUT" | grep -F "requested profile mismatch" || die "expected requested profile mismatch for production capture with minimal profile"

for d in "$MIN_DIR" "$PROD_DIR"; do
  bir_value=""
  wasm_value=""
  if [ -z "$BIR_EVALUATOR" ] || [ ! -x "$BIR_EVALUATOR" ]; then
    die "BIR evaluator missing or not executable: ${BIR_EVALUATOR:-<unset>}"
  fi
  if ! command -v wasmtime >/dev/null 2>&1; then
    die "wasmtime missing from PATH"
  fi
  bir_value="$("$BIR_EVALUATOR" --vialcheck-bir "$d/consume.bir" consume 10 3)" || die "BIR evaluator failed for $d"
  wasm_value="$(wasmtime run --invoke consume "$d/consume.wasm" 10 3)" || die "wasmtime failed for $d"
  printf 'profile=%s bir=%s wasm=%s\n' "$d" "$bir_value" "$wasm_value"
  [ "$bir_value" = "4294967303" ] || die "expected BIR output 4294967303 for $d, got: $bir_value"
  [ "$wasm_value" = "4294967303" ] || die "expected wasmtime output 4294967303 for $d, got: $wasm_value"
done

if run_capture minimal "$MIN_DIR"; then die "stale output unexpectedly accepted"; fi

[ -d "$MIN_DIR" ] || die "minimal capture directory was removed after failed recapture"
[ -f "$MIN_DIR/capture.json" ] || die "minimal capture.json missing after failed recapture"
python3 frontends/blood/validate_capture.py "$MIN_DIR" "$CAPTURE_COMPILER" "$SRC_DIR" || die "minimal capture record not preserved after failed recapture"

PROD_WASM="$(find "$PROD_DIR" -name '*.wasm' | head -1)"
MIN_WASM="$(find "$MIN_DIR" -name '*.wasm' | head -1)"
[ -n "$PROD_WASM" ] && [ -n "$MIN_WASM" ] || die "wasm files not found"
cp "$MIN_WASM" "$WORK/min-wasm.bak"
cp "$PROD_WASM" "$MIN_WASM"
set +e
WASM_OUT="$(python3 frontends/blood/validate_capture.py "$MIN_DIR" "$CAPTURE_COMPILER" "$SRC_DIR" 2>&1)"
WASM_RC=$?
set -e
[ "$WASM_RC" -ne 0 ] || die "wasm digest mismatch not detected"
printf '%s\n' "$WASM_OUT" | grep -F "wasm digest mismatch" || die "wrong mixed WASM diagnostic"
cp "$WORK/min-wasm.bak" "$MIN_WASM"

MIN_RECORD="$MIN_DIR/capture.json"
PROD_RECORD="$PROD_DIR/capture.json"
[ -f "$MIN_RECORD" ] && [ -f "$PROD_RECORD" ] || die "capture records not found"
cp "$MIN_RECORD" "$WORK/min-record.bak"
cp "$PROD_RECORD" "$MIN_RECORD"
set +e
RECORD_OUT="$(python3 frontends/blood/validate_capture.py "$MIN_DIR" "$CAPTURE_COMPILER" "$SRC_DIR" 2>&1)"
RECORD_RC=$?
set -e
[ "$RECORD_RC" -ne 0 ] || die "profile/invocation mismatch not detected"
printf '%s\n' "$RECORD_OUT" | grep -E "profile mismatch|invocation mismatch" || die "wrong mixed record diagnostic"
cp "$WORK/min-record.bak" "$MIN_RECORD"

NEG_WORK="$WORK/negative"
mkdir -p "$NEG_WORK"
cp -r frontends/blood/examples/unsupported "$NEG_WORK/unsupported"
NEG_HOME="$NEG_WORK/home"
mkdir -p "$NEG_HOME"
NEG_OUT="$NEG_WORK/out.wasm"
NEG_BIR="$NEG_WORK/capture.bir"
set +e
NEG_OUT_TEXT="$(cd "$NEG_WORK/unsupported" && env -i PATH="$PATH" HOME="$NEG_HOME" BLOOD_CAPTURE_BIR="$NEG_BIR" BLOOD_STD_STORE="$CAPTURE_STD_STORE" BLOOD_CC="$CAPTURE_CLANG" "$CAPTURE_COMPILER" build imported --target wasm32-unknown-unknown --emit cdylib --dev --opt 0 -o "$NEG_OUT" 2>&1)"
NEG_RC=$?
set -e
[ "$NEG_RC" -eq 0 ] || die "negative BIR build should compile successfully with BLOOD_CC set: $NEG_OUT_TEXT"
[ -f "$NEG_BIR" ] || die "negative BIR capture file missing"
[ -s "$NEG_BIR" ] || die "negative BIR capture file is empty"

set +e
BIR_OUT="$("$BIR_EVALUATOR" --vialcheck-bir "$NEG_BIR" consume 10 3 2>&1)"
BIR_RC=$?
set -e
[ "$BIR_RC" -eq 8 ] || die "BIR engine should reject CCall with exit 8, got $BIR_RC: $BIR_OUT"
case "$BIR_OUT" in
  *"unsupported op=CCall function=imported:budget.consume"*) printf '%s\n' "$BIR_OUT" ;;
  *) die "BIR engine diagnostic missing exact substring: $BIR_OUT" ;;
esac

echo "PASS capture acceptance"
