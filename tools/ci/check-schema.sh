#!/bin/sh
# Schema check: validates the JSON envelope shape from a real run.
# Fails (nonzero) when the envelope is malformed.
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
BIN="${VIALCHECK_BIN:-$ROOT/build/vialcheck}"
[ -x "$BIN" ] || { echo "check-schema: build/vialcheck missing; run make build first" >&2; exit 1; }
OUT="$("$BIN" validate wasm tests/acceptance/foundation/empty.wasm)"
python3 - "$OUT" <<'PY_SCHEMA'
import json, sys

def fail():
    print('check-schema: invalid envelope', file=sys.stderr)
    sys.exit(1)

try:
    data = json.loads(sys.argv[1])
except Exception:
    fail()

if not isinstance(data, dict):
    fail()
required = {'schema_version','input_kind','ok','verdict','available_checks','bir_available','details'}
if set(data.keys()) != required:
    fail()
if not isinstance(data['schema_version'], int) or isinstance(data['schema_version'], bool) or data['schema_version'] != 1:
    fail()
if data['input_kind'] != 'wasm':
    fail()
if data['ok'] is not True:
    fail()
if data['verdict'] != 'valid':
    fail()
if not isinstance(data['available_checks'], list) or data['available_checks'] != ['wasm-validation']:
    fail()
if not isinstance(data['bir_available'], bool) or data['bir_available'] is not False:
    fail()
if data['details'] is not None:
    fail()

print('check-schema: envelope valid')
PY_SCHEMA
