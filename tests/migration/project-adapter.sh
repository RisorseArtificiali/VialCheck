#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
EXE="$1"
MODULE="$2"
INIT="$3"
MAP="$ROOT/tests/fixtures/migration/sequence/mapping.json"
INIT_NAME=$(python3 -c "import json;print(json.load(open('$MAP'))['init'])")
STEP_NAME=$(python3 -c "import json;print(json.load(open('$MAP'))['step'])")
STATE_NAME=$(python3 -c "import json;print(json.load(open('$MAP'))['state'])")
"$EXE" instance "$MODULE" "$INIT_NAME" "$STEP_NAME" "$STATE_NAME" "$INIT"
