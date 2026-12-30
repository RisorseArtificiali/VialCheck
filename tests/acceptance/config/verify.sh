#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$root"
d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT
mkdir -p "$d/plain" "$d/mixed" "$d/new"
sh build.sh "$d"
printf '\000asm\001\000\000\000' > "$d/valid.wasm"
"$d/vialcheck" validate wasm "$d/valid.wasm" > "$d/validate-out"
python3 -c 'import json,sys; d=sys.argv[1]; out=json.load(open(d+"/validate-out")); assert out.get("verdict")=="valid" and out.get("bir_available") is False, out' "$d"

touch "$d/mixed/package.blood" "$d/mixed/Cargo.toml"
printf 'profile = "ci"\n' > "$d/plain/vialcheck.toml"
printf 'profile = "quick"\n' > "$d/plain/alt.toml"

cd "$d/plain"
"$d/vialcheck" > "$d/default"
"$d/vialcheck" verify > "$d/verify"
cmp "$d/default" "$d/verify"
"$d/vialcheck" config show --release > "$d/release-a"
"$d/vialcheck" config show --profile release > "$d/release-b"
cmp "$d/release-a" "$d/release-b"
"$d/vialcheck" config show --config alt.toml > "$d/alternate"
python3 - "$d" <<'PY_TEST'
import json, pathlib, sys
p=pathlib.Path(sys.argv[1])
default=json.loads((p/'default').read_text())
assert default['command']=='verify' and default['profile']=='ci', default
release=json.loads((p/'release-a').read_text())
assert release['profile']=='release' and release['profile_origin']=='cli', release
alternate=json.loads((p/'alternate').read_text())
assert alternate['profile']=='quick' and str(alternate['config_origin']).endswith('alt.toml'), alternate
PY_TEST
if "$d/vialcheck" config show --project "$d/mixed" > "$d/ambiguous" 2>&1; then exit 31; fi
grep -i 'ambiguous' "$d/ambiguous"
if "$d/vialcheck" --release --profile ci > "$d/conflict" 2>&1; then exit 32; fi
grep -i 'conflict' "$d/conflict"
"$d/vialcheck" init --project "$d/new" --preview
test ! -e "$d/new/vialcheck.toml"
"$d/vialcheck" init --project "$d/new" --yes
test -s "$d/new/vialcheck.toml"
printf '\n# Local choice\n' >> "$d/new/vialcheck.toml"
cp "$d/new/vialcheck.toml" "$d/expected.toml"
"$d/vialcheck" init --project "$d/new" --yes
cmp "$d/expected.toml" "$d/new/vialcheck.toml"

echo PASS
