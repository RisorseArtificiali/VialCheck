from engine_calls import call_engine


def runtime_events(runtime, executable, pair, case_id, directory):
    directory.mkdir(parents=True, exist_ok=True)
    words = []
    for label, expected_token in (("query-1", 1), ("query-2", 2)):
        try:
            word, receipt = call_engine(runtime, executable, pair, 10, 65538 if label == "query-1" else 65539, directory, label)
        except Exception as exc:
            return None, {"error": str(exc), "label": label}
        if word is None:
            return None, {"error": receipt.get("error", "missing word") if isinstance(receipt, dict) else "missing word", "label": label}
        token = word & 0xFFFFFFFF
        arguments = word >> 32
        args = [arguments >> 16, arguments & 65535]
        if token != expected_token:
            return None, {"error": "unexpected token", "label": label, "token": token}
        if label == "query-1":
            request = {"seq": 1, "args": args, "service": "svc", "op": "op", "request_id": "req-a", "branch": "branch-a", "correlation": "corr-a"}
        else:
            request = {"seq": 2, "args": args, "service": "svc", "op": "op", "request_id": "req-b", "branch": "branch-b", "correlation": "corr-b"}
        words.append(request)
    events = [
        {"kind": "request", "request": words[0]},
        {"kind": "request", "request": words[1]},
        {"kind": "delivery", "request": words[1]},
        {"kind": "delivery", "request": words[0]},
    ]
    return {"version": 1, "case_id": case_id, "events": events}, None
