#!/usr/bin/env bash
set -euo pipefail

# The documented OCI command: run the vialcheck image against a mounted
# project and an external-tool cache. The cache may be empty; the validator
# then reports the missing tool with its specific diagnostic.
#
# The project and the cache are mounted as named volumes populated through
# the runtime API (docker cp): a pane-side bind mount is not visible to a
# daemon running in its own mount namespace, while the API copies the bytes
# into the daemon-side volumes. Everything is removed on exit.
#
# usage: smoke.sh RUNTIME IMAGE PROJECT_DIR TOOLCACHE_DIR

runtime=${1:?usage: smoke.sh RUNTIME IMAGE PROJECT_DIR TOOLCACHE_DIR}
image=${2:?usage: smoke.sh RUNTIME IMAGE PROJECT_DIR TOOLCACHE_DIR}
project=${3:?usage: smoke.sh RUNTIME IMAGE PROJECT_DIR TOOLCACHE_DIR}
cache=${4:?usage: smoke.sh RUNTIME IMAGE PROJECT_DIR TOOLCACHE_DIR}

stamp=$(date +%s%N)
vol_project="vialcheck-oci-smoke-project-$stamp"
vol_cache="vialcheck-oci-smoke-cache-$stamp"
filler="vialcheck-oci-smoke-fill-$stamp"
cleanup() {
    "$runtime" rm -f -v "$filler" > /dev/null 2>&1 || true
    "$runtime" volume rm -f "$vol_project" > /dev/null 2>&1 || true
    "$runtime" volume rm -f "$vol_cache" > /dev/null 2>&1 || true
}
trap cleanup EXIT

"$runtime" volume create "$vol_project" > /dev/null
"$runtime" volume create "$vol_cache" > /dev/null
filler_id=$("$runtime" create --name "$filler" --entrypoint /bin/true \
    -v "$vol_project":/project -v "$vol_cache":/cache "$image")
"$runtime" cp "$project/." "$filler:/project/"
"$runtime" cp "$cache/." "$filler:/cache/"
"$runtime" rm "$filler" > /dev/null

exec "$runtime" run --rm \
    -v "$vol_project":/project:ro \
    -v "$vol_cache":/cache:ro \
    "$image" \
    validate wasm /project/empty.wasm
