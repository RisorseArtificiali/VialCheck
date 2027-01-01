#!/usr/bin/env bash
# E12 measurement entry: builds the CLI, assembles the workload project and
# drives the study series against the disk client through session.py.
#
# Prerequisites: blood, wasm-tools (CLI build), Lean 4 (LEAN, default
# `lean`), python3. The obligation workload needs no paired capture tools.
#
# Usage: measure.sh OUT_DIR [REPETITIONS]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT"

LEAN=${LEAN:-lean}
REPETITIONS=${2:-5}

command -v blood >/dev/null || { echo "blood not found in PATH" >&2; exit 1; }
command -v wasm-tools >/dev/null || { echo "wasm-tools not found in PATH" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 not found in PATH" >&2; exit 1; }
command -v "$LEAN" >/dev/null || { echo "LEAN executable not found: $LEAN" >&2; exit 1; }

out=$1
mkdir -p "$out"
out=$(cd "$out" && pwd)

sh "$ROOT/build.sh" "$out" >"$out/build.log" 2>&1
cli="$out/vialcheck"

# Workload: the diamond dependency fixture of issue 36, assembled in the
# isolated output directory.
project="$out/project"
mkdir -p "$project"
cp "$ROOT/tests/fixtures/invalidate/GoalSpec.lean" "$project/"
cp "$ROOT/tests/fixtures/invalidate/program.blood" "$project/"
python3 - "$ROOT" "$project" <<'PY'
import hashlib, json, sys
from pathlib import Path
root, project = Path(sys.argv[1]), Path(sys.argv[2])
descriptor = json.loads((root / "tests/fixtures/invalidate/descriptor.json").read_text())
descriptor["specification_sha256"] = hashlib.sha256(
    (project / "GoalSpec.lean").read_bytes()).hexdigest()
(project / "descriptor.json").write_text(json.dumps(descriptor))
PY

python3 "$ROOT/experiments/e12/session.py" --client disk --cli "$cli" \
    --root "$ROOT" --project "$project" --lean "$LEAN" --out "$out/measurements" \
    --repetitions "$REPETITIONS"
