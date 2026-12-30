#!/usr/bin/env python3
import json, subprocess, sys
from pathlib import Path
from runtime_requests import runtime_events
from engine_calls import call_engine, decode_delivery

def main():
    args = sys.argv[1:]
    probe_live = False
    if args and args[-1] == "--probe-live":
        probe_live = True
        args = args[:-1]
    recording_path, events_path, pair, native, evaluator, wasmtime, endive, out_dir = args
    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=True)
    runtimes = [("bir", evaluator), ("wasmtime", wasmtime), ("endive", endive)]
    paths = []
    for name, exe in runtimes:
        rdir = out / name
        rdir.mkdir(parents=True, exist_ok=True)
        proposed = json.loads(Path(events_path).read_text())
        try:
            generated, receipt = runtime_events(name, exe, pair, proposed.get("case_id"), rdir)
        except (OSError, TypeError) as exc:
            generated = None
            receipt = {"error": str(exc)}
        if generated is None:
            (rdir / "runtime-events.json").write_text(json.dumps({"version": 1, "case_id": proposed.get("case_id"), "events": []}, indent=2))
            proc = subprocess.run([native, recording_path, str(rdir / "runtime-events.json")], capture_output=True, text=True)
            live_calls = 0
            if probe_live:
                word, probe_receipt = call_engine(name, exe, pair, 10, 65537, rdir, "live-probe")
                if word is None:
                    live_calls = 0
                else:
                    live_calls = decode_delivery(word)[2]
            (rdir / "cursor.json").write_text(proc.stdout)
            (rdir / "stdout.txt").write_text(proc.stdout)
            (rdir / "stderr.txt").write_text(proc.stderr)
            paths.append({
                "runtime": name,
                "status": "unavailable",
                "exit_code": (receipt or {}).get("exit_code"),
                "native_exit_code": proc.returncode,
                "error": (receipt or {}).get("error"),
                "live_calls": live_calls,
                "observations": [],
                "stderr": proc.stderr,
            })
            continue
        (rdir / "runtime-events.json").write_text(json.dumps(generated, indent=2))
        if json.dumps(generated, sort_keys=True) != json.dumps(proposed, sort_keys=True):
            live_calls = 0
            gen_events = generated.get("events", [])
            prop_events = proposed.get("events", [])
            first_known_event = None
            for idx, (g_ev, p_ev) in enumerate(zip(gen_events, prop_events)):
                if json.dumps(g_ev, sort_keys=True) != json.dumps(p_ev, sort_keys=True):
                    first_known_event = idx
                    break
            if first_known_event is None and len(gen_events) != len(prop_events):
                first_known_event = min(len(gen_events), len(prop_events))
            (rdir / "cursor.json").write_text(json.dumps({"released": [], "status": "mismatch"}))
            (rdir / "stdout.txt").write_text("")
            (rdir / "stderr.txt").write_text("")
            paths.append({
                "runtime": name,
                "status": "mismatch",
                "exit_code": 1,
                "error": "configured event differs from runtime request",
                "live_calls": 0,
                "observations": [],
                "stderr": "",
                "first_known_event": first_known_event,
            })
            continue
        proc = subprocess.run([native, recording_path, str(rdir / "runtime-events.json")], capture_output=True, text=True)
        live_calls = 0
        if probe_live:
            word, probe_receipt = call_engine(name, exe, pair, 10, 65537, rdir, "live-probe")
            if word is None:
                live_calls = 0
            else:
                live_calls = decode_delivery(word)[2]
        (rdir / "cursor.json").write_text(proc.stdout)
        (rdir / "stdout.txt").write_text(proc.stdout)
        (rdir / "stderr.txt").write_text(proc.stderr)
        try:
            report = json.loads(proc.stdout)
        except Exception:
            report = {}
        status = report.get("status")
        if (proc.returncode, status) in ((0, "pass"), (1, "mismatch")):
            releases = report.get("released", [])
        else:
            releases = []
        state = 10
        observations = []
        if (proc.returncode, status) in ((0, "pass"), (1, "mismatch"), (2, "invalid")):
            path_status = status
        else:
            path_status = "unavailable"
        for rel in releases:
            if rel.get("error") == "reply_underflow":
                code = 65536
            else:
                r = rel.get("result")
                if isinstance(r, bool) or not isinstance(r, int) or not (0 <= r <= 65535):
                    code = None
                else:
                    code = r
            if code is None:
                path_status = "unavailable"
                break
            word, receipt = call_engine(name, exe, pair, state, code, rdir, f"step-{len(observations)}")
            if word is None:
                path_status = "unavailable"
                break
            state, observed_code, observed_live = decode_delivery(word)
            live_calls += observed_live
            if observed_code != code:
                path_status = "mismatch"
                break
            observations.append({
                "state": state,
                "delivery_code": observed_code,
                "live_calls": observed_live,
                "request_id": rel.get("request_id"),
                "seq": rel.get("seq"),
                "result": rel.get("result"),
                "error": rel.get("error"),
                "observed_state": state,
                "observed_code": observed_code,
            })
        paths.append({
            "runtime": name,
            "status": path_status,
            "exit_code": proc.returncode,
            "error": report.get("error"),
            "live_calls": live_calls,
            "observations": observations,
            "stderr": proc.stderr,
        })
    seqs = [(tuple(o["state"] for o in p["observations"]), tuple(o["delivery_code"] for o in p["observations"])) for p in paths]
    if any(p["status"] == "unavailable" for p in paths):
        overall = "unavailable"
    elif any(p["status"] == "invalid" for p in paths):
        overall = "invalid"
    elif any(p["status"] == "mismatch" for p in paths) or len(set(seqs)) > 1:
        overall = "mismatch"
    elif all(p["status"] == "pass" for p in paths):
        overall = "pass"
    else:
        overall = "invalid"
    out_report = {"status": overall, "paths": paths}
    (out / "report.json").write_text(json.dumps(out_report, indent=2))
    if overall == "mismatch":
        sys.exit(1)
    if overall == "invalid" or overall == "unavailable":
        sys.exit(2)

if __name__ == "__main__":
    main()
