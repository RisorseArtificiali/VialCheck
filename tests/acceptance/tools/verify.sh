#!/bin/bash
set -eu

if [ "$#" -ne 3 ]; then
  echo "usage: $0 STOCK_COMPILER INSTRUMENTED_COMPILER INSTRUMENTED_STD_STORE" >&2
  exit 2
fi

stock="$1"
instrumented="$2"
std_store="$3"

for p in "$stock" "$instrumented" "$std_store"; do
  case "$p" in
    /*) ;;
    *) echo "required path must be absolute: $p" >&2; exit 2 ;;
  esac
done

if [ ! -f "$stock" ]; then
  echo "required path does not exist: $stock" >&2
  exit 2
fi
if [ ! -f "$instrumented" ]; then
  echo "required path does not exist: $instrumented" >&2
  exit 2
fi
if [ ! -d "$std_store" ]; then
  echo "required path does not exist: $std_store" >&2
  exit 2
fi

if [ ! -x "$stock" ]; then
  echo "required path is not executable: $stock" >&2
  exit 2
fi
if [ ! -x "$instrumented" ]; then
  echo "required path is not executable: $instrumented" >&2
  exit 2
fi

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd -- "$script_dir/../../.." && pwd)"
cd "$root"

d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT

sh build.sh "$d/bin space"
cli="$d/bin space/vialcheck"
test -x "$cli"

printf '\000asm\001\000\000\000' > "$d/empty.wasm"
"$cli" validate wasm "$d/empty.wasm"

mkdir "$d/project"

python3 - "$cli" "$d/project" "$d" "$stock" "$instrumented" "$std_store" <<'PY_TEST'
import hashlib,json,os,pathlib,platform,resource,signal,subprocess,sys
cli,project,work,stock,instrumented,std_store=sys.argv[1:]
work=pathlib.Path(work)
stock_store=os.environ["BLOOD_STD_STORE"]

system=platform.system().lower()
machine=platform.machine().lower()
if system=='linux' and machine in ('x86_64','amd64'):
    target='linux-x86_64'
elif system=='darwin' and machine in ('arm64','aarch64'):
    target='macos-arm64'
else:
    raise SystemExit(f'unsupported host platform: {system}/{machine}')

def pin(binary,style):
    return {'schema_version':1,'tool':'blood','version':subprocess.check_output([binary,'--version'],text=True).strip(),'target':target,'capabilities':['wasm'],'strategy':style,'store_digest':subprocess.check_output([cli,'toolchain','fingerprint',stock_store if style=='stock' else std_store],text=True).strip(),'digest':hashlib.sha256(pathlib.Path(binary).read_bytes()).hexdigest()}

before=pin(stock,'stock')
proposed=pin(instrumented,'instrumented')
if before['digest']==proposed['digest']:
    raise SystemExit('actual compilers unexpectedly identical')

a,b=work/'before.json',work/'after.json'
a.write_text(json.dumps(before)); b.write_text(json.dumps(proposed))

import subprocess, resource, signal, json
from pathlib import Path

def cap_size():
    resource.setrlimit(resource.RLIMIT_FSIZE, (1, 1))
    signal.signal(signal.SIGXFSZ, signal.SIG_IGN)

subprocess.check_output([cli, 'toolchain', 'install', str(a), str(stock), str(stock_store), str(project)])
subprocess.check_output([cli, 'toolchain', 'update', str(b), str(instrumented), str(std_store), str(project)])
subprocess.check_output([cli, 'toolchain', 'install', str(a), str(stock), str(stock_store), str(project)])

before_bytes = (Path(project) / '.vialcheck' / 'active.json').read_bytes()
before_doc = json.loads(subprocess.check_output([cli, 'doctor', project]))
before_list = json.loads(subprocess.check_output([cli, 'toolchain', 'list', project]))
if before_doc != before or before_list != before:
    raise SystemExit('before mismatch')

try:
    subprocess.check_output([cli, 'toolchain', 'update', str(b), str(instrumented), str(std_store), str(project)], preexec_fn=cap_size)
    raise SystemExit('expected fault')
except subprocess.CalledProcessError as e:
    if e.returncode != 8:
        raise SystemExit('expected exit 8')

if (Path(project) / '.vialcheck' / 'active.json').read_bytes() != before_bytes:
    raise SystemExit('active.json changed')
doc = json.loads(subprocess.check_output([cli, 'doctor', project]))
if doc != before:
    raise SystemExit('doctor mismatch after fault')

subprocess.check_output([cli, 'toolchain', 'update', str(b), str(instrumented), str(std_store), str(project)])
doc = json.loads(subprocess.check_output([cli, 'doctor', project]))
if doc != proposed:
    raise SystemExit('doctor mismatch after retry')

print('PASS atomic complete bundle update')

active_check=[cli,'doctor',project]
if hashlib.sha256(pathlib.Path(stock).read_bytes()).hexdigest()!=before['digest']:
    raise SystemExit('system stock bytes changed')

# negative checks: bad digest and wrong target must preserve prior lock
bad=dict(proposed); bad['digest']='0'*64
bad_path=work/'bad.json'; bad_path.write_text(json.dumps(bad))
r=subprocess.run([cli,'toolchain','update',bad_path,instrumented,std_store,project],capture_output=True)
if not r.returncode:
    raise SystemExit('bad digest update unexpectedly succeeded')
if json.loads(subprocess.check_output(active_check))['digest']!=proposed['digest']:
    raise SystemExit('bad digest update changed active toolchain')

wrong=dict(proposed); wrong['target']='linux-arm64' if target=='linux-x86_64' else 'linux-x86_64'
wrong_path=work/'wrong.json'; wrong_path.write_text(json.dumps(wrong))
r=subprocess.run([cli,'toolchain','update',wrong_path,instrumented,std_store,project],capture_output=True)
if not r.returncode:
    raise SystemExit('wrong target update unexpectedly succeeded')
if json.loads(subprocess.check_output(active_check))['digest']!=proposed['digest']:
    raise SystemExit('wrong target update changed active toolchain')

print('PASS normal build and interrupted toolchain update')
PY_TEST

bash tools/blood/qualify.sh "$stock" "$instrumented" "$std_store"

echo "PASS public toolchain acceptance"
