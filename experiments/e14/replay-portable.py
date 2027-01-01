#!/usr/bin/env python3
"""Verify one recipient copy with tools obtained separately."""

import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import time


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def read_json(path):
    return json.loads(path.read_text(encoding="utf-8"))


def run_logged(command, log):
    with log.open("w", encoding="utf-8") as handle:
        return subprocess.run(command, stdout=handle, stderr=subprocess.STDOUT).returncode


def main():
    portable, cli, lean, wasm_tools, output = map(Path, sys.argv[1:6])
    mode, original_namespace = sys.argv[6:8]
    start = time.monotonic_ns()
    namespace = os.readlink("/proc/self/ns/net")
    interfaces = sorted(line.split(":", 1)[0].strip()
                        for line in Path("/proc/net/dev").read_text().splitlines()[2:])
    if mode == "isolated" and (namespace == original_namespace or interfaces != ["lo"]):
        raise SystemExit("recipient replay is not in an isolated network namespace")
    if mode == "ordinary" and namespace != original_namespace:
        raise SystemExit("ordinary replay unexpectedly entered a different network namespace")

    structural_log = output / "structural.log"
    kernel_log = output / "kernel.log"
    structural_exit = run_logged([cli, "bundle", "portable", "check", portable], structural_log)
    if structural_exit:
        raise SystemExit("portable inventory check failed")
    structural_exit = run_logged([cli, "bundle", "check", portable], output / "bundle-check.json")
    if structural_exit:
        raise SystemExit("recipient bundle check failed")

    portable_manifest = read_json(portable / "portable.json")
    bundle = read_json(portable / "bundle.json")
    checker, = [tool for tool in portable_manifest["external_inputs"]
                if tool["name"] == "Lean kernel checker"]
    checker_digest = sha256(lean)
    if checker["digest"] != checker_digest:
        raise SystemExit("declared external Lean checker digest mismatch")

    def member(select):
        entry, = [item for item in bundle["members"] if select(item)]
        path = (portable / entry["stored"]).resolve()
        if portable not in path.parents or sha256(path) != entry["sha256"]:
            raise SystemExit(f"recipient member identity mismatch: {entry['stored']}")
        return path

    artifact = member(lambda item: item["role"] == "artifact")
    specification = member(lambda item: item["role"] == "specification")
    assumptions = member(lambda item: item["node"] == "provider")
    receipt_path = member(lambda item: item["role"] == "proof-receipt")
    replay_source = member(lambda item: item["node"] == "replay.sources")
    receipt = read_json(receipt_path)
    if (receipt["status"] != "proved" or receipt["outcome"]["audit"]["kind"] != "proof"
            or receipt["goal"]["target_digest"] != sha256(artifact)
            or receipt["specification_sha256"] != sha256(specification)
            or bundle["assumptions_sha256"] != sha256(assumptions)
            or receipt["statement"] != "rollbackKeeps"):
        raise SystemExit("recipient proof receipt is not bound to the reference inputs")

    validate_exit = run_logged([wasm_tools, "validate", artifact], output / "validate.log")
    replay = output / "Replay.lean"
    replay.write_bytes(
        specification.read_bytes() + b"\n" + replay_source.read_bytes()
        + b"\nexample : rollbackKeeps := rollback_projection\n#print axioms rollback_projection\n"
    )
    kernel_exit = run_logged([lean, replay], kernel_log)
    accepted = kernel_exit == validate_exit == 0 and "sorry" not in kernel_log.read_text()
    result = {
        "mode": mode,
        "network_namespace": namespace,
        "interfaces": interfaces,
        "outcome": "accepted" if accepted else "rejected",
        "structural_exit": structural_exit,
        "validate_exit": validate_exit,
        "kernel_exit": kernel_exit,
        "wall_ms": (time.monotonic_ns() - start) // 1_000_000,
        "input_sha256": {
            "portable_manifest": sha256(portable / "portable.json"),
            "source_manifest": sha256(portable / "bundle.json"),
            "artifact": sha256(artifact),
            "specification": sha256(specification),
            "assumptions": sha256(assumptions),
            "proof_receipt": sha256(receipt_path),
            "replay_source": sha256(replay_source),
            "cli": sha256(cli),
            "lean": checker_digest,
            "wasm_tools": sha256(wasm_tools),
        },
    }
    (output / "result.json").write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    print(f"{mode} recipient replay: {result['outcome']}")
    return 0 if accepted else 1


if __name__ == "__main__":
    sys.exit(main())
