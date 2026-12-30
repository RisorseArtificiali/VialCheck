#!/bin/bash
# VialCheck issue #5: archive audit. Fail-closed: any .olean in the staging tree
# is unapproved and rejected. Exit 1 = policy rejection (REJECT), exit 2 = audit failure.
# Usage: audit.sh STAGING_DIR
set -euo pipefail

STAGING="${1:?usage: audit.sh STAGING_DIR}"
if [ ! -d "$STAGING" ]; then
  echo "FAIL: staging dir not found: $STAGING" >&2
  exit 2
fi
STAGING="$(cd "$STAGING" 2>/dev/null && pwd -P)" || {
  echo "FAIL: staging dir not accessible: $1" >&2
  exit 2
}

set +e
FOUND=$(find "$STAGING" -name '*.olean' -print 2>/dev/null | sort)
FIND_EXIT=${PIPESTATUS[0]}
set -e
if [ "$FIND_EXIT" -ne 0 ]; then
  echo "FAIL: audit could not enumerate staging tree (find exit $FIND_EXIT)" >&2
  exit 2
fi

if [ -n "$FOUND" ]; then
  echo "REJECT: unapproved compiled module(s) present:" >&2
  echo "$FOUND" >&2
  exit 1
fi

echo "ACCEPT: staging tree clean"
exit 0
