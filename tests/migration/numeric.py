import json, subprocess, sys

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
    for c in cases:
        if not {"id","available","cost","raw"}.issubset(c):
            print("FAIL: bad case keys", file=sys.stderr); sys.exit(2)
        if not isinstance(c["raw"], int) or not (0 <= c["raw"] < 2**64):
            print("FAIL: bad raw", file=sys.stderr); sys.exit(2)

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
        try:
            return int(out, 10), None
        except ValueError:
            return None, f"bad stdout={out!r}"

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
                    raise SystemExit(f"{profile} {engine_name} {case['id']}: got {actual}, expected {case['raw']}: {error}")
                counts[engine_name] = counts.get(engine_name, 0) + 1
        if sorted(counts.values()) != [49, 49, 49]:
            raise SystemExit(f"incomplete {profile} observations: {counts}")
        print(profile, counts)
    print("PASS 294 BASELINE OBSERVATIONS")


if __name__ == "__main__":
    main()
