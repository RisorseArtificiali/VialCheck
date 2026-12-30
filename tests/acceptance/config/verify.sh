#!/bin/bash
set -euo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$root"
d="$(mktemp -d)"
trap 'rm -rf "$d"' EXIT
mkdir -p "$d/plain" "$d/mixed" "$d/new" "$d/empty" "$d/blood-only" "$d/no-toml" "$d/toml-blood" "$d/existing-release"
sh build.sh "$d"
printf '\000asm\001\000\000\000' > "$d/valid.wasm"
printf 'not-wasm' > "$d/invalid.wasm"

python3 - "$d" <<'PY_TEST'
import json, pathlib, subprocess, sys

d = pathlib.Path(sys.argv[1])
bin = d / 'vialcheck'

def run(*args, cwd=None):
    return subprocess.run([str(bin), *args], cwd=cwd, capture_output=True, text=True, timeout=30)

def check(cond, msg):
    if not cond:
        raise AssertionError(msg)

# validate wasm: valid and invalid
r = run('validate', 'wasm', str(d / 'valid.wasm'))
check(r.returncode == 0, f'valid wasm exit {r.returncode}: {r.stderr}')
out = json.loads(r.stdout)
check(out.get('verdict') == 'valid' and out.get('bir_available') is False, out)

r = run('validate', 'wasm', str(d / 'invalid.wasm'))
check(r.returncode != 0, f'invalid wasm unexpectedly succeeded: {r.stdout}')
out = json.loads(r.stdout)
check(out.get('verdict') == 'invalid', out)

# plain project: default and verify
(d / 'plain' / 'vialcheck.toml').write_text('profile = "ci"\n')
(d / 'plain' / 'alt.toml').write_text('profile = "quick"\n')

r = run(cwd=d / 'plain')
check(r.returncode == 0, f'default exit {r.returncode}: {r.stderr}')
default = json.loads(r.stdout)
check(default['command'] == 'verify' and default['profile'] == 'ci', default)

r = run('verify', cwd=d / 'plain')
check(r.returncode == 0, f'verify exit {r.returncode}: {r.stderr}')
check(r.stdout == run(cwd=d / 'plain').stdout, 'default and verify outputs differ')

# config show --release vs --profile release
r = run('config', 'show', '--release', cwd=d / 'plain')
check(r.returncode == 0, f'config show --release exit {r.returncode}: {r.stderr}')
release_a = json.loads(r.stdout)
check(release_a['profile'] == 'release' and release_a['profile_origin'] == 'cli', release_a)

r = run('config', 'show', '--profile', 'release', cwd=d / 'plain')
check(r.returncode == 0, f'config show --profile release exit {r.returncode}: {r.stderr}')
release_b = json.loads(r.stdout)
check(release_b == release_a, '--release and --profile release differ')

# config show --config alt.toml
r = run('config', 'show', '--config', 'alt.toml', cwd=d / 'plain')
check(r.returncode == 0, f'config show --config exit {r.returncode}: {r.stderr}')
alternate = json.loads(r.stdout)
check(alternate['profile'] == 'quick', alternate)
check(str(alternate['config_origin']).endswith('alt.toml'), alternate)

# config show --profile absent-custom with undeclared custom profile -> exit 2
# plain/vialcheck.toml declares only ci; quick is a built-in and is always valid
r = run('config', 'show', '--profile', 'absent-custom', cwd=d / 'plain')
check(r.returncode == 2, f'undeclared custom profile exit {r.returncode}: {r.stdout} {r.stderr}')

# quick is a built-in and is always valid
r = run('config', 'show', '--profile', 'quick', cwd=d / 'plain')
check(r.returncode == 0, f'built-in quick profile exit {r.returncode}: {r.stdout} {r.stderr}')
quick = json.loads(r.stdout)
check(quick['profile'] == 'quick', quick)

# ambiguous project: mixed has package.blood and Cargo.toml
(d / 'mixed' / 'package.blood').touch()
(d / 'mixed' / 'Cargo.toml').touch()
r = run('config', 'show', '--project', str(d / 'mixed'))
check(r.returncode != 0, 'ambiguous project unexpectedly succeeded')
check('ambiguous' in (r.stdout + r.stderr).lower(), r.stdout + r.stderr)

# conflicting repeated flags exit 2
r = run('--release', '--profile', 'ci', cwd=d / 'plain')
check(r.returncode == 2, f'conflicting flags exit {r.returncode}: {r.stdout} {r.stderr}')
check('conflict' in (r.stdout + r.stderr).lower(), r.stdout + r.stderr)

# missing root exit 2
r = run('config', 'show', '--project', str(d / 'does-not-exist'))
check(r.returncode == 2, f'missing root exit {r.returncode}: {r.stdout} {r.stderr}')

# empty explicit frontend: write 'frontend = ""' to the project's vialcheck.toml
(d / 'empty' / 'vialcheck.toml').write_text('profile = "ci"\nfrontend = ""\n')
r = run('config', 'show', '--project', str(d / 'empty'))
check(r.returncode == 2, f'empty frontend exit {r.returncode}: {r.stdout} {r.stderr}')
check('frontend' in (r.stdout + r.stderr).lower(), r.stdout + r.stderr)

# verify uses no file writes
(d / 'plain' / 'vialcheck.toml').write_text('profile = "ci"\n')
before = {p: p.read_bytes() for p in (d / 'plain').rglob('*') if p.is_file()}
r = run('verify', cwd=d / 'plain')
check(r.returncode == 0, f'verify exit {r.returncode}: {r.stderr}')
after = {p: p.read_bytes() for p in (d / 'plain').rglob('*') if p.is_file()}
check(before == after, 'verify wrote files')

# empty project standard development/default outcome
(d / 'empty' / 'vialcheck.toml').unlink()
r = run(cwd=d / 'empty')
check(r.returncode == 0, f'empty project default exit {r.returncode}: {r.stderr}')
out = json.loads(r.stdout)
check(out.get('command') == 'verify', out)
check(out.get('profile') == 'development', out)
check(out.get('profile_origin') == 'default', out)

# frontends omitted with package.blood only -> blood with origin discovery and config_origin default
(d / 'blood-only' / 'package.blood').touch()
r = run(cwd=d / 'blood-only')
check(r.returncode == 0, f'blood-only exit {r.returncode}: {r.stderr}')
out = json.loads(r.stdout)
check(out.get('frontend') == 'blood', out)
check(out.get('frontend_origin') == 'discovery', out)
check(out.get('config_origin') == 'default', out)

# frontends omitted with no TOML -> blood with origin discovery and config_origin default
(d / 'no-toml' / 'package.blood').touch()
r = run(cwd=d / 'no-toml')
check(r.returncode == 0, f'no-toml exit {r.returncode}: {r.stderr}')
out = json.loads(r.stdout)
check(out.get('frontend') == 'blood', out)
check(out.get('frontend_origin') == 'discovery', out)
check(out.get('config_origin') == 'default', out)

# same project with TOML frontend blood -> origin config
(d / 'toml-blood' / 'package.blood').touch()
(d / 'toml-blood' / 'vialcheck.toml').write_text('frontend = "blood"\n')
r = run(cwd=d / 'toml-blood')
check(r.returncode == 0, f'toml-blood exit {r.returncode}: {r.stderr}')
out = json.loads(r.stdout)
check(out.get('frontend') == 'blood', out)
check(out.get('frontend_origin') == 'config', out)

# init --preview on existing project with release returns release and preserves file
(d / 'existing-release' / 'vialcheck.toml').write_text('profile = "release"\n')
before = (d / 'existing-release' / 'vialcheck.toml').read_bytes()
r = run('init', '--project', str(d / 'existing-release'), '--preview')
check(r.returncode == 0, f'init --preview exit {r.returncode}: {r.stderr}')
check('release' in r.stdout, r.stdout)
check((d / 'existing-release' / 'vialcheck.toml').read_bytes() == before, 'init --preview modified file')

# init --preview on new project
(d / 'new').mkdir(exist_ok=True)
r = run('init', '--project', str(d / 'new'), '--preview')
check(r.returncode == 0, f'init --preview new exit {r.returncode}: {r.stderr}')
check(not (d / 'new' / 'vialcheck.toml').exists(), 'init --preview created file')

# init --yes creates file
r = run('init', '--project', str(d / 'new'), '--yes')
check(r.returncode == 0, f'init --yes exit {r.returncode}: {r.stderr}')
check((d / 'new' / 'vialcheck.toml').exists() and (d / 'new' / 'vialcheck.toml').stat().st_size > 0, 'init --yes did not create file')

# init --yes preserves existing content
(d / 'new' / 'vialcheck.toml').write_text((d / 'new' / 'vialcheck.toml').read_text() + '\n# Local choice\n')
expected = (d / 'new' / 'vialcheck.toml').read_bytes()
r = run('init', '--project', str(d / 'new'), '--yes')
check(r.returncode == 0, f'init --yes existing exit {r.returncode}: {r.stderr}')
check((d / 'new' / 'vialcheck.toml').read_bytes() == expected, 'init --yes overwrote existing file')


PY_TEST

cd "$d"
mkdir -- ' project' '-project' damaged unreadable
for path in ' project' '-project'; do
    "$d/vialcheck" init --project "$path" --yes
    test "$(cat -- "$path/vialcheck.toml")" = 'profile = "development"'
    if find "./$path" -name '.vialcheck-init.*' | grep -q .; then exit 31; fi
done
printf '\377\376' > damaged/vialcheck.toml
cp damaged/vialcheck.toml damaged/expected
"$d/vialcheck" init --project damaged --yes
cmp damaged/expected damaged/vialcheck.toml
printf 'profile = "release"\n' > unreadable/vialcheck.toml
chmod 200 unreadable/vialcheck.toml
"$d/vialcheck" init --project unreadable --yes
chmod 600 unreadable/vialcheck.toml
grep -Fx 'profile = "release"' unreadable/vialcheck.toml

mkdir "$d/inaccessible" "$d/dangling" "$d/loop" "$d/unconfigured"
printf 'profile = "release"\n' > "$d/inaccessible/vialcheck.toml"
chmod 600 "$d/inaccessible"
ln -s missing "$d/dangling/vialcheck.toml"
ln -s vialcheck.toml "$d/loop/vialcheck.toml"
for dir in dangling loop inaccessible; do
    if "$d/vialcheck" config show --project "$d/$dir" > "$d/$dir.out"; then
        cat "$d/$dir.out"
        exit 31
    else
        test "$?" -eq 2
    fi
    grep -i config "$d/$dir.out"
done
"$d/vialcheck" config show --project "$d/unconfigured" | grep -F '"config_origin":"default"'

chmod 700 "$d/inaccessible"
python3 - "$d/vialcheck" "$d" <<'PY_CASE'
import os,pathlib,subprocess,sys
binary,root=map(os.fsencode,sys.argv[1:])
root=os.path.join(root,b"lexical-paths")
os.mkdir(root)
def check(name,cwd):
    result=subprocess.run([binary,b'init',b'--project',name,b'--yes'],cwd=cwd,capture_output=True,timeout=10)
    path=os.path.join(cwd,name,b'vialcheck.toml')
    if result.returncode!=0 or not os.path.isfile(path):
        raise SystemExit((name,result))
    with open(path,'rb') as file:
        if file.read()!=b'profile = "development"\n':
            raise SystemExit(path)
for name in [b' leading',b'-project']:
    os.mkdir(os.path.join(root,name))
    check(name,root)
alias_target=os.path.join(root,b'target-\xff')
os.mkdir(alias_target)
os.symlink(b'target-\xff',os.path.join(root,b' link'))
check(b' link',root)
os.mkdir(os.path.join(alias_target,b'child'))
check(b'child',alias_target)
print('PASS lexical init path aliases')
PY_CASE
echo 'PASS CONFIG ACCEPTANCE'
