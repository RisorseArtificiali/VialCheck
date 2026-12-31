import json, re, subprocess, sys


def main():
    argv = sys.argv[1:]
    if len(argv) != 5:
        print("usage: argv CASE_INDEX_JSON CAPTURE_ROOT PAIRED_COMPILER WASMTIME ENDIVE_CALL", file=sys.stderr)
        sys.exit(2)
    case_json, capture_root, compiler, wasmt, endive = argv
    with open(case_json) as f:
        cases = json.load(f)
    if not isinstance(cases, list) or len(cases) != 49:
        print("FAIL: case index must contain exactly 49 objects", file=sys.stderr)
        sys.exit(2)

    ids = set()
    pairs = set()
    for c in cases:
        if not isinstance(c, dict) or not {"id", "available", "cost", "raw"}.issubset(c):
            print("FAIL: bad case keys", file=sys.stderr)
            sys.exit(2)
        try:
            id_is_new = c["id"] not in ids
        except TypeError:
            print("FAIL: bad case id", file=sys.stderr)
            sys.exit(2)
        if not id_is_new:
            print(f"FAIL: duplicate case id {c['id']!r}", file=sys.stderr)
            sys.exit(2)
        ids.add(c["id"])

        values = []
        for key, bits in (("available", 32), ("cost", 32), ("raw", 64)):
            value = c[key]
            if (not isinstance(value, int) or isinstance(value, bool)
                    or not 0 <= value < (1 << bits)):
                print(f"FAIL: bad {key} for case {c['id']!r}", file=sys.stderr)
                sys.exit(2)
            values.append(value)
        pair = (values[0], values[1])
        if pair in pairs:
            print(f"FAIL: duplicate (available,cost) pair {pair!r}", file=sys.stderr)
            sys.exit(2)
        pairs.add(pair)

    def i32_arg(n):
        return n if n < 2147483648 else n - 4294967296

    def run(cmd):
        try:
            r = subprocess.run(cmd, capture_output=True, text=True, timeout=20)
        except subprocess.TimeoutExpired:
            return None, "timeout"
        except Exception as e:
            return None, str(e)
        if r.returncode != 0:
            return None, f"rc={r.returncode} stderr={r.stderr.strip()}"
        out = r.stdout.strip()
        if re.fullmatch(r"(?:0|-[1-9][0-9]*|[1-9][0-9]*)", out, flags=re.ASCII) is None:
            return None, f"bad stdout={out!r}"
        actual = int(out, 10)
        if not -(1 << 63) <= actual < (1 << 64):
            return None, f"backend result out of range: {out!r}"
        return actual, None

    for profile in ("minimal", "production"):
        bir = f"{capture_root}/{profile}/consume.bir"
        wasm = f"{capture_root}/{profile}/consume.wasm"
        counts = {}
        for case in cases:
            A, B = case["available"], case["cost"]
            commands = [("bir", [compiler, "--vialcheck-bir", bir, "consume", str(A), str(B)]), ("wasmtime", [wasmt, "run", "--invoke", "consume", wasm, str(i32_arg(A)), str(i32_arg(B))]), ("endive", [endive, wasm, "consume", str(A), str(B)])]
            for engine_name, command in commands:
                actual, error = run(command)
                if error is not None or actual is None or actual % (1 << 64) != case["raw"]:
                    if error is not None and error.startswith("backend result out of range:"):
                        raise SystemExit(f"{profile} {engine_name} {case['id']}: {error}")
                    raise SystemExit(f"{profile} {engine_name} {case['id']}: got {actual}, expected {case['raw']}: {error}")
                counts[engine_name] = counts.get(engine_name, 0) + 1
        if sorted(counts.values()) != [49, 49, 49]:
            raise SystemExit(f"incomplete {profile} observations: {counts}")
        print(profile, counts)
    print("PASS 294 BASELINE OBSERVATIONS")


if __name__ == "__main__":
    main()
