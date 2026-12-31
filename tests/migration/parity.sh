#!/usr/bin/env bash
set -euo pipefail

# Resolve repo root: two levels above tests/migration (this file lives at tests/migration/parity.sh)
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/../.." && pwd)"
cd "${REPO_ROOT}"

SUITES=(
  "tests/migration/numeric.sh"
  "tests/migration/protocol.sh"
  "tests/migration/sequence.sh"
  "tests/acceptance/runtime/verify.sh"
  "tests/migration/proofs.sh"
  "tests/migration/replay.sh"
)

for suite in "${SUITES[@]}"; do
  echo "==> Running ${suite}"
  if bash "${suite}"; then
    :
  else
    status=$?
    echo "FAIL MIGRATION PARITY: ${suite} exited with status ${status}" >&2
    exit "${status}"
  fi
done

echo "PASS MIGRATION PARITY"
