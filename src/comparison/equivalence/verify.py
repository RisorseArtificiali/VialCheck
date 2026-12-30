#!/usr/bin/env python3
import json
import subprocess
import sys
import tempfile
from pathlib import Path

def fail(msg):
    print("FAIL: " + msg)
    sys.exit(1)

def main():
    if len(sys.argv) != 2:
        fail("usage: verify.py COMMAND_BINARY")
    binary = sys.argv[1]

    with tempfile.TemporaryDirectory() as td:
        d = Path(td)

        def make_left(state_extra=None):
            obs = []
            for i, v in enumerate([["x", 1], ["y", 2], ["x", 3]]):
                st = {"nested": {"value": v[1], "neighbor": 2}}
                if state_extra:
                    st.update(state_extra)
                obs.append({"schema_version": 1, "case_id": "replay", "step_index": i,
                            "input": [i], "result": {"id": v[0]}, "error": None,
                            "state": st, "effects": []})
            return {"schema_version": 1, "case_id": "replay", "status": "pass", "observations": obs}

        def make_right(left, ids=None, state_overrides=None):
            r = json.loads(json.dumps(left))
            if ids:
                for i, nid in enumerate(ids):
                    r["observations"][i]["result"]["id"] = nid
            if state_overrides:
                for i, so in enumerate(state_overrides):
                    if so:
                        for k, v in so.items():
                            if isinstance(v, dict) and isinstance(r["observations"][i]["state"].get(k), dict):
                                r["observations"][i]["state"][k].update(v)
                            else:
                                r["observations"][i]["state"][k] = v
            return r

        def write_json(path, obj):
            path.write_text(json.dumps(obj))

        def run(left, right, rules=None):
            lp = d / "left.json"; rp = d / "right.json"
            write_json(lp, left); write_json(rp, right)
            args = [binary, str(lp), str(rp)]
            if rules is not None:
                rp2 = d / "rules.json"
                write_json(rp2, rules)
                args.append(str(rp2))
            p = subprocess.run(args, capture_output=True, text=True)
            try:
                out = json.loads(p.stdout)
            except Exception as e:
                fail(f"binary did not emit JSON: rc={p.returncode} stdout={p.stdout!r} stderr={p.stderr!r} err={e}")
            return p.returncode, out

        # Case 1: exact (no rules)
        left = make_left()
        right = make_right(left)
        right["observations"][0]["state"]["nested"]["value"] = 9
        rc, out = run(left, right)
        if rc != 1: fail(f"exact: expected rc1, got {rc}: {out}")
        if out.get("status") != "mismatch": fail(f"exact: expected status mismatch, got {out.get('status')}")
        if out.get("first_fail_path") != "/state/nested/value": fail(f"exact: expected first_fail_path /state/nested/value, got {out.get('first_fail_path')}")
        if out.get("raw_left") != left: fail("exact: raw_left mismatch")
        if out.get("raw_right") != right: fail("exact: raw_right mismatch")

        # Case 2: exclude rule
        left = make_left()
        right = make_right(left)
        right["observations"][0]["state"]["nested"]["value"] = 9
        rules = {"schema_version": 1, "rules": [{"id": "ignore_value", "version": 1, "kind": "exclude", "scope": "state", "path": "/nested/value"}]}
        rc, out = run(left, right, rules)
        if rc != 0: fail(f"exclude: expected rc0, got {rc}: {out}")
        if out.get("status") != "pass": fail(f"exclude: expected pass, got {out.get('status')}")
        if out.get("raw_left") != left: fail("exclude: raw_left mismatch")
        if out.get("raw_right") != right: fail("exclude: raw_right mismatch")
        steps = out.get("steps") or []
        if len(steps) != 3: fail(f"exclude: expected 3 steps, got {len(steps)}")
        if steps[0].get("compared_left", {}).get("state", {}).get("nested", {}).get("value") is not None: fail("exclude: step0 compared_left.state.nested.value should be None")
        if steps[0].get("compared_right", {}).get("state", {}).get("nested", {}).get("value") is not None: fail("exclude: step0 compared_right.state.nested.value should be None")
        if steps[0].get("status") != "pass": fail(f"exclude: step0 expected pass, got {steps[0].get('status')}")
        step_rules = steps[0].get("rules") or []
        if not any(r.get("id") == "ignore_value" and r.get("version") == 1 and r.get("kind") == "exclude" and r.get("scope") == "state" and r.get("path") == "/nested/value" for r in step_rules):
            fail(f"exclude: step0 rules missing metadata: {step_rules}")
        if not any(r.get("status") == "applied" for r in step_rules):
            fail(f"exclude: step0 rule status not applied: {step_rules}")

        # Case 3: neighbor mismatch
        left = make_left()
        right = make_right(left)
        right["observations"][0]["state"]["nested"]["neighbor"] = 9
        rules = {"schema_version": 1, "rules": [{"id": "ignore_value", "version": 1, "kind": "exclude", "scope": "state", "path": "/nested/value"}]}
        rc, out = run(left, right, rules)
        if rc != 1: fail(f"neighbor: expected rc1, got {rc}: {out}")
        if out.get("status") != "mismatch": fail(f"neighbor: expected mismatch, got {out.get('status')}")
        if out.get("first_fail_step") != 0: fail(f"neighbor: expected first_fail_step 0, got {out.get('first_fail_step')}")
        if out.get("first_fail_path") != "/state/nested/neighbor":
            fail(f"neighbor: unexpected first_fail_path {out.get('first_fail_path')}")

        # Case 4: correlate positive
        left = make_left()
        right = make_right(left, ids=["z", "w", "z"])
        rules = {"schema_version": 1, "rules": [{"id": "peer_id", "version": 1, "kind": "correlate-id", "scope": "trace", "path": "/result/id"}]}
        rc, out = run(left, right, rules)
        if rc != 0: fail(f"correlate: expected rc0, got {rc}: {out}")
        if out.get("status") != "pass": fail(f"correlate: expected pass, got {out.get('status')}")
        if out.get("raw_left") != left: fail("correlate: raw_left mismatch")
        if out.get("raw_right") != right: fail("correlate: raw_right mismatch")
        steps = out.get("steps") or []
        if len(steps) != 3: fail(f"correlate: expected 3 steps, got {len(steps)}")
        for i, step in enumerate(steps):
            cl = step.get("compared_left", {}).get("result", {}).get("id")
            cr = step.get("compared_right", {}).get("result", {}).get("id")
            if not (isinstance(cl, dict) and cl.get("type") == "string" and cl.get("value") == left["observations"][i]["result"]["id"]):
                fail(f"correlate: step{i} compared_left.result.id unexpected: {cl}")
            if not (isinstance(cr, dict) and cr.get("type") == "string" and cr.get("value") == left["observations"][i]["result"]["id"]):
                fail(f"correlate: step{i} compared_right.result.id unexpected: {cr}")
            step_rules = step.get("rules") or []
            if not any(r.get("id") == "peer_id" and r.get("version") == 1 and r.get("kind") == "correlate-id" and r.get("scope") == "trace" and r.get("path") == "/result/id" for r in step_rules):
                fail(f"correlate: step{i} rules missing metadata: {step_rules}")
            if not any(r.get("status") == "applied" for r in step_rules):
                fail(f"correlate: step{i} rule status not applied: {step_rules}")

        # Case 5: forward conflict
        right = make_right(left, ids=["z", "w", "w"])
        rc, out = run(left, right, rules)
        if rc != 1: fail(f"forward: expected rc1, got {rc}: {out}")
        if out.get("status") != "mismatch": fail(f"forward: expected mismatch, got {out.get('status')}")
        if out.get("first_fail_step") != 2: fail(f"forward: expected first_fail_step 2, got {out.get('first_fail_step')}")
        if out.get("first_fail_path") != "/result/id": fail(f"forward: expected first_fail_path /result/id, got {out.get('first_fail_path')}")

        # Case 6: reverse conflict
        right = make_right(left, ids=["z", "z", "z"])
        rc, out = run(left, right, rules)
        if rc != 1: fail(f"reverse: expected rc1, got {rc}: {out}")
        if out.get("status") != "mismatch": fail(f"reverse: expected mismatch, got {out.get('status')}")
        if out.get("first_fail_step") != 1: fail(f"reverse: expected first_fail_step 1, got {out.get('first_fail_step')}")
        if out.get("first_fail_path") != "/result/id": fail(f"reverse: expected first_fail_path /result/id, got {out.get('first_fail_path')}")

        # Case 6b: equal-id conflict (direct equality masks rule failure)
        right = make_right(left, ids=["z", "w", "x"])
        rc, out = run(left, right, rules)
        if rc != 1: fail(f"equal-id conflict: expected rc1, got {rc}: {out}")
        if out.get("status") != "mismatch": fail(f"equal-id conflict: expected mismatch, got {out.get('status')}")
        if out.get("first_fail_step") != 2: fail(f"equal-id conflict: expected first_fail_step 2, got {out.get('first_fail_step')}")
        if out.get("first_fail_path") != "/result/id": fail(f"equal-id conflict: expected first_fail_path /result/id, got {out.get('first_fail_path')}")
        steps = out.get("steps") or []
        if len(steps) != 3: fail(f"equal-id conflict: expected 3 steps, got {len(steps)}")
        if steps[2].get("status") != "mismatch": fail(f"equal-id conflict: steps[2].status expected mismatch, got {steps[2].get('status')}")
        if steps[2].get("mismatch", {}).get("step") != 2: fail(f"equal-id conflict: steps[2].mismatch.step expected 2, got {steps[2].get('mismatch', {}).get('step')}")

        # Case 7: exact high precision numeric lexical values preserve raw evidence and mismatch
        left_precise = json.loads(json.dumps(make_left()))
        left_precise["observations"][0]["state"]["nested"]["value"] = 9000
        left_precise_text = json.dumps(left_precise).replace('9000', '0.1000000000000000001')
        right_precise_text = json.dumps(left_precise).replace('9000', '0.1000000000000000002')
        lp = d / "precise.left.json"; rp = d / "precise.right.json"
        lp.write_text(left_precise_text); rp.write_text(right_precise_text)
        p = subprocess.run([binary, str(lp), str(rp)], capture_output=True, text=True)
        if p.returncode != 1: fail(f"precise: expected rc1, got {p.returncode}: {p.stdout}")
        out = json.loads(p.stdout, parse_float=__import__('decimal').Decimal)
        if out.get("status") != "mismatch": fail(f"precise: expected mismatch, got {out.get('status')}")
        if out.get("raw_left", {}).get("observations", [{}])[0].get("state", {}).get("nested", {}).get("value") != __import__('decimal').Decimal('0.1000000000000000001'):
            fail("precise: raw_left numeric lexical value not preserved")
        if out.get("raw_right", {}).get("observations", [{}])[0].get("state", {}).get("nested", {}).get("value") != __import__('decimal').Decimal('0.1000000000000000002'):
            fail("precise: raw_right numeric lexical value not preserved")

        # Case 8: one-sided excluded object field passes
        left = make_left()
        right = make_right(left)
        del right["observations"][0]["state"]["nested"]["value"]
        rules = {"schema_version": 1, "rules": [{"id": "exc", "version": 1, "kind": "exclude", "scope": "state", "path": "/nested/value"}]}
        rc, out = run(left, right, rules)
        if rc != 0: fail(f"exclude-presence: expected rc0, got {rc}: {out}")
        if out.get("status") != "pass": fail(f"exclude-presence: expected pass, got {out.get('status')}")
        steps = out.get("steps") or []
        if not any(r.get("status") == "applied" for r in (steps[0].get("rules") or [])):
            fail(f"exclude-presence: step0 rule status not applied: {steps[0].get('rules')}")

        # Case 9: same path overlap invalid
        left = make_left()
        rules = {"schema_version": 1, "rules": [
            {"id": "exc", "version": 1, "kind": "exclude", "scope": "result", "path": "/id"},
            {"id": "corr", "version": 1, "kind": "correlate-id", "scope": "trace", "path": "/result/id"}
        ]}
        rc, out = run(left, left, rules)
        if out.get("status") != "invalid": fail(f"overlap: expected invalid, got {out.get('status')}")

        # Case 10: malformed ~2 pointer invalid
        rules = {"schema_version": 1, "rules": [{"id": "bad", "version": 1, "kind": "exclude", "scope": "state", "path": "/nested/~2"}]}
        rc, out = run(left, left, rules)
        if out.get("status") != "invalid": fail(f"bad-pointer: expected invalid, got {out.get('status')}")

        # Case 11: absent correlation rule not applied
        rules = {"schema_version": 1, "rules": [{"id": "corr", "version": 1, "kind": "correlate-id", "scope": "trace", "path": "/result/nonexistent"}]}
        rc, out = run(left, left, rules)
        if rc != 0: fail(f"absent: expected rc0, got {rc}: {out}")
        steps = out.get("steps") or []
        if any(r.get("status") == "applied" for r in (steps[0].get("rules") or [])):
            fail(f"absent: step0 rule should not be applied: {steps[0].get('rules')}")

        # Case 12: unsupported boolean mismatch
        right = make_right(left)
        right["observations"][0]["result"]["id"] = True
        rules = {"schema_version": 1, "rules": [{"id": "corr", "version": 1, "kind": "correlate-id", "scope": "trace", "path": "/result/id"}]}
        rc, out = run(right, right, rules)
        if rc != 1: fail(f"typed: expected rc1, got {rc}: {out}")
        if out.get("status") not in {"invalid", "mismatch"}: fail(f"typed: expected invalid/mismatch, got {out.get('status')}")

        # Case 13: both row case IDs wrong invalid
        right = make_right(left)
        right["observations"][0]["case_id"] = "wrong"
        rc, out = run(right, right)
        if out.get("status") != "invalid": fail(f"wrong-case: expected invalid, got {out.get('status')}")

        # Case 14: missing effects invalid
        right = make_right(left)
        del right["observations"][0]["effects"]
        rc, out = run(right, right)
        if out.get("status") != "invalid": fail(f"missing-part: expected invalid, got {out.get('status')}")

        # Case 7: unknown rule version
        rules = {"schema_version": 1, "rules": [{"id": "peer_id", "version": 2, "kind": "correlate-id", "scope": "trace", "path": "/result/id"}]}
        rc, out = run(left, right, rules)
        if rc != 1: fail(f"unknown version: expected rc1, got {rc}: {out}")
        if out.get("status") != "invalid": fail(f"unknown version: expected invalid, got {out.get('status')}")
        steps = out.get("steps") or []
        for i, step in enumerate(steps):
            step_rules = step.get("rules") or []
            if any(r.get("status") == "applied" for r in step_rules):
                fail(f"unknown version: step{i} rule should not be active: {step_rules}")

        # Case 15: array excluded positions retain original position mismatch
        def peer(states, ids=None):
            return {"schema_version": 1, "case_id": "array", "status": "pass", "observations": [
                {"schema_version": 1, "case_id": "array", "step_index": i, "input": [i],
                 "result": {"id": ids[i] if ids else "same"}, "error": None, "state": state, "effects": []}
                for i, state in enumerate(states)]}
        rules_arr = {"schema_version": 1, "rules": [
            {"id": "a", "version": 1, "kind": "exclude", "scope": "state", "path": "/items/0"},
            {"id": "b", "version": 1, "kind": "exclude", "scope": "state", "path": "/items/1"}
        ]}
        rc, out = run(peer([{"items": [10, 20, 30]}]), peer([{"items": [11, 20, 31]}]), rules_arr)
        if rc != 1: fail(f"array-sibling: expected rc1, got {rc}: {out}")
        if out.get("status") != "mismatch": fail(f"array-sibling: expected mismatch, got {out.get('status')}")
        if out.get("first_fail_path") != "/state/items/2": fail(f"array-sibling: expected first_fail_path /state/items/2, got {out.get('first_fail_path')}")
        steps = out.get("steps") or []
        if steps[0].get("compared_left", {}).get("state", {}).get("items") != [None, None, 30]:
            fail(f"array-sibling: compared_left items unexpected: {steps[0].get('compared_left')}")

        # Case 16: zero-prefixed array path cannot alias valid correlation conflict
        l = peer([{"items": [0, {"id": "a"}]}, {"items": [0, {"id": "a"}]}])
        r = peer([{"items": [0, {"id": "z"}]}, {"items": [0, {"id": "w"}]}])
        rules_alias = {"schema_version": 1, "rules": [
            {"id": "exc", "version": 1, "kind": "exclude", "scope": "state", "path": "/items/01/id"},
            {"id": "id", "version": 1, "kind": "correlate-id", "scope": "trace", "path": "/state/items/1/id"}
        ]}
        rc, out = run(l, r, rules_alias)
        if rc != 1: fail(f"array-alias: expected rc1, got {rc}: {out}")
        if out.get("status") != "mismatch": fail(f"array-alias: expected mismatch, got {out.get('status')}")
        if out.get("first_fail_step") != 1: fail(f"array-alias: expected first_fail_step 1, got {out.get('first_fail_step')}")
        if out.get("first_fail_path") != "/state/items/1/id": fail(f"array-alias: expected first_fail_path /state/items/1/id, got {out.get('first_fail_path')}")

        # Case 17: two same-step disjoint conflicts preserve first configured path
        l = peer([{"branch_id": "a"}, {"branch_id": "a"}], ["x", "x"])
        r = peer([{"branch_id": "z"}, {"branch_id": "w"}], ["z", "w"])
        rules_order = {"schema_version": 1, "rules": [
            {"id": "res", "version": 1, "kind": "correlate-id", "scope": "trace", "path": "/result/id"},
            {"id": "branch", "version": 1, "kind": "correlate-id", "scope": "trace", "path": "/state/branch_id"}
        ]}
        rc, out = run(l, r, rules_order)
        if rc != 1: fail(f"order-failures: expected rc1, got {rc}: {out}")
        if out.get("status") != "mismatch": fail(f"order-failures: expected mismatch, got {out.get('status')}")
        if out.get("first_fail_step") != 1: fail(f"order-failures: expected first_fail_step 1, got {out.get('first_fail_step')}")
        if out.get("first_fail_path") != "/result/id": fail(f"order-failures: expected first_fail_path /result/id, got {out.get('first_fail_path')}")

        # Case 18: one-sided absent array index1 with no other difference passes, raw arrays intact
        left = make_left()
        right = make_right(left)
        left["observations"][0]["state"]["items"] = [10, 20]
        right["observations"][0]["state"]["items"] = [10]
        rules_arr = {"schema_version": 1, "rules": [{"id": "mask", "version": 1, "kind": "exclude", "scope": "state", "path": "/items/1"}]}
        rc, out = run(left, right, rules_arr)
        if rc != 0: fail(f"one-sided-absent-array: expected rc0, got {rc}: {out}")
        if out.get("status") != "pass": fail(f"one-sided-absent-array: expected pass, got {out.get('status')}")
        if out.get("raw_left", {}).get("observations", [{}])[0].get("state", {}).get("items") != [10, 20]:
            fail(f"one-sided-absent-array: raw_left items not intact: {out.get('raw_left')}")
        if out.get("raw_right", {}).get("observations", [{}])[0].get("state", {}).get("items") != [10]:
            fail(f"one-sided-absent-array: raw_right items not intact: {out.get('raw_right')}")
        steps = out.get("steps") or []
        if not any(r.get("status") == "applied" for r in (steps[0].get("rules") or [])):
            fail(f"one-sided-absent-array: step0 rule status not applied: {steps[0].get('rules')}")

        # Case 19: actual unexcluded array tail still fails at original index2
        left = make_left()
        right = make_right(left)
        left["observations"][0]["state"]["items"] = [10, 20, 30]
        right["observations"][0]["state"]["items"] = [10]
        rc, out = run(left, right, rules_arr)
        if rc != 1: fail(f"unexcluded-array-tail: expected rc1, got {rc}: {out}")
        if out.get("status") != "mismatch": fail(f"unexcluded-array-tail: expected mismatch, got {out.get('status')}")
        if out.get("first_fail_path") != "/state/items/2": fail(f"unexcluded-array-tail: expected first_fail_path /state/items/2, got {out.get('first_fail_path')}")

        print("PASS")

if __name__ == "__main__":
    main()
