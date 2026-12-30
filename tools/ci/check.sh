#!/bin/sh
# Focused CI entry point for issue #8.
# Thin wrapper around the acceptance verifier; preserves optional output-dir args.
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
exec bash "$ROOT/tests/acceptance/ci/verify.sh" "$@"
