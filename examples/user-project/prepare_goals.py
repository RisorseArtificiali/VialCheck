#!/usr/bin/env python3
"""Build the inventory-write obligation descriptor for the sample project."""

import argparse
import hashlib
import json
from pathlib import Path
import sys


class InputError(Exception):
    pass


def parse_args(argv=None):
    parser = argparse.ArgumentParser(
        description="Prepare the sample inventory-write obligation goals."
    )
    parser.add_argument("assessment_json")
    parser.add_argument("scope_json")
    parser.add_argument("mapping_json")
    parser.add_argument("source")
    parser.add_argument("specification")
    parser.add_argument("assumptions")
    parser.add_argument("target", choices=("bir", "wasm"))
    return parser.parse_args(argv)


def load_json(path, label):
    try:
        with open(path, "rb") as stream:
            return json.load(stream)
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
        raise InputError(f"cannot read {label} JSON {path}: {error}") from error


def sha256(path):
    try:
        return hashlib.sha256(Path(path).read_bytes()).hexdigest()
    except OSError as error:
        raise InputError(f"cannot read {path}: {error}") from error


def main(argv=None):
    args = parse_args(argv)
    assessment = load_json(args.assessment_json, "assessment")
    scope = load_json(args.scope_json, "scope")
    mapping = load_json(args.mapping_json, "mapping")
    source_sha256 = sha256(args.source)
    specification_sha256 = sha256(args.specification)
    assumptions_sha256 = sha256(args.assumptions)
    if not isinstance(assessment, dict) or assessment.get("schema_version") != 1 or assessment.get("entries") != ["consume"]:
        raise InputError("expected a version 1 assessment of consume")
    if not isinstance(mapping, dict) or mapping.get("version") != 1 or mapping.get("status") != "inspected":
        raise InputError("expected a version 1 mapping inspection")
    binding = mapping.get("binding")
    if not isinstance(binding, dict) or binding.get("source_sha256") != source_sha256:
        raise InputError("mapping belongs to different source bytes")
    links = mapping.get("links", [])
    if not any(link.get("target") == args.target and link.get("status") == "inferred" for link in links):
        raise InputError("selected target has no inferred parameter link")

    target_digest = binding.get(f"{args.target}_sha256")
    if not isinstance(target_digest, str) or len(target_digest) != 64 or any(
        c not in "0123456789abcdef" for c in target_digest
    ):
        raise InputError("selected target digest is invalid")

    contracts = [
        f for f in scope.get("findings", [])
        if f.get("operation") == "inventory.Storage.persist" and f.get("property_id") == "inventory-write"
        and f.get("status") == "contract_bound" and f.get("evidence_status") == "assumed"
    ]
    if not scope.get("ok") or len(contracts) != 1 or not contracts[0].get("contract_id"):
        raise InputError("expected one bound storage contract in the scope report")
    storage_contract = contracts[0]["contract_id"]

    findings = assessment.get("findings", [])
    operations = []
    for operation_id, kind, target, status, contract, dependencies in (
        ("inventory-add", "arithmetic", "+", "supported", None, []),
        ("overflow-branch", "step", "if", "supported", None, []),
        ("storage-write", "effect", "Storage.persist", "contract_required", storage_contract, ["inventory-add"]),
    ):
        matches = [f for f in findings if f.get("target") == target and f.get("status") == status]
        if len(matches) != 1:
            raise InputError(f"expected exactly one {status} observation for {target}")
        line, column = (matches[0].get(key) for key in ("line", "column"))
        if any(type(value) is not int or value < 1 for value in (line, column)):
            raise InputError(f"invalid position for {target}")
        operations.append({
            "id": operation_id, "kind": kind,
            "source": {"path": Path(args.source).name, "line": line, "column": column},
            "bound": None, "callee": None, "contract": contract,
            "premises": [contract] if contract else [], "dependencies": dependencies,
        })

    prefix = f"inventory-write/{args.target}/consume"
    print(json.dumps({
        "version": 1, "property_id": "inventory-write", "profile": "development",
        "target": args.target, "target_digest": target_digest,
        "specification_sha256": specification_sha256,
        "assumptions_sha256": assumptions_sha256, "entrypoints": ["consume"],
        "functions": [{"id": "consume", "operations": operations}],
        "statement_bindings": [
            {"goal_id": f"{prefix}/inventory-add/arithmetic", "statement": "successfulUpdate"},
            {"goal_id": f"{prefix}/overflow-branch/step", "statement": "rejectedUpdate"},
        ],
    }, sort_keys=True))


if __name__ == "__main__":
    try:
        main()
    except InputError as error:
        print(f"prepare_goals.py: {error}", file=sys.stderr)
        sys.exit(1)
