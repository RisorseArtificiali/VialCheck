#!/usr/bin/env python3
"""Build a local release rehearsal and reproduce its decision."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tempfile


ROOT = Path(__file__).resolve().parents[2]
GATES = (
    "policy", "native", "oci", "generate", "tools", "portable", "baseline",
    "watch", "performance", "agent-protocol", "differential", "reference-performance",
    "blind-agent-trials", "native-arm64",
)
ARTIFACT_KINDS = ("native-linux", "oci", "portable", "native-inventory", "notes")


def sha256(path):
    with path.open("rb") as binary:
        return hashlib.file_digest(binary, "sha256").hexdigest()


def write_json(path, value):
    with tempfile.NamedTemporaryFile(mode="w", encoding="utf-8", dir=path.parent, delete=False) as file:
        json.dump(value, file, indent=2)
        file.write("\n")
    Path(file.name).replace(path)


def load_object(path, missing, malformed, causes):
    try:
        value = json.loads(path.read_text(encoding="utf-8"))
    except FileNotFoundError:
        causes.append(missing)
        return None
    except (OSError, ValueError):
        causes.append(malformed)
        return None
    if not isinstance(value, dict):
        causes.append(malformed)
        return None
    return value


def contained_file(root, value):
    if not isinstance(value, str) or not value:
        return None
    path = (root / value).resolve()
    if Path(value).is_absolute() or root not in path.parents or not path.is_file():
        return None
    return path


def archive_metadata(archive, name):
    member = archive.getmember(name)
    if not member.isfile() or member.size > 1_000_000:
        raise ValueError(f"invalid metadata member: {name}")
    with archive.extractfile(member) as content:
        return content.read()


def artifact_binding(path, kind, revision, version):
    if kind == "native-linux":
        prefix = path.name.removesuffix(".tar.gz")
        with tarfile.open(path, "r:gz") as archive:
            embedded_version = archive_metadata(archive, f"{prefix}/VERSION").decode().strip()
        return embedded_version == version
    if kind == "native-inventory":
        manifest = json.loads(path.read_text(encoding="utf-8"))
        return isinstance(manifest, dict) and manifest.get("version") == version
    if kind == "oci":
        with tarfile.open(path, "r:") as archive:
            entry, = json.loads(archive_metadata(archive, "manifest.json"))
            config = json.loads(archive_metadata(archive, entry["Config"]))
        labels = config["config"]["Labels"]
        return (labels["org.opencontainers.image.version"] == version
                and labels["org.opencontainers.image.revision"] == revision)
    return True


def verify_inventory(directory, revision, version, causes, outstanding):
    inventory = load_object(directory / "inventory.json", "inventory:missing", "inventory:malformed", causes)
    if inventory is None:
        return
    if inventory.get("revision") != revision or inventory.get("version") != version:
        causes.append("inventory:identity-mismatch")
    artifacts = inventory.get("artifacts")
    if not isinstance(artifacts, list):
        causes.append("inventory:malformed-artifacts")
        return
    by_kind = {}
    for entry in artifacts:
        kind = entry.get("kind") if isinstance(entry, dict) else None
        if not isinstance(kind, str) or kind not in ARTIFACT_KINDS or kind in by_kind:
            causes.append("inventory:invalid-artifact-record")
            continue
        by_kind[kind] = entry
        if entry.get("status") == "unavailable":
            if not isinstance(entry.get("reason"), str) or not entry["reason"].strip():
                causes.append(f"inventory:missing-unavailable-reason:{kind}")
            else:
                outstanding.append(f"artifact:{kind}")
            continue
        path = contained_file(directory, entry.get("path"))
        if entry.get("status") != "present" or path is None:
            causes.append(f"inventory:missing-artifact:{kind}")
            continue
        expected_suffix = {"native-linux": "linux-x86_64.tar.gz", "oci": "linux-x86_64.oci.tar",
                           "portable": "portable-wasm.tar.gz", "native-inventory": "inventory.json",
                           "notes": "notes.txt"}[kind]
        if path.name != f"vialcheck-{version}-{expected_suffix}":
            causes.append(f"input:misversioned-archive:{path.name}")
        if entry.get("sha256") != sha256(path) or entry.get("bytes") != path.stat().st_size:
            causes.append(f"inventory:artifact-digest-or-size-mismatch:{kind}")
        try:
            if not artifact_binding(path, kind, revision, version):
                causes.append(f"inventory:embedded-artifact-identity-mismatch:{kind}")
        except (OSError, ValueError, KeyError, TypeError, AttributeError, tarfile.TarError):
            causes.append(f"inventory:unreadable-artifact-identity:{kind}")
        checksum = Path(f"{path}.sha256")
        checksum_path = contained_file(directory, str(checksum.relative_to(directory)))
        if checksum_path is None:
            causes.append(f"input:missing-checksum:{kind}")
            continue
        try:
            recorded = checksum_path.read_text(encoding="utf-8").split()
        except (OSError, UnicodeError):
            causes.append(f"input:malformed-checksum:{kind}")
            continue
        if not recorded:
            causes.append(f"input:empty-checksum:{kind}")
        elif recorded != [entry.get("sha256"), path.name]:
            causes.append(f"input:archive-checksum-mismatch:{kind}")
    for kind in ARTIFACT_KINDS:
        if kind not in by_kind:
            causes.append(f"inventory:missing-artifact-record:{kind}")


def verify_checks(directory, revision, version, causes, outstanding):
    report = load_object(directory / "deep-checks" / "report.json",
                         "input:missing-deep-check-report", "input:malformed-deep-check-json", causes)
    if report is None:
        return
    if report.get("revision") != revision:
        causes.append("input:report-revision-mismatch")
    if report.get("version") != version:
        causes.append("input:report-version-mismatch")
    checks = report.get("checks")
    if not isinstance(checks, list):
        causes.append("input:malformed-check-list")
        return
    seen = set()
    for entry in checks:
        gate = entry.get("gate") if isinstance(entry, dict) else None
        if not isinstance(gate, str) or gate not in GATES:
            causes.append("input:incomplete-status-record:unnamed-or-unknown")
            continue
        if gate in seen:
            causes.append(f"input:duplicate-status-record:{gate}")
            continue
        seen.add(gate)
        status = entry.get("status")
        if status == "unavailable":
            reason = entry.get("reason")
            if not isinstance(reason, str) or not reason.strip():
                causes.append(f"input:missing-unavailable-reason:{gate}")
            else:
                outstanding.append(gate)
            continue
        rc = entry.get("exit")
        argv = entry.get("command")
        if (status not in ("pass", "fail") or type(rc) is not int
                or (rc == 0) != (status == "pass") or not isinstance(argv, list)
                or not argv or not all(isinstance(part, str) for part in argv)):
            causes.append(f"input:incomplete-status-record:{gate}")
            continue
        receipt = contained_file(directory / "deep-checks", entry.get("receipt"))
        if receipt is None or entry.get("receipt_sha256") != sha256(receipt):
            causes.append(f"input:unbound-check-receipt:{gate}")
        if status == "fail":
            causes.append(f"failed-mandatory:{gate}")
    causes.extend(f"missing-mandatory:{gate}" for gate in GATES if gate not in seen)


def decide(directory, revision, version):
    causes, outstanding = [], []
    verify_inventory(directory, revision, version, causes, outstanding)
    verify_checks(directory, revision, version, causes, outstanding)
    approval = load_object(directory / "approval" / "release-approval.json",
                           "approval:absent", "input:malformed-approval", causes)
    if approval is not None:
        if not all(isinstance(approval.get(key), str) and approval[key].strip()
                   for key in ("approver", "decision", "revision", "version")):
            causes.append("input:incomplete-approval-record")
        else:
            if approval["decision"] != "approved":
                causes.append("approval:not-approved")
            if approval["revision"] != revision:
                causes.append("approval:revision-mismatch")
            if approval["version"] != version:
                causes.append("approval:version-mismatch")
    record = {
        "schema_version": 1,
        "revision": revision,
        "version": version,
        "status": "blocked" if causes else "ready-dry-run",
        "qualification_complete": not causes and not outstanding,
        "publish": False,
        "causes": causes,
        "outstanding": sorted(set(outstanding)),
    }
    write_json(directory / "decision.json", record)
    print(json.dumps(record))


def run_check(directory, gate, argv, missing=(), tool_environment=None):
    if missing:
        return {"gate": gate, "status": "unavailable", "reason": "; ".join(missing)}
    receipt = directory / "deep-checks" / "receipts" / f"{gate}.log"
    receipt.parent.mkdir(parents=True, exist_ok=True)
    env = dict(os.environ, PYTHONUNBUFFERED="1", PYTHONDONTWRITEBYTECODE="1")
    env.pop("PYTHONOPTIMIZE", None)
    if tool_environment:
        env.update(tool_environment)
    print(f"Running {gate}", flush=True)
    with receipt.open("w", encoding="utf-8") as log:
        print(json.dumps(argv), file=log)
        if tool_environment:
            # Record the stock build inputs and linker without dumping general environment.
            print(json.dumps({key: value for key, value in tool_environment.items()
                              if key != "PATH"}), file=log)
        log.flush()
        try:
            rc = subprocess.run(argv, cwd=ROOT, env=env, stdout=log, stderr=subprocess.STDOUT,
                                timeout=1200).returncode
        except subprocess.TimeoutExpired:
            print("Rehearsal check timed out after 1200 seconds", file=log)
            rc = 124
        except OSError as exc:
            print(f"Could not start check: {exc}", file=log)
            rc = 126
    print(f"{gate} exit {rc}", flush=True)
    return {
        "gate": gate,
        "status": "pass" if rc == 0 else "fail",
        "exit": rc,
        "command": argv,
        "receipt": str(receipt.relative_to(directory / "deep-checks")),
        "receipt_sha256": sha256(receipt),
    }


def exe(name):
    path = shutil.which(name)
    return str(Path(path).absolute()) if path else ""


def configured_file(name, default=""):
    path = os.environ.get(name) or default
    return str(Path(path).resolve()) if path and Path(path).exists() else ""


def collect_checks(directory, revision, version):
    paths = directory / "deep-checks" / "runs"
    paths.mkdir(parents=True, exist_ok=True)
    blood = exe("blood")
    wasm = exe("wasm-tools")
    lean = exe(os.environ.get("LEAN", "lean"))
    runtime = exe(os.environ.get("OCI_RUNTIME", "docker"))
    standard = configured_file("BLOOD_STD_STORE")
    compiler = configured_file("CAPTURE_COMPILER")
    compiler_store = configured_file("CAPTURE_STD_STORE")
    clang = configured_file("CAPTURE_CLANG")
    wasmtime = exe(os.environ.get("WASMTIME", "wasmtime"))
    endive = configured_file("ENDIVE_JARS")
    capture_sha = os.environ.get("CAPTURE_COMPILER_SHA256")
    stock = configured_file("TOOLCHAIN_STOCK_COMPILER", blood)
    stock_store = configured_file("TOOLCHAIN_STOCK_STD_STORE", standard)
    instrumented = configured_file("TOOLCHAIN_INSTRUMENTED_COMPILER", compiler)
    instrumented_store = configured_file("TOOLCHAIN_INSTRUMENTED_STD_STORE", compiler_store)
    linker = configured_file("BLOOD_CC", clang)
    tool_inputs = [message for ready, message in (
        (stock and Path(stock).name == "blood" and os.access(stock, os.X_OK),
         "stock compiler missing or not an executable named blood"),
        (stock_store and Path(stock_store).is_dir(), "matching stock standard store missing"),
        (instrumented and os.access(instrumented, os.X_OK), "instrumented compiler missing"),
        (instrumented_store and Path(instrumented_store).is_dir(), "instrumented standard store missing"),
        (linker and os.access(linker, os.X_OK), "BLOOD_CC or CAPTURE_CLANG missing"),
        (wasm, "wasm-tools executable missing"),
    ) if not ready]
    tool_environment = {
        "BLOOD_CC": linker,
        "BLOOD_STD_STORE": stock_store,
        "PATH": os.pathsep.join((str(Path(stock).parent), os.environ.get("PATH", ""))),
    }
    basic = [message for ready, message in (
        (blood, "Blood 0.0.26 executable missing"), (standard, "BLOOD_STD_STORE missing"),
        (wasm, "wasm-tools executable missing")) if not ready]
    formal = basic + ([] if lean else ["Lean executable missing"])
    capture = [message for ready, message in (
        (compiler, "CAPTURE_COMPILER missing"), (compiler_store, "CAPTURE_STD_STORE missing"),
        (clang, "CAPTURE_CLANG missing"), (capture_sha, "CAPTURE_COMPILER_SHA256 missing"))
        if not ready]
    oci = basic + ([] if runtime else ["authorized OCI runtime missing"])
    run = lambda gate, script, missing=(), args=(): run_check(
        directory, gate, ["bash", script, *args], missing)
    acceptance = lambda gate, missing=(): run(gate, f"tests/acceptance/{gate}/verify.sh",
                                              missing, (str(paths / gate),))
    report = [
        acceptance("policy", basic),
        acceptance("native", basic),
        acceptance("oci", oci),
        run("generate", "tests/acceptance/generate/verify.sh", basic),
        run_check(directory, "tools", ["bash", "tests/acceptance/tools/verify.sh",
                  stock, instrumented, instrumented_store], tool_inputs, tool_environment),
        acceptance("portable", formal + capture + ([] if wasmtime else ["Wasmtime missing"])),
        acceptance("baseline", formal),
        acceptance("watch", formal),
        acceptance("performance", formal),
        run("agent-protocol", "tests/acceptance/qualify-agents/verify.sh", formal + capture),
        run("differential", "tests/acceptance/runtime/verify.sh", basic + capture + [
            message for ready, message in ((wasmtime, "WASMTIME missing"), (endive, "ENDIVE_JARS missing"),
            (os.environ.get("WASMTIME"), "WASMTIME environment missing"))
            if not ready
        ]),
        {"gate": "reference-performance", "status": "unavailable",
         "reason": "Owner deferred quiet reference-host measurements to #109."},
        {"gate": "blind-agent-trials", "status": "unavailable",
         "reason": "Owner deferred actual blind cloud and local agent trials to #110."},
        {"gate": "native-arm64", "status": "unavailable",
         "reason": "This rehearsal builds Linux x86_64. The native installation evidence is in #51."},
    ]
    write_json(directory / "deep-checks" / "report.json", {
        "schema_version": 1, "revision": revision, "version": version, "checks": report,
    })
    return {entry["gate"]: entry for entry in report}, paths


def record_artifacts(directory, revision, version, checks, paths):
    artifacts = []

    def unavailable(kind, reason):
        artifacts.append({"kind": kind, "status": "unavailable", "reason": reason})

    def present(kind, name):
        path = directory / name
        digest = sha256(path)
        Path(f"{path}.sha256").write_text(f"{digest}  {path.name}\n", encoding="utf-8")
        artifacts.append({"kind": kind, "status": "present", "path": name,
                          "sha256": digest, "bytes": path.stat().st_size})

    notes = f"vialcheck-{version}-notes.txt"
    (directory / notes).write_text(
        f"VialCheck rehearsal\nVersion {version}\nRevision {revision}\n"
        "The rehearsal does not publish. See deep-checks/report.json for the observed checks.\n",
        encoding="utf-8",
    )
    present("notes", notes)
    native = f"vialcheck-{version}-linux-x86_64.tar.gz"
    native_inventory = f"vialcheck-{version}-inventory.json"
    oci_name = f"vialcheck-{version}-linux-x86_64.oci.tar"
    if checks["native"]["status"] != "pass":
        unavailable("native-linux", "Native verification did not pass; see its gate receipt.")
        unavailable("native-inventory", "Native archive is unavailable.")
        unavailable("oci", "Native archive is unavailable.")
    else:
        with tempfile.TemporaryDirectory(prefix="native-context-", dir=directory) as context:
            context_path = Path(context)
            native_log = directory / "native-build.log"
            with native_log.open("w", encoding="utf-8") as log:
                build = subprocess.run(["bash", "packaging/native/build.sh", version, "linux-x86_64",
                                        str(context_path)], cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
            if build.returncode != 0:
                unavailable("native-linux", "Versioned native build failed; see native-build.log.")
                unavailable("native-inventory", "Native archive is unavailable.")
                unavailable("oci", "Native archive is unavailable.")
            else:
                shutil.copyfile(context_path / native, directory / native)
                present("native-linux", native)
                with tarfile.open(context_path / native, "r:gz") as archive:
                    archive.extractall(context_path, filter="data")
                package = context_path / native.removesuffix(".tar.gz")
                manifest = package / "inventory" / "manifest.json"
                shutil.copyfile(manifest, directory / native_inventory)
                present("native-inventory", native_inventory)
                if checks["oci"]["status"] != "pass":
                    unavailable("oci", "OCI verification did not pass; see its gate receipt.")
                else:
                    runtime = exe(os.environ.get("OCI_RUNTIME", "docker"))
                    image_log = directory / "oci-build.log"
                    image = f"vialcheck-rehearsal:{version}-{revision[:12]}"
                    with image_log.open("w", encoding="utf-8") as log:
                        build = subprocess.run([runtime, "build", "--build-arg", f"VERSION={version}",
                            "--build-arg", f"REVISION={revision}", "--build-arg",
                            f"NATIVE_BINARY_SHA256={sha256(package / 'bin' / 'vialcheck')}", "-f",
                            "packaging/oci/Containerfile", "-t", image, str(package)],
                            cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
                        saved = subprocess.run([runtime, "save", "-o", str(directory / oci_name), image],
                            stdout=log, stderr=subprocess.STDOUT) if build.returncode == 0 else build
                    if saved.returncode == 0:
                        present("oci", oci_name)
                    else:
                        unavailable("oci", "Versioned OCI build or local save failed; see oci-build.log.")

    # Use the actual E14 reference producer to retain one checked #50 bundle.
    # This never invokes an external repair agent or fetches proof evidence.
    portable_name = f"vialcheck-{version}-portable-wasm.tar.gz"
    e14 = paths / "portable-artifact"
    if checks["portable"]["status"] != "pass" or checks["oci"]["status"] != "pass":
        unavailable("portable", "The portable or OCI acceptance gate did not pass.")
    else:
        with (directory / "portable-build.log").open("w", encoding="utf-8") as log:
            replay = subprocess.run(["bash", "tests/acceptance/e14/verify.sh", str(e14)],
                                    cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
        if replay.returncode == 0:
            comparison = json.loads((e14 / "comparison.json").read_text(encoding="utf-8"))
            bundle = e14 / comparison["evidence_directory"] / "portable"
            with tarfile.open(directory / portable_name, "w:gz") as archive:
                archive.add(bundle, arcname="portable")
            present("portable", portable_name)
        else:
            unavailable("portable", "The recipient bundle could not be reproduced; see portable-build.log.")
    write_json(directory / "inventory.json", {
        "schema_version": 1, "revision": revision, "version": version, "artifacts": artifacts,
    })


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=("decide", "rehearse", "deep-checks"))
    parser.add_argument("directory", type=Path)
    parser.add_argument("revision")
    parser.add_argument("version")
    args = parser.parse_args()
    if not re.fullmatch(r"[a-f0-9]{40}", args.revision):
        parser.error("revision must be one full lowercase Git SHA")
    if not re.fullmatch(r"[a-z0-9][a-z0-9._-]{0,62}", args.version):
        parser.error("version must be a portable archive and image version")
    directory = args.directory.resolve()
    if args.mode == "decide":
        if not directory.is_dir():
            parser.error("rehearsal directory does not exist")
        decide(directory, args.revision, args.version)
        return
    actual = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=ROOT, text=True).strip()
    if actual != args.revision:
        parser.error(f"checked-out revision {actual} differs from requested revision {args.revision}")
    if directory.exists() and any(directory.iterdir()):
        parser.error("choose a new empty rehearsal directory")
    directory.mkdir(parents=True, exist_ok=True)
    checks, paths = collect_checks(directory, args.revision, args.version)
    if args.mode == "rehearse":
        record_artifacts(directory, args.revision, args.version, checks, paths)
        decide(directory, args.revision, args.version)


if __name__ == "__main__":
    main()
