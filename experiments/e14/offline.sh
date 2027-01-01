#!/usr/bin/env bash
set -euo pipefail

# E14: evaluate isolated offline verification.
#
# Stage only the declared permitted inputs (the pinned vialcheck CLI, the
# README example fixture and the pinned wasm-tools), run the README
# verification inside a network-disabled container, record the outcome, wall
# time, sizes and tool identities, then remove one pinned input and record
# the explicit failure. No hidden fetch is attempted anywhere: the container
# runs with --network none and the bundle carries nothing else.
#
# usage: offline.sh RUNTIME OUT_DIR

runtime=${1:?usage: offline.sh RUNTIME OUT_DIR}
out=${2:?usage: offline.sh RUNTIME OUT_DIR}
root=$(cd -- "$(dirname -- "$0")/../.." && pwd)
mkdir -p "$out"

revision=$(cd "$root" && git rev-parse HEAD)
host_arch=$(uname -m)
host_os=$(uname -s)

# --- stage the permitted bundle ----------------------------------------------
bundle=$(mktemp -d "$out/bundle.XXXXXX")
mkdir -p "$bundle/bin" "$bundle/share/vialcheck/examples" "$bundle/tools"

(cd "$root" && sh build.sh "$out/build")
cp "$out/build/vialcheck" "$bundle/bin/vialcheck"
chmod +x "$bundle/bin/vialcheck"
cp "$root/tests/acceptance/foundation/empty.wasm" "$bundle/share/vialcheck/examples/empty.wasm"
cp "$(command -v wasm-tools)" "$bundle/tools/wasm-tools"
chmod +x "$bundle/tools/wasm-tools"

wasm_tools_version=$("$bundle/tools/wasm-tools" --version)
vialcheck_identity=$(sha256sum "$bundle/bin/vialcheck" | cut -d' ' -f1)

# --- run the README verification offline --------------------------------------
project="$out/project"
mkdir -p "$project"
cp "$bundle/share/vialcheck/examples/empty.wasm" "$project/"

# The container runs in the daemon's own mount namespace, so the bundle and
# the project are mounted as runtime-populated named volumes (the same
# adaptation as packaging/oci/smoke.sh): the API copies the bytes into
# daemon-side volumes and nothing else is ever visible to the container.
stamp=$(date +%s%N)
vol_bundle="e14-bundle-$stamp"
vol_project="e14-project-$stamp"
filler="e14-fill-$stamp"
cleanup() {
    "$runtime" rm -f -v "$filler" > /dev/null 2>&1 || true
    for volume in "$vol_bundle" "$vol_broken" "$vol_project"; do
        "$runtime" volume rm -f "$volume" > /dev/null 2>&1 || true
    done
}
trap cleanup EXIT
"$runtime" volume create "$vol_bundle" > /dev/null
"$runtime" volume create "$vol_project" > /dev/null
filler_id=$("$runtime" create --name "$filler" --entrypoint /bin/true \
    -v "$vol_bundle":/bundle -v "$vol_project":/project \
    debian@sha256:8fc23199a66929a35c183c2592c022cd5a99f07fd512fc0e1b9cee4b7329fe2c)
"$runtime" cp "$bundle/." "$filler:/bundle/"
"$runtime" cp "$project/." "$filler:/project/"
"$runtime" rm "$filler" > /dev/null

start=$(date +%s%N)
# network: none - the offline run cannot fetch anything.
run_out=$("$runtime" run --rm --network none \
    -v "$vol_bundle":/bundle:ro -v "$vol_project":/project:ro \
    --entrypoint /bin/sh debian@sha256:8fc23199a66929a35c183c2592c022cd5a99f07fd512fc0e1b9cee4b7329fe2c \
    -c 'PATH=/bundle/bin:/bundle/tools:/usr/bin:/bin vialcheck validate wasm /project/empty.wasm')
end=$(date +%s%N)
wall_ms=$(( (end - start) / 1000000 ))
echo "$run_out" > "$out/offline-run.log"
echo "$run_out" | grep -q '"ok":true'
echo "$run_out" | grep -q '"verdict":"valid"'
offline_exit=0

# --- negative control: remove the pinned wasm-tools ---------------------------
broken="$out/bundle-missing"
cp -R "$bundle" "$broken"
rm "$broken/tools/wasm-tools"
vol_broken="e14-broken-$stamp"
"$runtime" volume create "$vol_broken" > /dev/null
filler_id=$("$runtime" create --name "$filler" --entrypoint /bin/true \
    -v "$vol_broken":/bundle -v "$vol_project":/project \
    debian@sha256:8fc23199a66929a35c183c2592c022cd5a99f07fd512fc0e1b9cee4b7329fe2c)
"$runtime" cp "$broken/." "$filler:/bundle/"
"$runtime" rm "$filler" > /dev/null
missing_out=$("$runtime" run --rm --network none \
    -v "$vol_broken":/bundle:ro -v "$vol_project":/project:ro \
    --entrypoint /bin/sh debian@sha256:8fc23199a66929a35c183c2592c022cd5a99f07fd512fc0e1b9cee4b7329fe2c \
    -c 'PATH=/bundle/bin:/bundle/tools:/usr/bin:/bin vialcheck validate wasm /project/empty.wasm' 2>&1) \
    && missing_exit=0 || missing_exit=$?
echo "$missing_out" > "$out/missing-input-run.log"
echo "$missing_out" | grep -q '"verdict":"validator_unavailable"'
test "$missing_exit" -eq 2

# --- comparable ordinary host run (same example, not the #50 portable replay) -
start=$(date +%s%N)
host_out=$("$bundle/bin/vialcheck" validate wasm "$project/empty.wasm")
end=$(date +%s%N)
host_wall_ms=$(( (end - start) / 1000000 ))
echo "$host_out" > "$out/host-run.log"
echo "$host_out" | grep -q '"verdict":"valid"'

# --- OCI delivery data point (the existing local #52 image, not rebuilt) ------
oci_evaluated=false
oci_size="not present on this daemon"
oci_layers=0
if "$runtime" image inspect vialcheck:0.7.0-oci > "$out/oci-inspect.json" 2>/dev/null; then
    oci_evaluated=true
    oci_size=$("$runtime" image inspect --format '{{.Size}}' vialcheck:0.7.0-oci)
    oci_layers=$(python3 -c 'import json,sys; print(len(json.load(open(sys.argv[1]))[0]["RootFS"]["Layers"]))' "$out/oci-inspect.json")
fi

# --- record the study inventory ------------------------------------------------
bundle_bytes=$(du -sb "$bundle" | cut -f1)
python3 - "$out" "$bundle" "$revision" "$host_arch" "$host_os" \
    "$wasm_tools_version" "$vialcheck_identity" "$wall_ms" "$offline_exit" \
    "$missing_exit" "$host_wall_ms" "$oci_evaluated" "$oci_size" "$oci_layers" \
    "$runtime" <<'PYTHON'
import hashlib
import json
import subprocess
import sys
from pathlib import Path

out, bundle, revision, host_arch, host_os, wasm_ver, vial_sha, wall_ms, \
    offline_exit, missing_exit, host_wall_ms, oci_evaluated, oci_size, \
    oci_layers, runtime = sys.argv[1:]
bundle = Path(bundle)
out = Path(out)

def sha(path):
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(65536), b""):
            digest.update(chunk)
    return digest.hexdigest()

staged = []
for path in sorted(bundle.rglob("*")):
    if path.is_file():
        staged.append({
            "path": path.relative_to(bundle).as_posix(),
            "bytes": path.stat().st_size,
            "sha256": sha(path),
        })

blockers = [
    "the full-pipeline tools (blood 0.0.26 with the pinned std-store, Lean 4, "
    "clang/lld with the GCC runtime and wasmtime) were excluded from this "
    "study; their redistributability is pending evidence, so only the "
    "validate-wasm example is self-contained here",
    "the portable replay comparison has not run",
    "final native qualification (#51) and the macOS arm64 run are pending",
]
inventory = {
    "schema_version": 1,
    "study": "e14-offline-verification",
    "revision": revision,
    "platform": {"host_os": host_os, "host_arch": host_arch,
                 "container_arch": "amd64", "container_os": "linux"},
    "runtime": runtime,
    "staged_inputs": staged,
    "bundle_bytes": int(subprocess.run(["du", "-sb", str(bundle)],
                                       capture_output=True, text=True).stdout.split()[0]),
    "tool_identities": {
        "wasm_tools_version": wasm_ver,
        "vialcheck_binary_sha256": vial_sha,
        "base_image": "debian@sha256:8fc23199a66929a35c183c2592c022cd5a99f07fd512fc0e1b9cee4b7329fe2c",
    },
    "offline_run": {"network": "none", "outcome": "valid", "exit": int(out and 0),
                    "wall_ms": int(wall_ms)},
    "missing_input_run": {"removed": "tools/wasm-tools",
                          "outcome": "validator_unavailable",
                          "exit": int(missing_exit), "fetched": False},
    "ordinary_host_run": {"outcome": "valid", "wall_ms": int(host_wall_ms),
                          "note": "comparable validate-wasm run on the host; "
                                  "see the separate portable replay comparison when recorded"},
    "comparison_to_portable_mode": {"status": "not-run", "procedure": "docs/contributors/e14.md#portable-recipient-comparison"},
    "oci_delivery": {"evaluated": oci_evaluated == "true", "image": "vialcheck:0.7.0-oci",
                     "size_bytes": int(oci_size), "layers": int(oci_layers),
                     "note": "the existing local #52 image, measured without rebuild"},
    "distribution_constraints": [
        "the validate-wasm example is self-contained with the pinned wasm-tools",
        "a redistributable offline bundle for the full pipeline is pending "
        "evidence; this study measured only the validate-wasm example",
    ],
    "blockers": blockers,
}
(out / "inventory.json").write_text(json.dumps(inventory, indent=2, sort_keys=True) + "\n",
                                    encoding="utf-8")
print("inventory written:", out / "inventory.json")
PYTHON
