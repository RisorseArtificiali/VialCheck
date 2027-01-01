#!/usr/bin/env bash
set -euo pipefail

tools=${1:?usage: bootstrap-linux.sh OUT_DIR}
test "$(uname -s)-$(uname -m)" = Linux-x86_64
mkdir -p "$tools/blood" "$tools/wasm"
cd "$tools/blood"
asset=blood-0.0.26-linux-x86_64.tar.gz
base=https://github.com/anomalyco/blood/releases/download/v0.0.26
curl -fsSLo "$asset" "$base/$asset"
curl -fsSLo SHA256SUMS.txt "$base/SHA256SUMS.txt"
grep -F "$asset" SHA256SUMS.txt | sha256sum -c -
tar -xzf "$asset"
blood_bin=$(find . -type f -name blood -print | sed -n '1p')
test -n "$blood_bin"
blood_dir=$(cd "$(dirname "$blood_bin")" && pwd)
test -d "$blood_dir/std-store"
printf '%s\n' "$blood_dir" >> "$GITHUB_PATH"
printf 'BLOOD_STD_STORE=%s/std-store\n' "$blood_dir" >> "$GITHUB_ENV"

cd "$tools/wasm"
asset=wasm-tools-1.251.0-x86_64-linux.tar.gz
curl -fsSLo "$asset" "https://github.com/bytecodealliance/wasm-tools/releases/download/v1.251.0/$asset"
printf '%s  %s\n' 08d523676ec71d9afbae05aa4255041ce91bf2d325d87b7e722d190d558be689 "$asset" | sha256sum -c -
tar -xzf "$asset"
wasm_bin=$(find . -type f -name wasm-tools -print | sed -n '1p')
test -n "$wasm_bin"
(cd "$(dirname "$wasm_bin")" && pwd) >> "$GITHUB_PATH"
