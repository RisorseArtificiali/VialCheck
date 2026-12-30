#!/usr/bin/env bash
# Talos external backend for VialCheck.
# Usage: replay.sh <request-json-path>
set -u

BACKEND_ID="talos"
BACKEND_VERSION="1"
APPROVED_ARTIFACT_SHA="3f92c880244f9dfc5b2e3c0edbc11466ef68bafd183b0a8f39d0c8ed37ef748a"
APPROVED_SPEC_SHA="97d13ed3f11e3e0c9fedbab81664275eb74dc11d678b4719776d4b0c597e6a52"
SUPPORTED_PROPERTY="rollback_cannot_refund"
REQUIRED_ASSUMPTIONS="no_imports manual_wat_layout"
TIMEOUT_SECONDS=120

REQUEST_PATH="${1:-}"

python3 - "$REQUEST_PATH" "$BACKEND_ID" "$BACKEND_VERSION" "$APPROVED_ARTIFACT_SHA" "$APPROVED_SPEC_SHA" "$SUPPORTED_PROPERTY" "$REQUIRED_ASSUMPTIONS" "$TIMEOUT_SECONDS" <<'PY'
import json, sys, re, hashlib, os, subprocess

request_path = sys.argv[1]
backend_id = sys.argv[2]
backend_version = sys.argv[3]
approved_artifact_sha = sys.argv[4]
approved_spec_sha = sys.argv[5]
supported_property = sys.argv[6]
required_assumptions_raw = sys.argv[7]
timeout_seconds = int(sys.argv[8])

required_assumptions = sorted(required_assumptions_raw.split())

def emit_result(status, artifact_sha, spec_sha, property_id, assumptions):
    result = {
        "kind": "result",
        "version": 1,
        "backend": {"id": backend_id, "version": backend_version},
        "status": status,
        "artifact": {"sha256": artifact_sha},
        "specification": {"sha256": spec_sha},
        "assumptions": assumptions,
        "property": {"id": property_id},
    }
    print(json.dumps(result))

def fallback_result(status):
    result = {
        "kind": "result",
        "version": 1,
        "backend": {"id": backend_id, "version": backend_version},
        "status": status,
        "artifact": {"sha256": "0" * 64},
        "specification": {"sha256": "0" * 64},
        "assumptions": [],
        "property": {"id": "unknown"},
    }
    print(json.dumps(result))

def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(65536), b""):
            h.update(chunk)
    return h.hexdigest()

def fail_error(msg):
    print("error: " + msg, file=sys.stderr)
    fallback_result("error")
    sys.exit(0)

if not request_path:
    print("error: missing request path argument", file=sys.stderr)
    fallback_result("error")
    sys.exit(0)

if not os.path.isfile(request_path):
    print("error: request file not found: " + request_path, file=sys.stderr)
    fallback_result("error")
    sys.exit(0)

from decimal import Decimal


def _reject_duplicate_keys(pairs):
    obj = {}
    for key, value in pairs:
        if key in obj:
            raise ValueError("duplicate object key: " + key)
        obj[key] = value
    return obj


def _reject_non_json_constant(value):
    raise ValueError("invalid JSON constant: " + value)


try:
    with open(request_path, "r", encoding="utf-8") as f:
        req = json.load(
            f,
            parse_float=Decimal,
            object_pairs_hook=_reject_duplicate_keys,
            parse_constant=_reject_non_json_constant,
        )
except Exception as e:
    print("error: invalid request JSON: " + str(e), file=sys.stderr)
    fallback_result("error")
    sys.exit(0)

def invalid(msg):
    print("error: invalid request shape: " + msg, file=sys.stderr)
    fallback_result("error")
    sys.exit(0)

if not isinstance(req, dict):
    invalid("request is not an object")

allowed = {"kind", "version", "artifact", "specification", "assumptions", "property"}
for k in req:
    if k not in allowed:
        invalid("unexpected field: " + str(k))

for k in ["kind", "version", "artifact", "specification", "assumptions", "property"]:
    if k not in req:
        invalid("missing field: " + k)

if req["kind"] != "request":
    invalid("kind must be 'request'")
if req["version"] != 1 or isinstance(req["version"], bool):
    invalid("version must be 1")

sha_re = re.compile(r"^[0-9a-f]{64}$")

def check_file_obj(obj, name):
    if not isinstance(obj, dict):
        invalid(name + " must be an object")
    for k in obj:
        if k not in {"path", "sha256"}:
            invalid(name + " unexpected field: " + str(k))
    if "path" not in obj or "sha256" not in obj:
        invalid(name + " missing path or sha256")
    if not isinstance(obj["path"], str) or not obj["path"]:
        invalid(name + " path must be a non-empty string")
    if not isinstance(obj["sha256"], str) or not sha_re.match(obj["sha256"]):
        invalid(name + " sha256 invalid")

check_file_obj(req["artifact"], "artifact")
check_file_obj(req["specification"], "specification")

if not isinstance(req["assumptions"], list):
    invalid("assumptions must be an array")
for a in req["assumptions"]:
    if not isinstance(a, dict):
        invalid("assumption must be an object")
    for k in a:
        if k != "name":
            invalid("assumption unexpected field: " + str(k))
    if "name" not in a or not isinstance(a["name"], str) or not a["name"]:
        invalid("assumption name must be a non-empty string")

if not isinstance(req["property"], dict):
    invalid("property must be an object")
for k in req["property"]:
    if k != "id":
        invalid("property unexpected field: " + str(k))
if "id" not in req["property"] or not isinstance(req["property"]["id"], str) or not req["property"]["id"]:
    invalid("property id must be a non-empty string")

artifact_path = req["artifact"]["path"]
artifact_sha = req["artifact"]["sha256"]
spec_path = req["specification"]["path"]
spec_sha = req["specification"]["sha256"]
property_id = req["property"]["id"]
assumptions = req["assumptions"]

# Validate assumptions: must declare exactly the required set.
assumption_names = sorted(a["name"] for a in assumptions)
if assumption_names != required_assumptions:
    print("error: assumptions must be exactly " + " ".join(required_assumptions), file=sys.stderr)
    emit_result("error", artifact_sha, spec_sha, property_id, assumptions)
    sys.exit(0)

# Validate property id.
if property_id != supported_property:
    print("error: unsupported property: " + property_id, file=sys.stderr)
    emit_result("unsupported_input", artifact_sha, spec_sha, property_id, assumptions)
    sys.exit(0)

# Validate artifact and spec regular files and digests.
for name, path, expected in (("artifact", artifact_path, artifact_sha), ("specification", spec_path, spec_sha)):
    if not os.path.isfile(path):
        print("error: " + name + " is not a regular file: " + path, file=sys.stderr)
        emit_result("error", artifact_sha, spec_sha, property_id, assumptions)
        sys.exit(0)
    try:
        actual = sha256_file(path)
    except Exception as e:
        print("error: " + name + " digest computation failed: " + str(e), file=sys.stderr)
        emit_result("error", artifact_sha, spec_sha, property_id, assumptions)
        sys.exit(0)
    if actual != expected:
        print("error: " + name + " digest mismatch: expected " + expected + " got " + actual, file=sys.stderr)
        emit_result("error", artifact_sha, spec_sha, property_id, assumptions)
        sys.exit(0)

# Check approved digests.
if artifact_sha != approved_artifact_sha or spec_sha != approved_spec_sha:
    print("info: artifact/spec digests differ from approved reference", file=sys.stderr)
    emit_result("unsupported_input", artifact_sha, spec_sha, property_id, assumptions)
    sys.exit(0)

# Check tools.
missing = False
for tool in ["lean", "wasm-tools", "git", "bash"]:
    if subprocess.run(["bash", "-c", "command -v " + tool], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode != 0:
        print("error: missing tool: " + tool, file=sys.stderr)
        missing = True

talos_root = os.environ.get("VIALCHECK_TALOS_ROOT", "")
verifier = os.environ.get("VIALCHECK_TALOS_VERIFIER", "")

if not talos_root or not os.path.isdir(talos_root):
    print("error: missing Talos directory (VIALCHECK_TALOS_ROOT)", file=sys.stderr)
    missing = True
if not verifier or not os.path.isfile(verifier):
    print("error: missing external verifier (VIALCHECK_TALOS_VERIFIER)", file=sys.stderr)
    missing = True

if missing:
    emit_result("missing_tool", artifact_sha, spec_sha, property_id, assumptions)
    sys.exit(0)

# Run external verifier with bounded timeout.
try:
    proc = subprocess.run(
        ["bash", verifier, artifact_path, talos_root, spec_path],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        timeout=timeout_seconds,
    )
    rc = proc.returncode
    stdout_text = proc.stdout.decode("utf-8", errors="replace") if proc.stdout is not None else ""
    stderr_text = proc.stderr.decode("utf-8", errors="replace") if proc.stderr is not None else ""
except subprocess.TimeoutExpired as e:
    print("error: verifier timed out (rc=124)", file=sys.stderr)
    if e.stdout:
        sys.stderr.write(e.stdout.decode("utf-8", errors="replace") if isinstance(e.stdout, bytes) else str(e.stdout))
    if e.stderr:
        sys.stderr.write(e.stderr.decode("utf-8", errors="replace") if isinstance(e.stderr, bytes) else str(e.stderr))
    emit_result("error", artifact_sha, spec_sha, property_id, assumptions)
    sys.exit(0)
except Exception as e:
    print("error: verifier launch failure: " + str(e), file=sys.stderr)
    emit_result("error", artifact_sha, spec_sha, property_id, assumptions)
    sys.exit(0)

# Forward captured streams to stderr with the exit code.
if stdout_text:
    sys.stderr.write(stdout_text)
    if not stdout_text.endswith("\n"):
        sys.stderr.write("\n")
if stderr_text:
    sys.stderr.write(stderr_text)
    if not stderr_text.endswith("\n"):
        sys.stderr.write("\n")
print("info: verifier exit code: " + str(rc), file=sys.stderr)

# Negative returncode means terminated by signal.
if rc is not None and rc < 0:
    print("error: verifier terminated by signal (rc=" + str(rc) + ")", file=sys.stderr)
    emit_result("error", artifact_sha, spec_sha, property_id, assumptions)
    sys.exit(0)

if rc == 124 or rc == 137:
    print("error: verifier timed out or killed (rc=" + str(rc) + ")", file=sys.stderr)
    emit_result("error", artifact_sha, spec_sha, property_id, assumptions)
    sys.exit(0)

if rc == 0:
    emit_result("checked", artifact_sha, spec_sha, property_id, assumptions)
    sys.exit(0)

if rc == 126 or rc == 127:
    print("error: verifier launch failure (rc=" + str(rc) + ")", file=sys.stderr)
    emit_result("error", artifact_sha, spec_sha, property_id, assumptions)
    sys.exit(0)

# Pinned external verifier: exit 1 may be operational error or actual proof type mismatch.
# Classify rejected only with exact ProofContract.lean/Lean type mismatch diagnostic evidence.
combined = stdout_text + stderr_text
mismatch_re = re.compile(r"^(?:[^:\n]+/)*ProofContract\.lean:\d+:\d+:\s*error:\s*Type mismatch\s*$", re.IGNORECASE | re.MULTILINE)
if rc == 1 and mismatch_re.search(combined):
    print("info: verifier reported proof type mismatch (rc=1)", file=sys.stderr)
    emit_result("rejected", artifact_sha, spec_sha, property_id, assumptions)
    sys.exit(0)

# Explicit exit code 10 for another caller-supplied verifier with documented convention.
if rc == 10:
    print("info: verifier reported rejection (rc=10)", file=sys.stderr)
    emit_result("rejected", artifact_sha, spec_sha, property_id, assumptions)
    sys.exit(0)

print("info: verifier returned nonzero (rc=" + str(rc) + ")", file=sys.stderr)
emit_result("error", artifact_sha, spec_sha, property_id, assumptions)
sys.exit(0)
PY
