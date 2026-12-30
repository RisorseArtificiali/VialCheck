#!/bin/bash
set -u

# Derive repo root from this script's location (tests/acceptance/e6/verify.sh)
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "$SCRIPT_DIR/../../.." && pwd)"
cd "$REPO_ROOT" || { echo "FAIL: cannot cd to repo root"; exit 1; }

fail() { echo "FAIL E6: $*"; exit 1; }

# Shared require_jars function: caller environment JARS, no fallback private paths
require_jars() {
  local jars="$1"
  [ -n "$jars" ] || { echo "FAIL: JARS directory not provided"; return 1; }
  [ -d "$jars" ] || { echo "FAIL: JARS directory not found: $jars"; return 1; }
  [ -f "$jars/runtime-1.3.1.jar" ] || { echo "FAIL: missing runtime-1.3.1.jar in $jars"; return 1; }
  [ -f "$jars/wasm-1.3.1.jar" ] || { echo "FAIL: missing wasm-1.3.1.jar in $jars"; return 1; }
  return 0
}

# Require actual JARS directory with Endive runtime-1.3.1.jar and wasm-1.3.1.jar
JARS="${JARS:-}"

# Fresh temp dir
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# Negative control for shared require_jars with empty dir: assert diagnostic
# (invoke before runtime startup so missing jars do not trigger unnecessary startup)
EMPTY="$TMP/empty"
mkdir -p "$EMPTY"
NEG2_OUT="$TMP/neg2.out"
require_jars "$EMPTY" >"$NEG2_OUT" 2>&1
neg2_rc=$?
[ "$neg2_rc" -ne 0 ] || fail "require_jars with empty dir unexpectedly succeeded"
grep -qF 'runtime-1.3.1.jar' "$NEG2_OUT" || fail "require_jars lacks targeted diagnostic: $(cat "$NEG2_OUT")"

require_jars "$JARS" || fail "JARS check failed"

# Fresh temp dir
OUT="$TMP/out"
mkdir -p "$OUT"
bash experiments/e6/verify-runtimes.sh "$OUT" "$JARS"
rc=$?
[ "$rc" -eq 0 ] || fail "verify-runtimes.sh exited $rc"

# platform.json is the checkout experiments/e6/platform.json, not output of verify-runtimes.sh
PLATFORM="experiments/e6/platform.json"
[ -f "$PLATFORM" ] || fail "platform.json not found at $PLATFORM"
python3 - "$PLATFORM" <<'PY' || fail "platform.json validation failed"
import json, sys
with open(sys.argv[1]) as f:
    data = json.load(f)
obs = data.get("native_observations")
if not isinstance(obs, list):
    print("FAIL: native_observations missing or not a list", file=sys.stderr)
    sys.exit(1)
found = set()
for o in obs:
    if isinstance(o, dict):
        os_name = o.get("os") or o.get("platform") or o.get("system")
        arch = o.get("arch") or o.get("architecture")
        if os_name and arch:
            found.add((str(os_name).lower(), str(arch).lower()))
if ("darwin", "arm64") not in found:
    print("FAIL: Darwin arm64 observation missing", file=sys.stderr)
    sys.exit(1)
if ("linux", "x86_64") not in found:
    print("FAIL: Linux x86_64 observation missing", file=sys.stderr)
    sys.exit(1)
qual = data.get("macos_runtime_qualification")
if qual != "pending":
    print("FAIL: macos_runtime_qualification not pending: %r" % (qual,), file=sys.stderr)
    sys.exit(1)
PY

# Negative control: empty directory must exercise and verify same jar check (nonzero and targeted diagnostic)
NEG_OUT="$TMP/neg.out"
bash experiments/e6/verify-runtimes.sh "$TMP/neg-out" "$EMPTY" >"$NEG_OUT" 2>&1
neg_rc=$?
[ "$neg_rc" -ne 0 ] || fail "negative control unexpectedly succeeded"
grep -qF 'runtime-1.3.1.jar' "$NEG_OUT" || fail "negative control lacks targeted diagnostic: $(cat "$NEG_OUT")"

# Same-host control: copy physical Bash executable and require a matching-file outcome
BASH_SRC="$(command -v bash)"
[ -n "$BASH_SRC" ] && [ -f "$BASH_SRC" ] || fail "same-host control: bash not found on PATH"
if [ "$(uname -s)" = "Darwin" ] && [ ! -f "$BASH_SRC" ]; then
  BASH_SRC="/bin/bash"
  [ -f "$BASH_SRC" ] || fail "same-host control: /bin/bash not found"
fi
BASH_COPY="$TMP/bash-copy"
cp "$BASH_SRC" "$BASH_COPY" || fail "same-host control: cannot copy $BASH_SRC"
PROBE_OUT="$TMP/probe-out"
mkdir -p "$PROBE_OUT"
WRONG_ARCH_BINARY="$BASH_COPY" bash experiments/e6/probe.sh "$PROBE_OUT" >"$TMP/probe.log" 2>&1
probe_rc=$?
# probe may exit nonzero due to missing tools; we only require the file classification
[ -f "$PROBE_OUT/wrong-arch-result.txt" ] || fail "same-host control: wrong-arch-result.txt missing"
[ "$(cat "$PROBE_OUT/wrong-arch-result.txt")" = "match" ] || fail "same-host control: expected match, got: $(cat "$PROBE_OUT/wrong-arch-result.txt")"

case "$(uname -s)" in
  Linux) target="arm64-apple-darwin" ;;
  Darwin) target="x86_64-unknown-linux-gnu" ;;
  *) fail "unsupported host OS" ;;
esac
TMP="$(mktemp -d)"
printf 'int inert_decl(void);\n' | clang --target="$target" -x c -c -o "$TMP/other-host.o" - || fail "clang target compile failed"
WRONG_ARCH_BINARY="$TMP/other-host.o" bash experiments/e6/probe.sh "$TMP/foreign-probe"
grep -Fx "rejected" "$TMP/foreign-probe/wrong-arch-result.txt" || fail "wrong-arch not rejected"
grep -E "incompatible OS|architecture" "$TMP/foreign-probe/wrong-arch.txt" || fail "missing incompatible OS/arch detail"

# Actual local run is not native Apple proof
echo "NOTE: actual local run is not native Apple proof"

echo "PASS E6"
exit 0
