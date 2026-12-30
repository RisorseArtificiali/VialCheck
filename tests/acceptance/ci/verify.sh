#!/bin/sh
# Public acceptance entry point for issue #8.
# Takes inputs from the clean checkout and documented prerequisites.
# Uses an isolated output directory. Returns zero only when every expected
# result, including each negative control, matches.
set -eu
ROOT="$(cd "$(dirname "$0")/../../.." && pwd)"
cd "$ROOT"

OUT_DIR="${1:-$(mktemp -d)}"
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd)"
echo "verify: output dir $OUT_DIR"

# Prerequisites
command -v blood >/dev/null || { echo "verify: blood not found" >&2; exit 1; }
command -v wasm-tools >/dev/null || { echo "verify: wasm-tools not found" >&2; exit 1; }

# Record expected stage, architecture and actual versions
{
  echo "stage=acceptance"
  echo "arch=$(uname -m)"
  echo "os=$(uname -s)"
  echo "blood=$(blood --version 2>&1 | head -1)"
  echo "wasm-tools=$(wasm-tools --version 2>&1 | head -1)"
} >"$OUT_DIR/versions.txt"

fail() {
  name="$1"; input="$2"; log="$3"
  echo "verify: FAIL check=$name input=$input" >&2
  echo "--- $name log ($log) ---" >&2
  cat "$log" >&2 2>&1 || echo "(log missing)" >&2
  echo "--- end $name log ---" >&2
  exit 1
}

# Build unconditionally (never overwrite an existing built binary)
sh build.sh build >"$OUT_DIR/build.log" 2>&1 || fail "build" "build.sh build" "$OUT_DIR/build.log"
BIN="$ROOT/build/vialcheck"
[ -x "$BIN" ] || { echo "verify: build/vialcheck missing" >&2; exit 1; }

# Smoke: valid module passes, truncated rejected with status exactly 1 and machine verdict invalid
"$BIN" validate wasm tests/acceptance/foundation/empty.wasm >"$OUT_DIR/smoke-valid.json" 2>"$OUT_DIR/smoke-valid.err" || fail "smoke-valid" "tests/acceptance/foundation/empty.wasm" "$OUT_DIR/smoke-valid.err"
set +e
"$BIN" validate wasm tests/acceptance/foundation/truncated.wasm >"$OUT_DIR/smoke-truncated.json" 2>"$OUT_DIR/smoke-truncated.err"
RC=$?
set -e
if [ "$RC" -ne 1 ]; then
  echo "verify: truncated module must exit exactly 1 (got $RC)" >&2
  cat "$OUT_DIR/smoke-truncated.json" >&2 2>&1 || true
  cat "$OUT_DIR/smoke-truncated.err" >&2 2>&1 || true
  exit 1
fi
python3 - "$OUT_DIR/smoke-truncated.json" <<'PY'
import json, sys
p = sys.argv[1]
try:
    data = json.load(open(p))
except Exception as e:
    print("verify: truncated module JSON unreadable: %s" % e, file=sys.stderr)
    sys.exit(1)
if not isinstance(data, dict):
    print("verify: truncated module JSON must be an object", file=sys.stderr)
    sys.exit(1)
if data.get("verdict") != "invalid":
    print("verify: truncated module verdict must be invalid (got %r)" % data.get("verdict"), file=sys.stderr)
    sys.exit(1)
if data.get("ok") is not False:
    print("verify: truncated module ok must be False (got %r)" % data.get("ok"), file=sys.stderr)
    sys.exit(1)
PY
PY_RC=$?
if [ "$PY_RC" -ne 0 ]; then
  echo "verify: truncated module JSON verdict invalid check failed" >&2
  cat "$OUT_DIR/smoke-truncated.json" >&2 2>&1 || true
  cat "$OUT_DIR/smoke-truncated.err" >&2 2>&1 || true
  exit 1
fi

# README example check (read via actual tools/ci/check-readme.sh)
sh tools/ci/check-readme.sh >"$OUT_DIR/readme.log" 2>&1 || fail "check-readme" "README.md" "$OUT_DIR/readme.log"

# Schema check (pin VIALCHECK_BIN to the actual build so inherited override cannot validate a different build)
VIALCHECK_BIN="$BIN" sh tools/ci/check-schema.sh >"$OUT_DIR/schema.log" 2>&1 || fail "check-schema" "schema" "$OUT_DIR/schema.log"

# Negative controls
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# Copy only files needed for the README negative control, not .git
mkdir -p "$TMP/repo/build" "$TMP/repo/tools/ci" "$TMP/repo/tests/acceptance/foundation"
cp "$BIN" "$TMP/repo/build/vialcheck"
cp README.md "$TMP/repo/README.md"
cp tools/ci/check-readme.sh "$TMP/repo/tools/ci/check-readme.sh"
cp tests/acceptance/foundation/empty.wasm "$TMP/repo/tests/acceptance/foundation/empty.wasm"
# Mutate writable copy: insert printf README_CONTROL_RAN and false immediately before the original VialCheck command in the actual fenced example,
# supporting quoted original path, exactly once
python3 - "$TMP/repo/README.md" <<'PY'
import re, sys
p = sys.argv[1]
s = open(p).read()
lines = s.splitlines(keepends=True)
out = []
in_fence = False
fence_marker = None
in_example = False
inserted = False
for line in lines:
    if re.match(r'^## Example\s*$', line.strip()):
        in_example = True
        out.append(line)
        continue
    if in_example and re.match(r'^#{1,6}\s', line):
        in_example = False
        out.append(line)
        continue
    m = re.match(r'^(\s*)(```+|~~~+)', line)
    if m:
        marker = m.group(2)
        if not in_fence:
            in_fence = True
            fence_marker = marker
            out.append(line)
            continue
        else:
            if marker[0] == fence_marker[0] and len(marker) >= len(fence_marker):
                in_fence = False
                fence_marker = None
                out.append(line)
                continue
        out.append(line)
        continue
    if in_example and in_fence and not inserted and re.search(r'vialcheck\s+validate\s+wasm', line, re.I):
        out.append('printf "%s\\n" README_CONTROL_RAN\n')
        out.append('false\n')
        inserted = True
        out.append(line)
        continue
    out.append(line)
if not inserted:
    print("verify: README mutation did not find fenced vialcheck validate wasm line", file=sys.stderr)
    sys.exit(1)
open(p, 'w').write(''.join(out))
PY
MUT_RC=$?
if [ "$MUT_RC" -ne 0 ]; then
  echo "verify: README mutation failed" >&2
  exit 1
fi
set +e
NEG_OUT="$(cd "$TMP/repo" && sh tools/ci/check-readme.sh 2>&1)"
NEG_RC=$?
set -e
if [ "$NEG_RC" -eq 0 ]; then
  echo "verify: README negative control unexpectedly passed" >&2
  echo "$NEG_OUT" >&2
  exit 1
fi
printf '%s\n' "$NEG_OUT" | grep -qx 'README_CONTROL_RAN' || {
  echo "verify: README negative control must print README_CONTROL_RAN on its own line" >&2
  echo "$NEG_OUT" >&2
  exit 1
}

STUB="$TMP/stub-vialcheck"
cat > "$STUB" <<'STUB'
#!/bin/sh
echo '{"schema_version":1,"input_kind":"wasm","ok":true}'
STUB
chmod +x "$STUB"
set +e
OUT="$(VIALCHECK_BIN="$STUB" sh tools/ci/check-schema.sh 2>&1)"
RC=$?
set -e
if [ "$RC" -eq 0 ]; then
  echo "verify: schema negative control unexpectedly passed" >&2
  echo "$OUT" >&2
  exit 1
fi
echo "$OUT" | grep -q 'check-schema: invalid envelope' || {
  echo "verify: schema negative control failed with wrong message" >&2
  echo "$OUT" >&2
  exit 1
}

# Deleting fixture yields exit 2 with unusable_input and verifier fails
set +e
DEL_OUT="$(mktemp -d)"
"$BIN" validate wasm tests/acceptance/foundation/does-not-exist.wasm >"$DEL_OUT/out.json" 2>"$DEL_OUT/err.txt"
DEL_RC=$?
set -e
if [ "$DEL_RC" -ne 2 ]; then
  echo "verify: missing fixture must exit 2 (got $DEL_RC)" >&2
  cat "$DEL_OUT/out.json" >&2 2>&1 || true
  cat "$DEL_OUT/err.txt" >&2 2>&1 || true
  rm -rf "$DEL_OUT"
  exit 1
fi
grep -q 'unusable_input' "$DEL_OUT/out.json" "$DEL_OUT/err.txt" 2>/dev/null || {
  echo "verify: missing fixture must report unusable_input" >&2
  cat "$DEL_OUT/out.json" >&2 2>&1 || true
  cat "$DEL_OUT/err.txt" >&2 2>&1 || true
  rm -rf "$DEL_OUT"
  exit 1
}
rm -rf "$DEL_OUT"

echo "verify: PASS"
cat "$OUT_DIR/versions.txt"
