#!/usr/bin/env python3
"""#38 calibrated input checks and raw percentile replay (checkpoint, not a
qualification).

Replays the E5 calibration baseline without running any measurement:
- verifies the workload and fixture inputs (digests, repetitions, workload
  statuses) against the recorded baseline;
- verifies the toolchain identity fields (Lean version + commit);
- verifies the reference-host resource identity fields (the E5 reference
  workstation: AMD Ryzen AI Max+ 395; plus the hosted Ubuntu profile);
- recomputes the nearest-rank P95 from the RAW samples and compares with the
  recorded percentile;
- preserves invalid samples (errors, unavailable workloads) verbatim;
- reports the seven thresholds confirmed by the owner after E5, preserving
  the historical E5 decision separately from the pending measurements.
Exit 0 only when every recorded check matches its raw evidence.
"""
import hashlib
import json
import math
import sys
from pathlib import Path

root = Path(sys.argv[1]) if len(sys.argv) > 1 else Path(".")
cal = root / "benchmarks/calibration"
failures = []


def check(label, cond, detail=""):
    if not cond:
        failures.append(f"{label}: {detail}")
    return cond


def nearest_rank_p95(values):
    s = sorted(values)
    k = max(1, min(math.ceil(0.95 * len(s)), len(s)))
    return s[k - 1]


def main():
    baseline = json.loads((cal / "baseline.json").read_text())
    workloads = json.loads((cal / "workloads.json").read_text())

    # 1. Fixture input checks: the recorded digests match the current files.
    for name, want in baseline["fixture_sha256"].items():
        got = hashlib.sha256((cal / name).read_bytes()).hexdigest()
        check(f"fixture digest {name}", got == want, f"{got} != {want}")

    # 2. Workload input checks: the recorded workload contract matches.
    check("workloads version", workloads.get("version") == 1, workloads.get("version"))
    names = [w["name"] for w in workloads["workloads"]]
    check("workload names", names == ["reference_kernel", "end_to_end"], names)
    reps = {w["name"]: w.get("repetitions") for w in workloads["workloads"]}
    check("reference_kernel repetitions == 5", reps["reference_kernel"] == 5, reps)
    check("end_to_end declared unavailable",
          any(w.get("status") == "unavailable" for w in workloads["workloads"]),
          "no unavailable workload")

    # 3. Toolchain identity.
    tc = baseline["toolchain"]
    check("lean version 4.36.0", tc["lean"] == "4.36.0", tc)
    check("lean commit recorded", tc["commit"] == "611c117bfaf7b7ae1cfcf246ce6fba31e8f509e9", tc)

    # 4. Reference-host resource identities (recorded, not measured here).
    hosts = {m["runner"]: m for m in baseline["measurements"]}
    check("reference workstation present", "reference-workstation" in hosts, list(hosts))
    rw = hosts.get("reference-workstation", {})
    check("reference cpu", rw.get("cpu") == "AMD Ryzen AI Max+ 395", rw.get("cpu"))
    check("reference os", rw.get("os") == "Linux x86_64", rw.get("os"))
    check("reference memory recorded", isinstance(rw.get("memory_kib"), int) and rw["memory_kib"] > 0, rw.get("memory_kib"))
    ub = hosts.get("ubuntu-24.04", {})
    check("hosted ubuntu profile present", bool(ub), list(hosts))
    check("hosted ubuntu cpu recorded", bool(ub.get("cpu")), ub.get("cpu"))

    # 5. Raw percentile replay: recompute P95 from the raw samples.
    replay = []
    for m in baseline["measurements"]:
        for r in m["results"]:
            row = {"runner": m["runner"], "workload": r["name"], "status": r["status"],
                   "n": r["n"], "repetitions": r.get("repetitions")}
            if r["status"] == "ok" and r.get("samples_seconds"):
                samples = r["samples_seconds"]
                p95 = nearest_rank_p95(samples)
                row["recomputed_p95_seconds"] = p95
                row["recorded_p95_seconds"] = r.get("p95_seconds")
                row["samples_preserved"] = len(samples)
                row["errors_preserved"] = len(r.get("errors", []))
                check(f"p95 replay {m['runner']}/{r['name']}",
                      abs(p95 - (r.get("p95_seconds") or 0)) < 1e-12,
                      f"recomputed {p95} vs recorded {r.get('p95_seconds')}")
                check(f"sample count {m['runner']}/{r['name']}",
                      len(samples) == r["n"], f"{len(samples)} != {r['n']}")
            else:
                # Invalid/unavailable samples preserved verbatim.
                row["reason"] = r.get("reason")
                row["samples_preserved"] = len(r.get("samples_seconds", []))
                row["errors_preserved"] = len(r.get("errors", []))
            replay.append(row)

    # 6. Retain the E5 limits that the owner subsequently confirmed.
    recorded = baseline.get("candidate_end_to_end_seconds", {})
    approved = {"assess": 2, "unchanged": 1, "quick": 3, "development": 10,
                "cold_bir": 60, "ci": 300, "release": 900}
    check("owner-confirmed limits match E5", recorded == approved, recorded)
    limits = {
        key: {"limit_seconds": seconds, "status": "owner-confirmed threshold; measurement deferred to #109"}
        for key, seconds in approved.items()
    }

    # 7. Prior proof sub-step evidence preserved.
    prior = baseline.get("prior_proof_substeps", {})
    check("prior proof substeps preserved", bool(prior), "missing")

    report = {
        "version": 1,
        "study": "e38-calibrated-input-replay",
        "scope": "CHECKPOINT - input checks and raw percentile replay only; no measurement run, no qualification",
        "fixture_sha256": baseline["fixture_sha256"],
        "toolchain": baseline["toolchain"],
        "reference_hosts": {k: {"os": v.get("os"), "cpu": v.get("cpu"), "memory_kib": v.get("memory_kib")}
                            for k, v in hosts.items()},
        "percentile_replay": replay,
        "approved_end_to_end_limits": limits,
        "e5_recorded_limits_status": baseline.get("candidate_status"),
        "failures": failures,
    }
    out = Path(sys.argv[2]) if len(sys.argv) > 2 else Path("e38-replay.json")
    out.write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps({"failures": failures, "rows": len(replay),
                      "limits": {k: v["limit_seconds"] for k, v in limits.items()}}, indent=1))
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
