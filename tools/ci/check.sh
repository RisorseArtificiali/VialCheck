#!/bin/sh
# Focused CI entry point for issue #8.
# Runs smoke checks plus README and schema checks (must pass) and negative controls (must fail).
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"

echo "== smoke =="
sh build.sh build >/dev/null
./build/vialcheck validate wasm tests/acceptance/foundation/empty.wasm
if ./build/vialcheck validate wasm tests/acceptance/foundation/truncated.wasm; then
  echo "truncated module unexpectedly passed" >&2; exit 1
else
  echo "truncated module rejected (expected)"
fi

echo "== README example check (must pass) =="
bash tools/ci/check-readme.sh

echo "== schema check (must pass) =="
bash tools/ci/check-schema.sh

echo "== negative controls (must fail) =="
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

# README negative control: mutated README in a temp copy must fail check-readme.
cp -r . "$TMP/repo"
sed -i.bak 's|vialcheck validate wasm tests/acceptance/foundation/empty.wasm|vialcheck validate wasm tests/acceptance/foundation/does-not-exist.wasm|' "$TMP/repo/README.md"
if (cd "$TMP/repo" && bash tools/ci/check-readme.sh); then
  echo "unexpected: README negative control passed" >&2
  exit 1
else
  echo "README negative control failed as expected"
fi

# Schema negative control: stub binary emitting malformed envelope must fail check-schema.
STUB="$TMP/stub-vialcheck"
cat > "$STUB" <<'STUB'
#!/bin/sh
echo '{"schema_version":1,"input_kind":"wasm","ok":true}'
STUB
chmod +x "$STUB"
set +e
OUT="$(VIALCHECK_BIN="$STUB" bash tools/ci/check-schema.sh 2>&1)"
RC=$?
set -e
if [ "$RC" -eq 0 ]; then
  echo "unexpected: schema negative control passed" >&2
  exit 1
fi
echo "$OUT" | grep -q 'check-schema: invalid envelope' || { echo "unexpected: schema negative control failed with wrong message" >&2; exit 1; }
echo "schema negative control failed as expected"

echo "== check complete =="
