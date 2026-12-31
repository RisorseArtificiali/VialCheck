#!/usr/bin/env python3
"""Compare the fixture contract with observations from each target."""

import argparse
import json
from pathlib import Path
import subprocess


def observe(command):
    result = subprocess.run(command, check=False, capture_output=True, text=True, timeout=30)
    if result.returncode:
        raise ValueError(f"{Path(command[0]).name} exited {result.returncode}: {result.stderr.strip()}")
    return int(result.stdout.strip())


def signed_i32(value):
    return str(value if value < 2**31 else value - 2**32)


def unpack(value):
    if not 0 <= value < 2**64:
        raise ValueError("the packed observation is outside u64")
    return {"total": value % 2**32, "write_requests": value // 2**32}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("artifacts", type=Path)
    parser.add_argument("specification", type=Path)
    parser.add_argument("compiler")
    parser.add_argument("wasmtime")
    parser.add_argument("endive")
    parser.add_argument("lean")
    args = parser.parse_args()
    bir = str(args.artifacts / "consume.bir")
    wasm = str(args.artifacts / "consume.wasm")
    cases = []
    for previous, increment in ((7, 3), (0, 0), (2**32 - 1, 0), (2**32 - 1, 3)):
        raw = [str(previous), str(increment)]
        expected = unpack(observe([args.lean, "--run", str(args.specification), *raw]))
        commands = {
            "bir": [args.compiler, "--vialcheck-bir", bir, "consume", *raw],
            "wasmtime": [args.wasmtime, "run", "--invoke", "consume", wasm,
                         signed_i32(previous), signed_i32(increment)],
            "endive": [args.endive, wasm, "consume", *raw],
        }
        observations = []
        for target, command in commands.items():
            try:
                actual = unpack(observe(command))
                differences = [
                    {"path": key, "expected": expected[key], "actual": actual[key]}
                    for key in expected if expected[key] != actual[key]
                ]
                observations.append({"target": target, "actual": actual, "differences": differences})
            except (OSError, ValueError, subprocess.TimeoutExpired) as error:
                observations.append({"target": target, "error": str(error), "differences": []})
        cases.append({
            "previous": previous, "increment": increment,
            "expected": expected, "observations": observations,
        })
    error = any("error" in row for case in cases for row in case["observations"])
    mismatch = any(row["differences"] for case in cases for row in case["observations"])
    status = "runtime-error" if error else "divergence" if mismatch else "match"
    print(json.dumps({"version": 1, "status": status, "cases": cases}, sort_keys=True))
    return 2 if error else 1 if mismatch else 0


if __name__ == "__main__":
    raise SystemExit(main())
