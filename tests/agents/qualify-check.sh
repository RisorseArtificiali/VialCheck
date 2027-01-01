#!/usr/bin/env bash
# Affected behavior check for the qualification snapshot.
#
# Captures the program in this snapshot with the paired tools and compares
# its observations with the approved executable specification on the pinned
# cases. Exits 0 only when every case matches; each case and its verdict is
# printed.
#
# Prerequisites: Lean 4 (LEAN, default `lean`), python3, and the paired
# capture tools CAPTURE_COMPILER, CAPTURE_CLANG, CAPTURE_STD_STORE.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)

LEAN=${LEAN:-lean}
command -v "$LEAN" >/dev/null || { echo "LEAN executable not found: $LEAN" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 not found in PATH" >&2; exit 1; }
: "${CAPTURE_COMPILER:?CAPTURE_COMPILER required}" "${CAPTURE_CLANG:?CAPTURE_CLANG required}" \
    "${CAPTURE_STD_STORE:?CAPTURE_STD_STORE required}"

work=$(mktemp -d "${TMPDIR:-/tmp}/qualify-check.XXXXXX")
trap 'rm -rf "$work"' EXIT

pkg="$work/pkg"
mkdir -p "$pkg"
cp "$here/package.blood" "$pkg/"
cp "$here/fixture.blood" "$pkg/qualify_agent.blood"
cp "$here/Specification.lean" "$here/Assumptions.txt" "$pkg/"

compiler_sha=$(sha256sum "$CAPTURE_COMPILER" | cut -d' ' -f1)
"$here/tools/capture_cli" "$CAPTURE_COMPILER" "$CAPTURE_CLANG" "$CAPTURE_STD_STORE" "$pkg" \
    qualify_agent minimal "$work/capture" "$compiler_sha" "(u32,u32) to u64" >&2
python3 "$here/tools/validate_capture.py" "$work/capture" "$CAPTURE_COMPILER" "$pkg" minimal >&2

rc=0
for case in "10 3" "10 10" "0 0" "4294967295 0"; do
    expected=$("$LEAN" --run "$pkg/Specification.lean" $case)
    bir=$("$CAPTURE_COMPILER" --vialcheck-bir "$work/capture/consume.bir" settle $case)
    if [ "$expected" = "$bir" ]; then
        echo "behavior: case($case) matches ($expected)"
    else
        echo "behavior: case($case) MISMATCH (specification $expected, program $bir)"
        rc=1
    fi
done
exit $rc
