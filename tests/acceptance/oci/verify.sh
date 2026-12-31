#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
output=${1:-$(mktemp -d)}
unset PYTHONOPTIMIZE
mkdir -p "$output"
output=$(cd -- "$output" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

version=0.7.0-oci
platform=linux-x86_64
runtime=${OCI_RUNTIME:-docker}

# --- build the qualified Linux-native package (the image inputs) ------------
bash "$root/packaging/native/build.sh" "$version" "$platform" "$output/native" \
    > "$output/native-build.log" 2>&1
mkdir -p "$work/context"
tar -xzf "$output/native/vialcheck-$version-$platform.tar.gz" -C "$work/context"
context="$work/context/vialcheck-$version-$platform"
revision=$(cd "$root" && git rev-parse HEAD)
native_sha=$(python3 -c 'import json,sys; m=json.load(open(sys.argv[1])); print([c for c in m["components"] if c["name"]=="vialcheck"][0]["sha256"])' \
    "$context/inventory/manifest.json")

# --- build the image from the qualified inputs ------------------------------
"$runtime" build \
    --build-arg VERSION="$version" \
    --build-arg REVISION="$revision" \
    --build-arg NATIVE_BINARY_SHA256="$native_sha" \
    -f "$root/packaging/oci/Containerfile" \
    -t "vialcheck:$version" "$context" > "$output/image-build.log" 2>&1
image_id=$("$runtime" inspect --format '{{.Id}}' "vialcheck:$version")

# --- identity: the image matches the native package it was built from -------
"$runtime" inspect --format '{{json .Config.Labels}}' "vialcheck:$version" \
    > "$output/image-labels.json"
"$runtime" inspect --format '{{.Architecture}} {{.Os}}' "vialcheck:$version" \
    > "$output/image-arch.txt"
python3 - "$output" "$version" "$native_sha" "$revision" <<'PYTHON'
import json
import sys
from pathlib import Path

out, version, native_sha, revision = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
labels = json.loads((Path(out) / "image-labels.json").read_text())
assert labels.get("org.opencontainers.image.version") == version, labels
assert labels.get("org.opencontainers.image.revision") == revision, labels
assert labels.get("org.vialcheck.native_binary_sha256") == native_sha, labels
arch = (Path(out) / "image-arch.txt").read_text().split()
assert arch == ["amd64", "linux"], arch
print("identity verified")
PYTHON

# --- layer inventory and declared-contents check ----------------------------
"$runtime" inspect --format '{{json .RootFS.Layers}}' "vialcheck:$version" \
    > "$output/image-layers.json"
"$runtime" run --rm --entrypoint /bin/sh "vialcheck:$version" \
    -c 'find /opt/vialcheck /usr/local/bin -type f | sort' \
    > "$output/image-contents.txt" 2>&1
python3 - "$output" <<'PYTHON'
import sys
from pathlib import Path
contents = (Path(sys.argv[1]) / "image-contents.txt").read_text()
required = [
    "/usr/local/bin/vialcheck",
    "/opt/vialcheck/share/vialcheck/examples/empty.wasm",
    "/opt/vialcheck/THIRD-PARTY-NOTICES.md",
    "/opt/vialcheck/LICENSE",
    "/opt/vialcheck/VERSION",
    "/opt/vialcheck/share/doc/INSTALL.md",
    "/opt/vialcheck/inventory/manifest.json",
    "/opt/vialcheck/inventory/SHA256SUMS",
]
lines = contents.splitlines()
for path in required:
    assert path in lines, f"missing declared content: {path}"
banned = ["/home/", "/project", "talos-", ".git"]
for banned_token in banned:
    hits = [line for line in lines if banned_token in line]
    assert not hits, f"undeclared content present: {hits}"
print("declared contents verified")
PYTHON

# The image's copied inventory must carry the added required-notice and
# external records (wasmtime and the explicitly optional endive).
"$runtime" run --rm --entrypoint /bin/cat "vialcheck:$version"     /opt/vialcheck/inventory/manifest.json > "$output/image-manifest.json"
python3 - "$output/image-manifest.json" <<'PYTHON'
import json
import sys
manifest = json.loads(open(sys.argv[1], encoding="utf-8").read())
externals = manifest["externals"]
for name in ("blood", "wasm-tools", "lean", "clang", "wasmtime", "endive"):
    matches = [e for e in externals if name in e["name"].lower()]
    assert matches, f"external {name} missing from the image inventory"
    assert all(e.get("obtain") for e in matches), externals
assert any("explicitly optional" in e["name"] or "explicitly optional" in e.get("obtain", "")
           for e in externals if "endive" in e["name"].lower()), \
    "endive must be recorded as explicitly optional"
print("image inventory externals verified")
PYTHON

# --- 2.6-17: an empty external-tool cache exposes the missing tool ----------
project="$work/project"; mkdir -p "$project"
cp "$context/share/vialcheck/examples/empty.wasm" "$project/"
cache="$work/cache"; mkdir -p "$cache"          # the empty external-tool cache
status=0
bash "$root/packaging/oci/smoke.sh" "$runtime" "vialcheck:$version" \
    "$project" "$cache" > "$output/smoke-empty-cache.log" 2>&1 || status=$?
if [ "$status" -eq 0 ]; then
    echo "the smoke command succeeded without the required external tool" >&2
    exit 1
fi
grep -q '"verdict":"validator_unavailable"' "$output/smoke-empty-cache.log"

# --- 2.6-16: the documented command runs the example from a mounted project -
mkdir -p "$cache/bin"
cp "$(command -v wasm-tools)" "$cache/bin/wasm-tools"
bash "$root/packaging/oci/smoke.sh" "$runtime" "vialcheck:$version" \
    "$project" "$cache" > "$output/smoke-populated-cache.log" 2>&1
grep -q '"ok":true' "$output/smoke-populated-cache.log"
grep -q '"verdict":"valid"' "$output/smoke-populated-cache.log"

# --- 2.6-18: the audit -------------------------------------------------------
{
    echo "# OCI distribution audit"
    echo "revision: $revision"
    echo "native package: vialcheck-$version-$platform (built by packaging/native/build.sh)"
    echo "native binary sha256: $native_sha"
    echo "host: $(uname -s)-$(uname -m) ($(uname -r))"
    echo "container: $(cat "$output/image-arch.txt")"
    echo "image id: $image_id"
    echo "runtime: $runtime"
    echo "image layers: $(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))))' "$output/image-layers.json")"
    echo "declared contents: see image-contents.txt (only the reviewed release files)"
    echo "missing-tool control: validator_unavailable diagnostic with an empty /cache/bin"
    echo "toolchain instructions: packaged at /opt/vialcheck/share/doc/INSTALL.md"
    echo "identity: image labels carry the native version, the source revision and the"
    echo "  native binary digest (image-labels.json)"
} > "$output/audit.txt"

echo "OCI PACKAGING ACCEPTANCE VERIFIED"
