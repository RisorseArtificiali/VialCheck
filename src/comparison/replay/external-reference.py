#!/usr/bin/env python3
import json, sys

def main():
    recording = json.load(open(sys.argv[1]))
    if recording.get("version") != 1:
        print(json.dumps({"schema_version": 1, "case_id": recording.get("case_id"), "status": "invalid", "observations": []}, indent=2))
        return
    case_id = recording.get("case_id")
    requests = {}
    for r in recording.get("requests", []):
        rid = r.get("request_id")
        if rid is None or rid in requests:
            print(json.dumps({"schema_version": 1, "case_id": case_id, "status": "invalid", "observations": []}, indent=2))
            return
        requests[rid] = r
    state = 10
    observations = []
    for delivery in recording.get("deliveries", []):
        rid = delivery.get("request_id")
        req = requests.get(rid)
        if req is None:
            print(json.dumps({"schema_version": 1, "case_id": case_id, "status": "invalid", "observations": []}, indent=2))
            return
        if delivery.get("error") == "reply_underflow":
            code = 65536
            outcome = "error"
            result = None
            error = "reply_underflow"
        else:
            result = delivery.get("result")
            if isinstance(result, bool) or not isinstance(result, int) or not (0 <= result <= 65535):
                print(json.dumps({"schema_version": 1, "case_id": case_id, "status": "invalid", "observations": []}, indent=2))
                return
            code = result
            outcome = "result"
            error = None
        if code != 65536:
            state = (state + code) & 0xFFFFFFFF
        observations.append({
            "request_id": rid,
            "seq": delivery.get("seq", req.get("seq")),
            "branch": delivery.get("branch", req.get("branch")),
            "correlation": delivery.get("correlation", req.get("correlation")),
            "state": {"value": state},
            "delivery_code": code,
            "outcome": outcome,
            "result": result,
            "error": error,
        })
    out = {"schema_version": 1, "case_id": case_id, "status": "pass", "observations": observations}
    print(json.dumps(out, indent=2))

if __name__ == "__main__":
    main()
