#!/usr/bin/env bash
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
bash "$root/tests/user-project/verify.sh" "$work"
python3 - "$work/approval.json" <<'PYTHON'
import json
import sys
from pathlib import Path
approval = json.loads(Path(sys.argv[1]).read_text())
assert approval["profile"] == "release" and approval["decision"]["release_eligible"], approval
PYTHON
echo 'USER PROJECT ACCEPTANCE VERIFIED'
