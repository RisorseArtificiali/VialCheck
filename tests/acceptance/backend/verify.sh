#!/usr/bin/env bash
set -euo pipefail

# Resolve repo root three levels above this file (tests/acceptance/backend/verify.sh)
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$repo_root"

d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT

cp src/verification/wasm.blood "$d/"
printf '%s\n' 'Package { name: "test_backend", entry: "test_backend.main", ffi: Ffi {} }' > "$d/package.blood"
cat > "$d/test_backend.blood" <<'BLOOD'
namespace test_backend;
pub fn main() -> u8 {
    provide { std.sys.SystemFs, std.sys.SystemProcess, std.sys.SystemEnv, std.os.Libc } {
        let args = std.os.args();
        let outcome = vialcheck_wasm_backend.run(args[0].clone(), args[1].clone());
        let _ = try { std.os.print(outcome.status)? } catch { std.os.Errno { .. } => () };
        return 0u8;
    }
}
BLOOD
(cd "$d" && blood --all-errors build --dev test_backend.main -o "$d/probe")

python3 - "$d" <<'PY_TEST'
import json
from pathlib import Path
import subprocess
import sys
d=Path(sys.argv[1])
request={'kind':'request','version':1,'artifact':{'path':'reference.wasm','sha256':'a'*64},
         'specification':{'path':'Reference.lean','sha256':'b'*64},'assumptions':[{'name':'one'}],
         'property':{'id':'case'}}
inp=d/'input.json'
inp.write_text(json.dumps(request))
for label, expectation, actual_status, digest in (
        ('accepted', 'checked','checked','a'*64),
        ('rejected', 'rejected','rejected','a'*64),
        ('wrong identity', 'error','checked','c'*64)):
    output={'kind':'result','version':1,'artifact':{'sha256':digest},
            'specification':{'sha256':'b'*64},'assumptions':[{'name':'one'}],
            'backend':{'id':'fixture','version':'1'},'property':{'id':'case'},
            'status':actual_status}
    executable=d/label
    executable.write_text('#!/bin/sh\ncat <<\'EOF\'\n'+json.dumps(output)+'\nEOF\n')
    executable.chmod(0o755)
    child=subprocess.run([str(d/'probe'),str(executable),str(inp)],text=True,capture_output=True,check=True)
    assert child.stdout.strip()==expectation, (label,child.stdout,child.stderr)
    print(label,expectation)

# missing_tool control: absent executable must fail the probe
missing=d/'absent-backend'
child=subprocess.run([str(d/'probe'),str(missing),str(inp)],text=True,capture_output=True)
assert child.returncode == 0 and child.stdout.strip() == 'missing_tool', ('missing_tool', child.returncode, child.stdout, child.stderr)
print('missing_tool', 'missing_tool')

print('PRODUCT BACKEND EXCHANGE VERIFIED')
PY_TEST

# External Talos gate: only when all three prerequisites are set
talos_root="${VIALCHECK_TALOS_ROOT:-}"
talos_verifier="${VIALCHECK_TALOS_VERIFIER:-}"
real_request="${BACKEND_REAL_REQUEST:-}"
set_count=0
[ -n "$real_request" ] && set_count=$((set_count+1))
[ -n "$talos_root" ] && set_count=$((set_count+1))
[ -n "$talos_verifier" ] && set_count=$((set_count+1))

if [ "$set_count" -eq 0 ]; then
    echo "SKIP: external Talos gate not configured (BACKEND_REAL_REQUEST, VIALCHECK_TALOS_ROOT, VIALCHECK_TALOS_VERIFIER unset)"
elif [ "$set_count" -ne 3 ]; then
    echo "FAIL: external Talos gate requires all three of BACKEND_REAL_REQUEST, VIALCHECK_TALOS_ROOT, VIALCHECK_TALOS_VERIFIER" >&2
    exit 1
else
    if [ ! -f "$real_request" ]; then
        echo "FAIL: BACKEND_REAL_REQUEST does not exist: $real_request" >&2
        exit 1
    fi
    if [ ! -f "$talos_verifier" ]; then
        echo "FAIL: VIALCHECK_TALOS_VERIFIER is not a regular file: $talos_verifier" >&2
        exit 1
    fi
    if [ ! -d "$talos_root" ]; then
        echo "FAIL: VIALCHECK_TALOS_ROOT is not a directory: $talos_root" >&2
        exit 1
    fi
    replay="$repo_root/tools/talos/replay.sh"
    if [ ! -f "$replay" ]; then
        echo "FAIL: replay script not found: $replay" >&2
        exit 1
    fi
    # Use the probe to invoke the product adapter with the real request; assert checked
    out="$("$d/probe" "$replay" "$real_request")"
    if [ "$out" != "checked" ]; then
        echo "FAIL: external Talos gate expected 'checked', got: $out" >&2
        exit 1
    fi
    echo "external Talos gate: checked"
fi
