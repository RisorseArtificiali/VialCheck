#!/bin/sh
set -eu

if [ "$#" -ne 3 ]; then
    echo "usage: $0 COMPILER STORE CLANG" >&2
    exit 2
fi

root=$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)
out=$(mktemp -d "${TMPDIR:-/tmp}/blood-build-test.XXXXXX")
trap 'rm -rf "$out"' EXIT HUP INT TERM
sh "$root/build.sh" "$out"

python3 - "$out/vialcheck" "$out" "$root" "$1" "$2" "$3" <<'PY'
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import platform

cli, output, root, compiler, store, clang = map(Path, sys.argv[1:])
project = output / "project with spaces"
shutil.copytree(root / "frontends/blood/examples/budget", project)
env = dict(os.environ, BLOOD_CC=str(clang), BLOOD_OFFLINE="1")

def command(args, *, check=True):
    return subprocess.run(
        [str(arg) for arg in args], text=True, capture_output=True,
        check=check, env=env, timeout=240,
    )

def verify(label, *args, ok=True, mode=None):
    result = command([cli, *args, "--project", project], check=False)
    print(label, f"exit={result.returncode}", result.stdout.strip(), result.stderr.strip(), flush=True)
    assert (result.returncode == 0) == ok, label
    report = json.loads(result.stdout)
    assert report["schema_version"] == 1 and report["ok"] is ok, report
    if mode is not None:
        assert report["mode"] == mode, report
    if ok:
        manifest = Path(report["manifest"])
        assert manifest.is_absolute() and manifest.is_file(), report
        assert hashlib.sha256(manifest.read_bytes()).hexdigest() == report["identity"], report
    return report

pin = {
    "schema_version": 1, "tool": "blood", "strategy": "instrumented",
    "version": command([compiler, "--version"]).stdout.strip(),
    "target": ("linux-x86_64" if platform.system() == "Linux" and platform.machine() == "x86_64" else "macos-arm64" if platform.system() == "Darwin" and platform.machine() == "arm64" else None), "capabilities": ["wasm", "bir-capture"],
    "digest": hashlib.sha256(compiler.read_bytes()).hexdigest(),
    "store_digest": command([cli, "toolchain", "fingerprint", store]).stdout.strip(),
}
lockfile = output / "pin.json"
lockfile.write_text(json.dumps(pin))
install = command([cli, "toolchain", "install", lockfile, compiler, store, project], check=False)
assert install.returncode == 0, (install.returncode, install.stdout, install.stderr)
installed = project / ".vialcheck/toolchains" / pin["digest"] / pin["store_digest"]
config = project / "vialcheck.toml"
base = "[blood]\npackage = \"budget\"\ntype_metadata = \"(u32,u32) to u64\"\neffects = []\n"
config.write_text(base)
first = verify("Native default", mode="native")
first_manifest = Path(first["manifest"])
assert first["profile"] == "development" and first["capture_profile"] == "minimal"
assert verify("Native reuse", "--no-build", mode="reuse")["identity"] == first["identity"]
second = verify("Native forced build", "build", "--rebuild", mode="native")
assert second["identity"] != first["identity"] and first_manifest.exists()

front = output / "standalone exporter"
shutil.copytree(root / "frontends/blood", front)
exporter = output / "paired exporter"
built = subprocess.run(
    ["blood", "--all-errors", "build", "--dev", "capture_cli.main", "-o", str(exporter)],
    cwd=front, env=dict(env, BLOOD_CC=os.environ.get("BLOOD_CC", str(clang))), text=True, capture_output=True, timeout=120,
)
assert built.returncode == 0, built.stderr
delegate = project / "delegate.sh"
delegate.write_text("""#!/bin/sh
set -eu
[ "$#" -eq 1 ] && [ "$1" = "argument with spaces" ]
printf 'invoked\\n' >> "$PWD/delegate.invoked"
exec "$FIXTURE_EXPORTER" "$FIXTURE_COMPILER" "$BLOOD_CC" "$FIXTURE_STORE" "$PWD" budget minimal "$VIALCHECK_CAPTURE_DIR" "$FIXTURE_DIGEST" "(u32,u32) to u64"
""")
env.update(
    FIXTURE_EXPORTER=str(exporter), FIXTURE_COMPILER=str(installed / "blood"),
    FIXTURE_STORE=str(installed / "std-store"), FIXTURE_DIGEST=pin["digest"],
)
delegate_config = base + '\n[build]\ncommand = ["/bin/sh", "./delegate.sh", "argument with spaces"]\n'
config.write_text(delegate_config)
marker = project / "delegate.invoked"
assert not marker.exists()
assert verify("Explicit artifact takes precedence", "--manifest", first_manifest, mode="prebuilt")["identity"] == first["identity"]
assert not marker.exists()
delegated = verify("Delegated literal arguments", mode="delegated")
assert marker.read_text() == "invoked\n"
assert verify("Delegated reuse", "--no-build", mode="reuse")["identity"] == delegated["identity"]
assert marker.read_text() == "invoked\n"

receipt = project / ".vialcheck/builds/development/current.json"
before = receipt.read_bytes()
delegate.write_text("""#!/bin/sh
set -eu
mkdir "$VIALCHECK_CAPTURE_DIR"
printf 'partial bytes\\n' > "$VIALCHECK_CAPTURE_DIR/consume.bir"
printf 'controlled delegated failure\\n' >&2
exit 43
""")
failure = verify("Failed rebuild retains receipt", "--rebuild", ok=False, mode="delegated")
assert "controlled delegated failure" in failure["diagnostic"] and receipt.read_bytes() == before
(project / "budget.blood").write_text("modified source")
verify("Reuse rejects stale source", "--no-build", ok=False, mode="reuse")
assert receipt.read_bytes() == before
print("CLI BUILD MODES VERIFIED", flush=True)
PY
