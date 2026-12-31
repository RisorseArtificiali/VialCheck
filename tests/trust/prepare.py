#!/usr/bin/env python3
"""Prepare the scoped trust graph from the generated qualification receipts."""

import hashlib
import json
from pathlib import Path
import sys


def main():
    directory = Path(sys.argv[1])
    action = sys.argv[2]

    def digest(name):
        return hashlib.sha256((directory / name).read_bytes()).hexdigest()

    def save(name, value):
        (directory / name).write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")

    targets = (
        ("bir", "bir/consume.bir", "debit", "debitOrder", "budget.blood", 6),
        ("wasm", "rollback.wasm", "rollback", "rollbackKeeps", "Rollback.wat", 3),
    )
    if action == "proofs":
        for target, artifact, operation, statement, source, line in targets:
            save(f"{target}-descriptor.json", {
                "version": 1, "property_id": "ledger-transitions", "profile": "development",
                "target": target, "target_digest": digest(artifact),
                "specification_sha256": digest("Model.lean"), "assumptions_sha256": digest("Assumptions.txt"),
                "entrypoints": [operation], "functions": [{
                    "id": operation, "operations": [{
                        "id": "anchor", "kind": "arithmetic",
                        "source": {"path": source, "line": line, "column": 1},
                        "bound": None, "callee": None, "contract": None, "premises": [], "dependencies": [],
                    }],
                }],
                "statement_bindings": [{
                    "goal_id": f"ledger-transitions/{target}/{operation}/anchor/arithmetic",
                    "statement": statement,
                }],
            })
        return

    def node(identifier, kind, label, status, evidence="", dependencies=()):
        return {
            "id": identifier, "kind": kind, "label": label, "status": status,
            "evidence": evidence, "evidence_sha256": digest(evidence) if evidence else "",
            "depends_on": list(dependencies),
        }

    bir_proof = json.loads((directory / "bir-proof.json").read_text())
    wasm_proof = json.loads((directory / "wasm-proof.json").read_text())
    specification_sha256 = bir_proof["specification_sha256"]
    if wasm_proof["specification_sha256"] != specification_sha256:
        sys.exit("proof receipts disagree on the specification digest")
    if specification_sha256 != digest("Model.lean"):
        sys.exit("Model.lean changed since the proof receipt was checked")

    roots = []
    nodes = [
        node("memory", "memory", "Unmodeled memory operations follow the declared profile", "assumed",
             dependencies=("provider",)),
        node("provider", "contract", "The indirect provider respects the declared environment contract",
             "assumed", "Assumptions.txt"),
        node("lean", "tool", "Lean verifier version", "checked", "lean-version.txt"),
        {
            "id": "specification", "kind": "specification", "label": "Specification bound by the proof receipts",
            "status": "checked", "evidence": "Model.lean", "evidence_sha256": specification_sha256,
            "depends_on": [],
        },
    ]
    for target, artifact, operation, _, _, _ in targets:
        roots.append({
            "property_id": "ledger-transitions", "target": target, "artifact": artifact,
            "artifact_sha256": digest(artifact), "node": f"{target}.root",
        })
        proof_file = f"{target}-proof.json"
        proof = json.loads((directory / proof_file).read_text())
        audit_names = proof["outcome"]["audit"]["axioms"]
        if target == "bir":
            tool = {
                "id": "bir.tool", "kind": "tool", "label": "Paired BIR compiler identity from the capture record",
                "status": "checked", "evidence": "bir/capture.json",
                "evidence_sha256": digest("bir/capture.json"), "depends_on": [],
            }
        else:
            tool = node(f"{target}.tool", "tool", f"{target} tool version", "checked", f"{target}-version.txt")
        nodes += [
            node(f"{target}.root", "artifact", f"Ledger {operation} on {target}", "checked", artifact,
                 ("specification", f"{target}.decoder", f"{target}.control", f"{target}.proof", f"{target}.mapping")),
            node(f"{target}.decoder", "decoder", f"{target} decoder correctness beyond tested anchors",
                 "assumed", dependencies=("memory", f"{target}.tool")),
            tool,
            node(f"{target}.control", "check", f"Independent {target} positive and mutated checks", "checked",
                 f"{target}-control.json"),
            node(f"{target}.proof", "proof", f"Kernel-checked {operation} projection", "proved", proof_file,
                 ("lean", *(f"{target}.axiom.{name}" for name in audit_names))),
            node(f"{target}.mapping", "manual-mapping", f"Manual {operation} source-to-artifact correspondence",
                 "assumed"),
        ]
        nodes.extend(node(f"{target}.axiom.{name}", "axiom", name, "assumed") for name in audit_names)
    save("trust.json", {"version": 1, "roots": roots, "nodes": nodes})


if __name__ == "__main__":
    main()
