#!/bin/sh
set -eu

BLOOD_SOURCE="${BLOOD_SOURCE:-/blood}"
OUTPUT_EXECUTABLE="${OUTPUT_EXECUTABLE:-}"

if [ -z "$OUTPUT_EXECUTABLE" ]; then
  echo "OUTPUT_EXECUTABLE is required" >&2
  exit 2
fi

PIN="73ee570cb60ec9e75c1a8ac42b35076f7a96a8bd"

if ! git -C "$BLOOD_SOURCE" cat-file -e "$PIN^{commit}" 2>/dev/null; then
  echo "pinned revision $PIN not found in $BLOOD_SOURCE" >&2
  exit 2
fi

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

git -C "$BLOOD_SOURCE" archive "$PIN" | tar -x -C "$TMP"

SRC="$TMP/compiler/vialcheck_bir_evaluate.blood"
cp "$(dirname "$0")/evaluate.blood" "$SRC"

python3 - "$TMP/compiler/drive/cli.blood" <<'PY'
import sys
path = sys.argv[1]
with open(path, 'r') as f:
    text = f.read()
needle = '    let fast_args = provide { std.sys.SystemEnv } { std.os.args() }'
count = text.count(needle)
if count != 1:
    print(f"expected exactly one fast_args line, found {count}", file=sys.stderr)
    sys.exit(2)
insert = needle + '\n    if fast_args.len() == 5 && fast_args[0] == "--vialcheck-bir" {\n        return provide { std.os.Libc } { vialcheck.bir.run_call(fast_args[1], fast_args[2], fast_args[3], fast_args[4]) };\n    }'
insert += '\n    if fast_args.len() == 3 && fast_args[0] == "--vialcheck-bir-layout" {\n        return provide { std.os.Libc } { vialcheck.bir.inspect_layout(fast_args[1], fast_args[2]) };\n    }'
insert += '\n    if fast_args.len() == 3 && fast_args[0] == "--vialcheck-bir-debit" {\n        return provide { std.os.Libc } { vialcheck.bir.inspect_debit(fast_args[1], fast_args[2]) };\n    }'
text = text.replace(needle, insert, 1)
with open(path, 'w') as f:
    f.write(text)
PY

cp "$(dirname "$0")/CaptureLinked.blood" "$TMP/compiler/emit/vialcheck_capture_linked.blood"
python3 - "$TMP/compiler/emit/build.blood" 'let (plan, inp, scan) = emit_build_direct_input_scanned_labeled_for(' 'let (plan, inp, _, fn_rows) = emit_build_direct_input_labeled(' <<'PY_HOOK'
import sys
from pathlib import Path

path = Path(sys.argv[1])
lines = path.read_text().splitlines(keepends=True)
indexes = []
for marker in sys.argv[2:]:
    matches = [i for i, line in enumerate(lines) if marker in line]
    if len(matches) != 1:
        raise SystemExit(f"expected exactly one build anchor: {marker}")
    indexes.extend(matches)
for index in sorted(indexes, reverse=True):
    original = lines[index]
    indent = original[:len(original) - len(original.lstrip())]
    lines.insert(index, indent + "hemokaizen_capture_linked(prog)?\n")
path.write_text("".join(lines))
PY_HOOK


OUT_ABS="$(cd "$(dirname "$OUTPUT_EXECUTABLE")" && pwd)/$(basename "$OUTPUT_EXECUTABLE")"

HOME_TMP="$(mktemp -d)"
trap 'rm -rf "$TMP" "$HOME_TMP"' EXIT

cd "$TMP"
BLOOD_STD_STORE=0 HOME="$HOME_TMP" blood --all-errors build --dev blood.drive.main -o "$OUT_ABS"

BLOOD_STD_STORE=0 HOME="$HOME_TMP" "$OUT_ABS" build --std-store "${OUTPUT_STD_STORE:?OUTPUT_STD_STORE is required}"

echo "$OUT_ABS"
