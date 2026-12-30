#!/bin/sh
# Schema check: validates the JSON envelope shape from a real run.
# Fails (nonzero) when the envelope is malformed.
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT"
BIN="${VIALCHECK_BIN:-$ROOT/build/vialcheck}"
[ -x "$BIN" ] || { echo "check-schema: build/vialcheck missing; run make build first" >&2; exit 1; }
python3 - "$BIN" <<'PY_SCHEMA'
import json, subprocess, sys

BIN = sys.argv[1]

def fail():
    print('check-schema: invalid envelope', file=sys.stderr)
    sys.exit(1)

def reject_duplicates(pairs):
    obj = {}
    for k, v in pairs:
        if k in obj:
            raise ValueError('duplicate key: %s' % k)
        obj[k] = v
    return obj

def reject_constant(x):
    raise ValueError('nonstandard constant: %s' % x)

try:
    proc = subprocess.run([BIN, 'validate', 'wasm', 'tests/acceptance/foundation/empty.wasm'],
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE)
except OSError:
    fail()
if proc.returncode != 0:
    fail()

try:
    data = json.loads(proc.stdout.decode('utf-8'), object_pairs_hook=reject_duplicates, parse_constant=reject_constant)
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
