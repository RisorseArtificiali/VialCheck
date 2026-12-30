#!/usr/bin/env python3
"""Black-box acceptance checks for the wasm-proof backend protocol."""
import hashlib
import json
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[3]
TIMEOUT = 120


def run(args, *, cwd=None, env=None):
    try:
        return subprocess.run(args, cwd=cwd, env=env,
                              text=True, capture_output=True, timeout=TIMEOUT)
    except (OSError, subprocess.SubprocessError) as exc:
        fail("command failed: %r: %s" % (args, exc))


def fail(message, result=None):
    if result is not None:
        message += "\nstdout:\n%s\nstderr:\n%s" % (result.stdout, result.stderr)
    print("FAIL: " + message, file=sys.stderr)
    raise SystemExit(1)


def command(args, verdict, code, *, cwd=None, env=None):
    result = run(args, cwd=cwd, env=env)
    if result.returncode != code:
        fail("expected exit %d, got %d for %r" % (code, result.returncode, args), result)
    try:
        actual = json.loads(result.stdout).get("verdict")
    except (ValueError, AttributeError) as exc:
        fail("invalid CLI JSON for %r: %s" % (args, exc), result)
    if actual != verdict:
        fail("expected verdict %s, got %r for %r" % (verdict, actual, args), result)
    return result


def dump(path, value):
    path.write_text(json.dumps(value, separators=(",", ":")), encoding="utf-8")


def fixture_backend(path, report):
    path.write_text("#!/bin/sh\ncat -- " + shlex.quote(str(report.resolve())), encoding="utf-8")
    path.chmod(0o755)


def fixtures(binary, temp):
    temp = Path(temp)

    artifact = temp / "artifact.wasm"
    artifact.write_bytes(b"\x00asm\x01\x00\x00\x00")
    specification = temp / "Case.lean"
    specification.write_text("def reference : Nat := 0\n", encoding="utf-8")
    digest = hashlib.sha256(artifact.read_bytes()).hexdigest()
    spec_digest = hashlib.sha256(specification.read_bytes()).hexdigest()

    request = {
        "kind": "request",
        "version":1,
        "artifact": {"path": str(artifact), "sha256": digest},
        "specification": {"path": str(specification), "sha256": spec_digest},
        "property": {"id": "case"},
        "assumptions": [{"name": "fixture"}],
    }
    report = {
        "kind": "result",
        "version":1,
        "backend": {"id": "fixture", "version": "1"},
        "status": "checked",
        "artifact": {"sha256": digest},
        "specification": {"sha256": spec_digest},
        "property": {"id": "case"},
        "assumptions": [{"name": "fixture"}],
    }

    def run(name, req, rep, verdict, exit_code, executable=None):
        request_path = temp / (name + "-request.json")
        report_path = temp / (name + "-report.json")
        backend = temp / (name + "-backend")
        dump(request_path, req)
        dump(report_path, rep)
        fixture_backend(backend, report_path)
        command(
            [str(binary), "validate", "wasm-proof", str(executable or backend), str(request_path)],
            verdict,
            exit_code,
        )

    run("checked", request, report, "checked", 0)

    rejected = dict(report)
    rejected["status"] = "rejected"
    run("rejected", request, rejected, "rejected", 1)

    run("missing-tool", request, report, "missing_tool", 2, temp / "nonexistent-fixture-backend")

    wrong_digest = dict(report)
    wrong_digest["artifact"] = {"sha256": "0" * 64}
    run("wrong-artifact-digest", request, wrong_digest, "error", 2)

    wrong_specification = dict(report, specification={"sha256": "0" * 64})
    run("wrong-specification-digest", request, wrong_specification, "error", 2)

    extra_root = dict(request)
    extra_root["extra"] = True
    run("extra-root", extra_root, report, "error", 2)

    extra_nested = dict(request)
    extra_nested["property"] = {"id": "case", "extra": True}
    run("extra-nested", extra_nested, report, "error", 2)

    duplicate = temp / "duplicate-request.json"
    valid_text = json.dumps(request, separators=(",", ":"))
    duplicate.write_text(valid_text.replace('"id":"case"', '"id":"wrong","id":"case"', 1), encoding="utf-8")
    backend = temp / "checked-backend"
    command([str(binary), "validate", "wasm-proof", str(backend), str(duplicate)], "error", 2)

    request_path = temp / "precise-version-request.json"
    report_path = temp / "precise-version-report.json"
    backend = temp / "precise-version-backend"
    dump(request_path, request)
    dump(report_path, report)
    fixture_backend(backend, report_path)
    raw = request_path.read_text(encoding="utf-8")
    request_path.write_text(raw.replace('"version":1', '"version":1.00000000000000000001', 1), encoding="utf-8")
    command([str(binary), "validate", "wasm-proof", str(backend), str(request_path)], "error", 2)

    request["version"] = 1.0
    run("float-version", request, report, "checked", 0)

def full(binary, temp):
    names = ["BACKEND_REAL_REQUEST", "VIALCHECK_TALOS_ROOT", "VIALCHECK_TALOS_VERIFIER", "WASMTIME"]
    missing = [name for name in names if not os.environ.get(name)]
    if missing:
        fail("full mode prerequisites missing: " + ", ".join(missing))
    real_request = Path(os.environ["BACKEND_REAL_REQUEST"]).resolve()
    adapter = ROOT / "tools" / "talos" / "replay.sh"
    env = os.environ.copy()
    args = [str(binary), "validate", "wasm-proof", str(adapter), str(real_request)]
    command(args, "checked", 0, env=env)
    without = env.copy()
    without.pop("VIALCHECK_TALOS_ROOT", None)
    without.pop("VIALCHECK_TALOS_VERIFIER", None)
    command(args, "missing_tool", 2, env=without)
    try:
        request = json.loads(real_request.read_text(encoding="utf-8"))
        artifact = Path(request["artifact"]["path"])
        if not artifact.is_absolute():
            artifact = Path.cwd() / artifact
    except (ValueError, KeyError, TypeError, OSError) as exc:
        fail("cannot read real request artifact: %s" % exc)
    runtime = [os.environ["WASMTIME"], "run", "--invoke", "consume", str(artifact), "10", "2"]
    before = run(runtime, env=env)
    after = run(runtime, env=without)
    if before.returncode != 0:
        fail("Wasmtime consume failed with Talos available", before)
    if after.returncode != 0:
        fail("Wasmtime consume failed with Talos hidden", after)
    if before.stdout != after.stdout:
        fail("Wasmtime observation changed after unsetting Talos settings", after)
    validation = [str(binary), "validate", "wasm", str(artifact)]
    first = command(validation, "valid", 0, env=env)
    second = command(validation, "valid", 0, env=without)
    if first.stdout != second.stdout:
        fail("WASM validation output changed after unsetting Talos settings", second)
    wat = Path(temp) / "unavailable.wat"
    wasm = Path(temp) / "unavailable.wasm"
    wat.write_text('(module (import "env" "unavailable" (func)))', encoding="utf-8")
    parsed = run(["wasm-tools", "parse", str(wat), "-o", str(wasm)])
    if parsed.returncode != 0:
        fail("wasm-tools parse failed", parsed)
    changed = json.loads(json.dumps(request))
    changed["artifact"]["path"] = str(wasm.resolve())
    changed["artifact"]["sha256"] = hashlib.sha256(wasm.read_bytes()).hexdigest()
    changed_path = Path(temp) / "unsupported-request.json"
    dump(changed_path, changed)
    command([str(binary), "validate", "wasm-proof", str(adapter), str(changed_path)], "unsupported_input", 2, env=env)
    scratch = Path(temp) / "verifier.sh"
    scratch.write_text("#!/bin/sh\necho 'Lean version mismatch' >&2\nexit 1\n", encoding="utf-8")
    scratch.chmod(0o755)
    mismatch = env.copy()
    mismatch["VIALCHECK_TALOS_VERIFIER"] = str(scratch)
    command(args, "error", 2, env=mismatch)
    scratch.write_text("#!/bin/sh\nexit 10\n", encoding="utf-8")
    scratch.chmod(0o755)
    command(args, "rejected", 1, env=mismatch)
    print("FULL WASM BACKEND ACCEPTANCE PASSED")


def main():
    if len(sys.argv) > 2 or (len(sys.argv) == 2 and sys.argv[1] != "--fixture-only"):
        fail("usage: verify.py [--fixture-only]")
    with tempfile.TemporaryDirectory(prefix="vialcheck-backend-") as temp:
        out = Path(temp) / "out"
        built = run(["sh", "build.sh", str(out)], cwd=ROOT)
        if built.returncode != 0:
            fail("build failed", built)
        binary = out / "vialcheck"
        fixtures(binary, temp)
        if "--fixture-only" in sys.argv:
            print("FIXTURE WASM BACKEND ACCEPTANCE PASSED")
        else:
            full(binary, temp)


if __name__ == "__main__":
    main()
