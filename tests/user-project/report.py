#!/usr/bin/env python3
"""Check and summarize the inventory qualification receipts."""

import json
from pathlib import Path
import sys


def main():
    directory = Path(sys.argv[1])

    def read(name):
        return json.loads((directory / f"{name}.json").read_text())

    assessment = read("assessment")
    assert any(f["target"] == "Storage.persist" and f["status"] == "contract_required"
               for f in assessment["findings"]), assessment
    scope = read("scope")
    contracts = [
        f for f in scope["findings"]
        if f["operation"] == "inventory.Storage.persist" and f["status"] == "contract_bound"
    ]
    assert len(contracts) == 1 and contracts[0]["evidence_status"] == "assumed", scope
    storage_contract = contracts[0]["contract_id"]
    review = read("spec-review")
    approval = read("approval")
    assert review["status"] == "review_checked" and review["origin"] == "agent", review
    assert approval["decision"]["specification_sha256"] == review["specification_sha256"], approval
    assert approval["decision"]["assumptions_sha256"] == review["assumptions_sha256"], approval

    targets = []
    for profile in ("minimal", "production"):
        mapping = read(f"{profile}-mapping")
        assert mapping["binding"]["profile"] == profile, mapping
        universe = {"bir": ("bir",), "wasm": ("wasmtime", "endive")}
        replay = read(f"{profile}-runtime")
        assert replay["status"] == "match" and len(replay["cases"]) == 4, replay

        for target, engines in universe.items():
            name = f"{profile}-{target}"
            goals = read(f"{name}-goals")
            assert goals["target_digest"] == mapping["binding"][f"{target}_sha256"], goals
            assert goals["specification_sha256"] == review["specification_sha256"], goals
            assert goals["assumptions_sha256"] == review["assumptions_sha256"], goals
            open_contract_goals = [
                g["id"] for g in goals["goals"] if g["contract"] == storage_contract and g.get("statement") is None
            ]
            assert len(open_contract_goals) == 2, goals
            automatic = read(f"{name}-auto")
            overflow = read(f"{name}-overflow")
            manual = read(f"{name}-manual")
            assert overflow["status"] == manual["status"] == "proved", (overflow, manual)
            assert overflow["assistance"] == manual["assistance"] == "agent"
            assert automatic["assistance"] == "none" and automatic["status"] in ("open", "proved"), automatic
            if automatic["status"] == "open":
                assert automatic["outcome"]["residuals"], automatic
            for proof in (automatic, overflow, manual):
                assert proof["specification_sha256"] == review["specification_sha256"], proof

            links = [row for row in mapping["links"] if row["target"] == target]
            assert len(links) == 2 and all(row["status"] == "inferred" for row in links), links
            repairs = [read(f"{profile}-repair-{index}") for index in range(4)]
            assert all(row["status"] == "repair-validated" and not row["release_eligible"] for row in repairs), repairs
            manual_links = [
                {"link_id": row["validated_link"], "candidate_id": row["validated_candidate"]}
                for row in repairs if row["validated_link"].endswith(f":{target}")
            ]
            assert {r["link_id"]: r["candidate_id"] for r in manual_links} == {
                row["id"]: row["candidates"][0]["id"] for row in links
            }, manual_links
            for case in replay["cases"]:
                for engine in engines:
                    found = [obs for obs in case["observations"] if obs["target"] == engine]
                    assert len(found) == 1 and not found[0]["differences"], found

            targets.append({
                "profile": profile, "target": target, "artifact_sha256": goals["target_digest"],
                "automated": {
                    "inferred_mappings": links, "generated_obligations": len(goals["goals"]),
                    "proof_attempt": {
                        "goal": automatic["goal"]["id"], "status": automatic["status"],
                        "reason": automatic["outcome"]["reason"], "residuals": automatic["outcome"]["residuals"],
                    },
                },
                "manual": {"validated_mappings": manual_links, "checked_goals": [manual["goal"]["id"], overflow["goal"]["id"]]},
                "observed": {"engines": engines, "cases": len(replay["cases"])},
                "residual_assumptions": [{
                    "contract": storage_contract, "unproved_goals": open_contract_goals,
                    "scope": "External storage persistence follows its declared contract.",
                }],
            })

    seeded = read("seeded-runtime")
    assert seeded["status"] == "divergence", seeded
    for case in seeded["cases"]:
        expected = case["expected"]["write_requests"]
        for row in case["observations"]:
            differences = [{"path": "write_requests", "expected": 1, "actual": 2}] if expected == 1 else []
            assert row["differences"] == differences, row
    report = {
        "version": 1, "property_id": "inventory-write",
        "specification_sha256": review["specification_sha256"],
        "assumptions_sha256": review["assumptions_sha256"],
        "approval_status": approval["decision"]["status"],
        "qualification": targets,
        "assessment_gaps": [f for f in assessment["findings"] if f["status"] == "unsupported"],
        "scope_gaps": [f for f in scope["findings"] if f["status"] != "contract_bound"],
        "seeded_divergence": {"path": "write_requests", "expected": 1, "actual": 2},
    }
    (directory / "report.json").write_text(json.dumps(report, indent=2, sort_keys=True) + "\n")
    print("INVENTORY QUALIFICATION REPLAY VERIFIED")


if __name__ == "__main__":
    main()
