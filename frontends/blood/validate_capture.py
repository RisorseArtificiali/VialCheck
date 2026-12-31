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
    if len(sys.argv) not in (4, 5, 6):
        fail("usage: validate_capture.py CAPTURE_DIR COMPILER SOURCE_DIR [PROFILE] [EXPECTED_STORE]")
    cdir, compiler_path, source_dir = sys.argv[1:4]
    requested_profile = sys.argv[4] if len(sys.argv) in (5, 6) else None
    expected_store = sys.argv[5] if len(sys.argv) == 6 else None
    if requested_profile is not None and requested_profile not in ("minimal", "production"):
        fail("invalid profile")
    if expected_store is not None and (not os.path.isabs(expected_store) or not os.path.isdir(expected_store)):
        fail("expected store must be an absolute directory")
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

    if requested_profile is not None and requested_profile != manifest["profile"]:
        fail("requested profile mismatch")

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
    if len(env) not in (8, 9) or env[0] != "-i":
        fail("invalid environment prefix")
    expected_keys = ["PATH", "LC_ALL", "TMPDIR", "HOME", "BLOOD_CAPTURE_BIR", "BLOOD_STD_STORE", "BLOOD_CC"]
    keys = [e.partition('=')[0] for e in env[1:]]
    if keys[:7] != expected_keys or len(keys) != len(set(keys)):
        fail("invalid environment prefix")
    if len(env) == 9:
        if keys[7] != "BLOOD_CACHE_DIR":
            fail("invalid environment prefix")
        cache = env[8].partition('=')[2]
        if not cache or not os.path.isabs(cache):
            fail("invalid environment prefix")
        source = os.path.realpath(source_dir)
        cache = os.path.realpath(cache)
        try:
            common = os.path.commonpath([source, cache])
        except ValueError:
            fail("invalid environment prefix")
        if common == source or common == cache:
            fail("invalid environment prefix")
    for e in env[1:]:
        k, sep, v = e.partition('=')
        if not sep or not v:
            fail("invalid environment prefix")
    if env[2] != "LC_ALL=C":
        fail("invalid environment prefix")
    if inv[1:1+len(env)] != env:
        fail("invocation must begin with /usr/bin/env followed by exact recorded environment prefix")
    values = dict(item.split("=", 1) for item in env[1:])
    for key in ("TMPDIR", "HOME", "BLOOD_CAPTURE_BIR", "BLOOD_STD_STORE", "BLOOD_CC"):
        if not os.path.isabs(values[key]):
            fail("recorded environment mismatch")
    if os.path.realpath(values["HOME"]) != os.path.realpath(os.path.join(cdir, "home")):
        fail("recorded environment mismatch")
    if os.path.realpath(values["TMPDIR"]) != os.path.realpath(os.path.join(cdir, "home")):
        fail("recorded environment mismatch")
    bir_assign_path = values["BLOOD_CAPTURE_BIR"]
    if os.path.realpath(bir_assign_path) != bir_expected:
        fail("recorded environment mismatch")
    if values["PATH"] != os.path.dirname(values["BLOOD_CC"]) + ":/usr/bin:/bin":
        fail("recorded environment mismatch")
    if expected_store is not None:
        if os.path.realpath(values["BLOOD_STD_STORE"]) != os.path.realpath(expected_store):
            fail("recorded standard store does not match expected store")

    import re
    command = inv[1+len(env):]
    if len(command) < 3:
        fail("invocation command missing")
    package = command[2]
    if package == "package" or re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", package) is None:
        fail("invalid package name")
    if os.path.realpath(capture["source"]) != os.path.realpath(source_dir):
        fail("source directory mismatch")
    if not os.path.isabs(command[0]):
        fail("recorded paths must be absolute")
    if not os.path.isabs(capture["source"]):
        fail("recorded paths must be absolute")
    if not os.path.isabs(command[-1]):
        fail("recorded paths must be absolute")
    if "bir_assign_path" in locals() and not os.path.isabs(bir_assign_path):
        fail("recorded paths must be absolute")
    if sha256_file(compiler_path) != capture["compiler_sha256"]:
        fail("compiler digest mismatch")
    if sha256_file(os.path.join(source_dir, "package.blood")) != capture["package_sha256"]:
        fail("package digest mismatch")
    if sha256_file(os.path.join(source_dir, package + ".blood")) != capture["source_sha256"]:
        fail("source digest mismatch")
    if not bir_art.get("type_metadata"):
        fail("missing bir type metadata")
    if not wasm_art.get("type_metadata"):
        fail("missing wasm type metadata")
    opts = ["--dev", "--opt", "0"] if manifest["profile"] == "minimal" else ["--release"]
    if manifest["options"] != opts:
        fail("options mismatch")
    if manifest["target"] != "wasm32-unknown-unknown":
        fail("target mismatch")
    if manifest["compiler_revision"] != "73ee570cb60ec9e75c1a8ac42b35076f7a96a8bd":
        fail("compiler revision mismatch")
    if os.path.realpath(command[0]) != os.path.realpath(compiler_path):
        fail("compiler path mismatch")
    if not os.path.isabs(command[0]):
        fail("compiler token path must be absolute")
    if os.path.realpath(command[-1]) != wasm_expected:
        fail("wasm output path mismatch")
    if command[1:-1] != ["build", package, "--target", "wasm32-unknown-unknown", "--emit", "cdylib"] + opts + ["-o"]:
        fail("command mismatch")
    import subprocess
    find_res = subprocess.run(["/usr/bin/find", "-L", ".", "-path", "./.vialcheck", "-prune", "-o", "-type", "f", "-name", "*.blood", "!", "-path", "./package.blood", "!", "-path", "./" + package + ".blood", "-print", "-quit"], cwd=source_dir, capture_output=True, text=True)
    if find_res.returncode != 0:
        fail("unexpected Blood source")
    if find_res.stdout.strip():
        fail("unexpected Blood source")

    print("OK")

if __name__ == "__main__":
    main()
