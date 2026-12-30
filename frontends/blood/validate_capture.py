#!/usr/bin/env python3
import hashlib, json, os, sys

def fail(reason):
    print("FAIL: " + reason)
    sys.exit(1)

def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            b = f.read(65536)
            if not b:
                break
            h.update(b)
    return h.hexdigest()

def load_json(path, label):
    def no_dupes(pairs):
        obj = {}
        for k, v in pairs:
            if k in obj:
                raise ValueError(f"duplicate JSON member: {k}")
            obj[k] = v
        return obj
    try:
        with open(path, "rb") as f:
            data = json.load(f, object_pairs_hook=no_dupes)
    except Exception as e:
        fail(f"cannot read {label}: {e}")
    if not isinstance(data, dict):
        fail(f"{label} is not a JSON object")
    return data

def is_hex64(s):
    return isinstance(s, str) and len(s) == 64 and all(c in "0123456789abcdef" for c in s)

def main():
    if len(sys.argv) != 2:
        fail("usage: validate_capture.py CAPTURE_DIR")
    cdir = sys.argv[1]
    if not os.path.isdir(cdir):
        fail("capture directory does not exist or is not a directory")
    manifest_path = os.path.join(cdir, "manifest.json")
    capture_path = os.path.join(cdir, "capture.json")
    bir_path = os.path.join(cdir, "consume.bir")
    wasm_path = os.path.join(cdir, "consume.wasm")
    for p, label in [(manifest_path,"manifest.json"),(capture_path,"capture.json"),(bir_path,"consume.bir"),(wasm_path,"consume.wasm")]:
        if not os.path.isfile(p):
            fail(f"missing required file: {label}")

    manifest = load_json(manifest_path, "manifest.json")
    capture = load_json(capture_path, "capture.json")

    # version: integer 1, no bool
    mv = manifest.get("version")
    if type(mv) is not int or mv != 1:
        fail("manifest version must be integer 1")
    if "version" in capture:
        cv = capture["version"]
        if type(cv) is not int or cv != 1:
            fail("capture version must be integer 1")

    # required top-level fields
    for k in ["profile","compiler_revision","options","target","invocation","capture_evidence","artifacts"]:
        if k not in manifest:
            fail(f"manifest missing field: {k}")
    for k in ["compiler_sha256","package_sha256","source_sha256","bir_sha256","wasm_sha256","build_exit","invocation","environment","source","profile","compiler_revision"]:
        if k not in capture:
            fail(f"capture missing field: {k}")

    # types
    if not isinstance(manifest["profile"], str) or not manifest["profile"]:
        fail("manifest profile must be a non-empty string")
    if manifest["profile"] not in ("minimal","production"):
        fail("unknown profile: " + manifest["profile"])
    if not isinstance(manifest["compiler_revision"], str) or not manifest["compiler_revision"]:
        fail("manifest compiler_revision must be a non-empty string")
    if not isinstance(manifest["options"], list) or not all(isinstance(o, str) for o in manifest["options"]):
        fail("manifest options must be a list of strings")
    if not isinstance(manifest["target"], str) or not manifest["target"]:
        fail("manifest target must be a non-empty string")
    if not isinstance(manifest["invocation"], list) or not all(isinstance(x, str) for x in manifest["invocation"]):
        fail("manifest invocation must be a list of strings")
    if not isinstance(manifest["capture_evidence"], str) or not manifest["capture_evidence"]:
        fail("manifest capture_evidence must be a non-empty string")
    if not isinstance(manifest["artifacts"], list):
        fail("manifest artifacts must be a list")

    for k in ["compiler_sha256","package_sha256","source_sha256","bir_sha256","wasm_sha256"]:
        if not is_hex64(capture[k]):
            fail(f"capture {k} must be a 64-char lowercase hex digest")
    if type(capture["build_exit"]) is not int:
        fail("capture build_exit must be an integer")
    if capture["build_exit"] != 0:
        fail("capture build_exit must be 0")
    if not isinstance(capture["invocation"], list) or not all(isinstance(x, str) for x in capture["invocation"]):
        fail("capture invocation must be a list of strings")
    if not isinstance(capture["environment"], list) or not all(isinstance(x, str) for x in capture["environment"]):
        fail("capture environment must be a list of strings")
    if not isinstance(capture["source"], str) or not capture["source"]:
        fail("capture source must be a non-empty string")
    if not isinstance(capture["profile"], str) or not capture["profile"]:
        fail("capture profile must be a non-empty string")
    if not isinstance(capture["compiler_revision"], str) or not capture["compiler_revision"]:
        fail("capture compiler_revision must be a non-empty string")

    # matching compiler revision/profile
    if manifest["compiler_revision"] != capture["compiler_revision"]:
        fail("compiler_revision mismatch between manifest and capture")
    if manifest["profile"] != capture["profile"]:
        fail("profile mismatch between manifest and capture")
    if capture["profile"] not in ("minimal","production"):
        fail("unknown profile: " + capture["profile"])

    # invocation arrays match
    if manifest["invocation"] != capture["invocation"]:
        fail("invocation mismatch between manifest and capture")

    # capture evidence path: must resolve to this capture.json
    ev = manifest["capture_evidence"]
    if os.path.basename(ev) != "capture.json":
        fail("capture_evidence must reference capture.json")
    try:
        ev_real = os.path.realpath(ev)
        cap_real = os.path.realpath(capture_path)
    except Exception as e:
        fail(f"cannot resolve capture_evidence path: {e}")
    if ev_real != cap_real:
        fail("capture_evidence does not resolve to this capture.json")

    # artifacts: exactly two, kinds blood-bir and wasm, each once
    arts = manifest["artifacts"]
    if len(arts) != 2:
        fail("manifest must contain exactly two artifacts")
    kinds = []
    for a in arts:
        if not isinstance(a, dict):
            fail("artifact must be an object")
        for k in ["kind","location","digest","type_metadata","effects","identity"]:
            if k not in a:
                fail(f"artifact missing field: {k}")
        if not isinstance(a["kind"], str) or not a["kind"]:
            fail("artifact kind must be a non-empty string")
        if not isinstance(a["location"], str) or not a["location"]:
            fail("artifact location must be a non-empty string")
        if not is_hex64(a["digest"]):
            fail("artifact digest must be a 64-char lowercase hex digest")
        if not isinstance(a["type_metadata"], str):
            fail("artifact type_metadata must be a string")
        if not isinstance(a["effects"], list) or not all(isinstance(x, str) for x in a["effects"]):
            fail("artifact effects must be a list of strings")
        if not isinstance(a["identity"], str) or not a["identity"]:
            fail("artifact identity must be a non-empty string")
        kinds.append(a["kind"])
    if sorted(kinds) != ["blood-bir","wasm"]:
        fail("artifacts must contain exactly kinds blood-bir and wasm, each once")

    bir_art = next(a for a in arts if a["kind"] == "blood-bir")
    wasm_art = next(a for a in arts if a["kind"] == "wasm")

    # exact artifact locations
    try:
        bir_real = os.path.realpath(bir_art["location"])
        wasm_real = os.path.realpath(wasm_art["location"])
        bir_expected = os.path.realpath(bir_path)
        wasm_expected = os.path.realpath(wasm_path)
    except Exception as e:
        fail(f"cannot resolve artifact location: {e}")
    if bir_real != bir_expected:
        fail("blood-bir artifact location does not match consume.bir")
    if wasm_real != wasm_expected:
        fail("wasm artifact location does not match consume.wasm")

    # stream digests
    bir_digest = sha256_file(bir_path)
    wasm_digest = sha256_file(wasm_path)
    if bir_digest != bir_art["digest"]:
        fail("blood-bir digest mismatch")
    if wasm_digest != wasm_art["digest"]:
        fail("wasm digest mismatch")
    if bir_digest != capture["bir_sha256"]:
        fail("capture bir_sha256 does not match streamed consume.bir")
    if wasm_digest != capture["wasm_sha256"]:
        fail("capture wasm_sha256 does not match streamed consume.wasm")
    if bir_art["digest"] != capture["bir_sha256"]:
        fail("conflicting blood-bir digests between manifest and capture")
    if wasm_art["digest"] != capture["wasm_sha256"]:
        fail("conflicting wasm digests between manifest and capture")

    # artifact metadata equality
    if bir_art["type_metadata"] != wasm_art["type_metadata"]:
        fail("artifact type_metadata mismatch between blood-bir and wasm")
    if bir_art["effects"] != wasm_art["effects"]:
        fail("artifact effects mismatch between blood-bir and wasm")

    # invocation structure
    inv = manifest["invocation"]
    if not inv or inv[0] != "/usr/bin/env":
        fail("invocation must start with /usr/bin/env")
    env = capture["environment"]
    if inv[1:1+len(env)] != env:
        fail("invocation must begin with /usr/bin/env followed by exact recorded environment prefix")
    # exactly one BLOOD_CAPTURE_BIR assignment, path resolves to consume.bir
    bir_assigns = [e for e in env if e.startswith("BLOOD_CAPTURE_BIR=")]
    if len(bir_assigns) != 1:
        fail("exactly one BLOOD_CAPTURE_BIR assignment required")
    bir_assign_path = bir_assigns[0][len("BLOOD_CAPTURE_BIR="):]
    try:
        bir_assign_real = os.path.realpath(bir_assign_path)
    except Exception as e:
        fail(f"cannot resolve BLOOD_CAPTURE_BIR path: {e}")
    if bir_assign_real != bir_expected:
        fail("BLOOD_CAPTURE_BIR path does not resolve to consume.bir")

    # target
    if manifest["target"] != "wasm32-unknown-unknown":
        fail("target must be wasm32-unknown-unknown")
    if "--target" not in inv:
        fail("invocation missing --target")
    ti = inv.index("--target")
    if ti + 1 >= len(inv) or inv[ti+1] != "wasm32-unknown-unknown":
        fail("invocation --target must be wasm32-unknown-unknown")

    # exactly one -o to consume.wasm
    out_paths = []
    for i, tok in enumerate(inv):
        if tok == "-o" and i + 1 < len(inv):
            out_paths.append(inv[i+1])
    if len(out_paths) != 1:
        fail("invocation must contain exactly one -o output path")
    try:
        out_real = os.path.realpath(out_paths[0])
    except Exception as e:
        fail(f"cannot resolve invocation output path: {e}")
    if out_real != wasm_expected:
        fail("invocation output path does not match consume.wasm")

    # canonical minimal flags or production flags, in order
    profile = manifest["profile"]
    if profile == "minimal":
        expected_opts = ["--dev","--opt","0"]
    else:
        expected_opts = ["--release"]
    if manifest["options"] != expected_opts:
        fail(f"manifest options must be {expected_opts} for profile {profile}")
    # options must appear in invocation in order
    pos = -1
    for opt in expected_opts:
        try:
            idx = inv.index(opt, pos + 1)
        except ValueError:
            fail(f"manifest option {opt!r} missing from invocation")
        pos = idx

    # build code exact int zero (build_exit already checked; also ensure no other exit-like field)
    if type(capture["build_exit"]) is not int or capture["build_exit"] != 0:
        fail("capture build_exit must be exact integer 0")

    print("OK")

if __name__ == "__main__":
    main()
