#!/bin/bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"

: "${CAPTURE_COMPILER:?CAPTURE_COMPILER required}"
: "${CAPTURE_CLANG:?CAPTURE_CLANG required}"
: "${CAPTURE_STD_STORE:?CAPTURE_STD_STORE required}"
: "${CAPTURE_COMPILER_SHA256:?CAPTURE_COMPILER_SHA256 required}"
: "${ENDIVE_JARS:?ENDIVE_JARS required}"
: "${WASMTIME:?WASMTIME required}"

for f in "$CAPTURE_COMPILER" "$CAPTURE_CLANG" "$WASMTIME"; do
  [ -x "$f" ] || { echo "not executable: $f" >&2; exit 1; }
done
[ -d "$CAPTURE_STD_STORE" ] || { echo "bad CAPTURE_STD_STORE" >&2; exit 1; }
[ -d "$ENDIVE_JARS" ] || { echo "bad ENDIVE_JARS" >&2; exit 1; }

actual_sha=$(shasum -a 256 "$CAPTURE_COMPILER" | cut -d' ' -f1)
[ "$actual_sha" = "$CAPTURE_COMPILER_SHA256" ] || { echo "compiler sha mismatch: $actual_sha" >&2; exit 1; }

d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT

mkdir -p "$d/classes" "$d/install"
(cd frontends/blood && blood --all-errors build --dev capture_cli.main -o "$d/exporter")
for profile in minimal production; do
  source="$ROOT/frontends/blood/examples/budget"
  dest="$d/budget-$profile"
  "$d/exporter" "$CAPTURE_COMPILER" "$CAPTURE_CLANG" "$CAPTURE_STD_STORE" "$source" budget "$profile" "$dest" "$CAPTURE_COMPILER_SHA256" '(u32,u32) to u64'
  python3 frontends/blood/validate_capture.py "$dest" "$CAPTURE_COMPILER" "$source" "$profile"
  source="$ROOT/tests/fixtures/runtime/effect-replay"
  dest="$d/pair-$profile"
  "$d/exporter" "$CAPTURE_COMPILER" "$CAPTURE_CLANG" "$CAPTURE_STD_STORE" "$source" budget "$profile" "$dest" "$CAPTURE_COMPILER_SHA256" '(u32,u32) to u64' ReplayTape.delivery
  python3 frontends/blood/validate_capture.py "$dest" "$CAPTURE_COMPILER" "$source" "$profile"
done

echo 'PASS public captures'

unset PYTHONOPTIMIZE
sh runtimes/endive/build.sh "$d/endive" "$ENDIVE_JARS"
sh src/comparison/effects/replay/build.sh "$d/install"
"$d/install/vialcheck-record-effects" > "$d/recording.json"
python3 - "$d" <<'PY_EVENTS'
import json,pathlib,sys
d=pathlib.Path(sys.argv[1])
r=json.loads((d/'recording.json').read_text())
by_id={q['request_id']:q for q in r['requests']}
events=[{'kind':'request','request':q} for q in r['requests']]
events += [{'kind':'delivery','request':by_id[delivery['request_id']]} for delivery in r['deliveries']]
(d/'events.json').write_text(json.dumps({'version':1,'case_id':r['case_id'],'events':events}))
PY_EVENTS
python3 src/comparison/replay/external-reference.py "$d/recording.json" > "$d/reference.json"
for profile in minimal production; do
    pair="$d/pair-$profile"
    python3 src/comparison/replay/replay-paths.py         "$d/recording.json" "$d/events.json" "$pair" "$d/install/vialcheck-replay-effects"         "$CAPTURE_COMPILER" "$WASMTIME" "$d/endive/endive-call" "$d/$profile"
    python3 - "$d/$profile/report.json" "$d/reference.json" "$profile" <<'PY_CHECK'
import json,pathlib,sys
record=json.loads(pathlib.Path(sys.argv[1]).read_text())
reference=json.loads(pathlib.Path(sys.argv[2]).read_text())
assert record['status']=='pass', record
assert {row['runtime'] for row in record['paths']}=={'bir','wasmtime','endive'}
for row in record['paths']:
    assert row['live_calls']==0, row
    observations=row['observations']
    assert [o['state'] for o in observations]==[o['state']['value'] for o in reference['observations']]==[1010,1010], row
    assert [o['delivery_code'] for o in observations]==[o['delivery_code'] for o in reference['observations']], row
    assert [o['request_id'] for o in observations]==['req-b','req-a'],row
    assert observations[1]['error']=='reply_underflow', row
    print(sys.argv[3],row['runtime'],[o['state'] for o in observations],[o['request_id'] for o in observations],observations[1]['error'])
PY_CHECK
done
echo 'PASS migrated effects recorder, independent replay cursors and external reference'

export MARKER="$d/native-called"
cat > "$d/native-marker" <<'NATIVE'
#!/bin/sh
touch "$MARKER"
exit 19
NATIVE
chmod +x "$d/native-marker"
python3 - "$d/events.json" "$d" <<'PY_CASE'
import copy,json,pathlib,sys
source=json.loads(pathlib.Path(sys.argv[1]).read_text())
d=pathlib.Path(sys.argv[2])
for test in ('argument','order','missing'):
    doc=copy.deepcopy(source)
    if test=='argument':
        doc['events'][1]['request']['args'][1]+=1
    elif test=='order':
        doc['events'][:2]=doc['events'][1::-1]
    else:
        doc['events'].pop(3)
    (d/(test+'.json')).write_text(json.dumps(doc))
PY_CASE
for profile in minimal production; do
    pair="$d/pair-$profile"
    for pair_of_args in 'argument 1' 'order 0' 'missing 3'; do
        set -- $pair_of_args
        case_name="$1"
        expected_index="$2"
        if python3 src/comparison/replay/replay-paths.py             "$d/recording.json" "$d/$case_name.json" "$pair" "$d/native-marker"             "$CAPTURE_COMPILER" "$WASMTIME" "$d/endive/endive-call" "$d/rejected"; then rc=0; else rc=$?; fi
        test "$rc" = 1
        test ! -e "$MARKER"
        python3 - "$d/rejected" "$expected_index" "$case_name" "$profile" <<'PY_NEG'
import json,pathlib,sys
path=pathlib.Path(sys.argv[1])
expected=int(sys.argv[2])
r=json.loads((path/'report.json').read_text())
assert r['status']=='mismatch',r
assert {row['runtime'] for row in r['paths']}=={'bir','wasmtime','endive'}
for row in r['paths']:
    assert row['first_known_event']==expected and not row['observations'] and row['live_calls']==0,row
    cursor=json.loads((path/row['runtime']/'cursor.json').read_text())
    assert cursor['released']==[],cursor
print('rejected',sys.argv[4],sys.argv[3],'at',expected,'with zero replies')
PY_NEG
    done
done
if "$d/install/vialcheck-replay-effects" \
    "$d/recording.json" "$d/missing.json" > "$d/native-missing.json"; then
  echo 'native replay accepted a missing reply' >&2
  exit 1
else
  test "$?" -eq 1
fi
jq -e '.released == [] and .diagnostic.event_index == 3 and .status == "mismatch"' \
  "$d/native-missing.json" >/dev/null

echo 'PASS replay rejection before reply release'

cargo build --locked --manifest-path src/comparison/equivalence/Cargo.toml --target-dir "$d/comparator"
python3 src/comparison/equivalence/verify.py "$d/comparator/debug/vialcheck-equivalence"

for profile in minimal production; do
  budget_actual="$("$CAPTURE_COMPILER" --vialcheck-bir "$d/budget-$profile/consume.bir" consume 10 3)"
  [ "$budget_actual" = "4294967303" ] || { echo "budget mismatch ($profile): $budget_actual" >&2; exit 1; }

  wasmtime_actual="$("$WASMTIME" run --invoke consume "$d/budget-$profile/consume.wasm" 10 3)"
  [ "$wasmtime_actual" = "4294967303" ] || { echo "wasmtime mismatch ($profile): $wasmtime_actual" >&2; exit 1; }

  endive_actual="$("$d/endive/endive-call" "$d/budget-$profile/consume.wasm" consume 10 3)"
  [ "$endive_actual" = "4294967303" ] || { echo "endive mismatch ($profile): $endive_actual" >&2; exit 1; }

  python3 src/comparison/replay/compare-replay.py "$d/reference.json" "$d/$profile/report.json" "$d/comparator/debug/vialcheck-equivalence" "$d/comparison-$profile"

  jq '(.paths[] | select(.runtime == "endive") | .observations[0].result) += 1' \
    "$d/$profile/report.json" > "$d/changed-$profile.json"
  if python3 src/comparison/replay/compare-replay.py "$d/reference.json" \
      "$d/changed-$profile.json" "$d/comparator/debug/vialcheck-equivalence" \
      "$d/changed-comparison-$profile"; then
    echo "$profile: changed runtime result passed comparison" >&2
    exit 1
  else
    test "$?" -eq 1
  fi
  jq -e '.results.endive.stdout.first_fail_path == "/result/value"' \
    "$d/changed-comparison-$profile/summary.json" >/dev/null

  jq 'del(.paths[] | select(.runtime == "endive") | .observations[0].error)' \
    "$d/$profile/report.json" > "$d/missing-outcome-$profile.json"
  if python3 src/comparison/replay/compare-replay.py "$d/reference.json" \
      "$d/missing-outcome-$profile.json" "$d/comparator/debug/vialcheck-equivalence" \
      "$d/missing-outcome-comparison-$profile"; then
    echo "$profile: missing outcome field passed comparison" >&2
    exit 1
  else
    test "$?" -eq 2
  fi

  sh tests/acceptance/runtime/coverage-controls.sh "$ROOT" "$d/pair-$profile/consume.wasm" "$d/$profile/report.json" "$d/coverage-$profile"
done

cargo build --locked --manifest-path runtimes/wasmtime/Cargo.toml --target-dir "$d/wasmtime-bridge"
runner="$d/wasmtime-bridge/debug/wasm_check"
wasm-tools parse tests/fixtures/runtime/stateful/instance.wat -o "$d/instance.wasm"
wasm-tools parse tests/fixtures/runtime/stateful/explicit.wat -o "$d/explicit.wasm"
printf 'step 2\nstep 3\nrestart 5\nstep 1\n' > "$d/commands"
printf 'step 3\nstep 2\nrestart 5\nstep 1\n' > "$d/moved"
for mode in instance explicit; do
    step=hk_step
    if test "$mode" = explicit; then step=hk_step_explicit; fi
    "$runner" "$mode" "$d/$mode.wasm" hk_init "$step" hk_state 10 < "$d/commands" > "$d/wasmtime"
    "$d/endive/endive-trace" "$mode" "$d/$mode.wasm" hk_init "$step" hk_state 10 < "$d/commands" > "$d/endive-trace.tsv"
    cmp "$d/wasmtime" "$d/endive-trace.tsv"
    python3 - "$d/wasmtime" <<'PY_GOLDEN'
import pathlib,sys
rows=[tuple(map(int,line.split("\t"))) for line in pathlib.Path(sys.argv[1]).read_text().splitlines()]
assert [x[1] for x in rows]==[12,15,5,6], rows
assert [x[2] for x in rows]==[2,3,0,1], rows
print(rows)
PY_GOLDEN
    "$runner" "$mode" "$d/$mode.wasm" hk_init "$step" hk_state 10 < "$d/moved" > "$d/reordered"
    if cmp -s "$d/wasmtime" "$d/reordered"; then exit 31; fi
    test "$(tail -n1 "$d/wasmtime")" = "$(tail -n1 "$d/reordered")"
done
echo 'PASS Wasmtime and Endive stateful bridge traces and reordered-step control'

if [ -c /dev/full ]; then
  for bridge in "$runner" "$d/endive/endive-trace"; do
    if printf 'step 1\n' | "$bridge" explicit "$d/explicit.wasm" hk_init hk_step_explicit hk_state 10 \
        > /dev/full 2> "$d/write-error"; then
      echo 'trace bridge reported success after a failed write' >&2
      exit 1
    fi
    grep -i 'failed to write trace' "$d/write-error" >/dev/null
  done
fi

for bridge in "$runner" "$d/endive/endive-trace"; do
  if "$bridge" explicit "$d/explicit.wasm" hk_init hk_step_explicit hk_state +10 > "$d/trace-error-row" 2> "$d/trace-error"; then
    echo 'trace bridge accepted an explicit sign' >&2
    exit 1
  fi
  test ! -s "$d/trace-error-row"
  if printf 'step +1\n' | "$bridge" explicit "$d/explicit.wasm" hk_init hk_step_explicit hk_state 10 \
      > "$d/trace-error-row" 2> "$d/trace-error"; then
    echo 'trace bridge accepted an explicit step sign' >&2
    exit 1
  fi
  test ! -s "$d/trace-error-row"
  if printf 'step 1\000\n' | "$bridge" explicit "$d/explicit.wasm" hk_init hk_step_explicit hk_state 10 \
      > "$d/trace-error-row" 2> "$d/trace-error"; then
    echo 'trace bridge accepted a NUL in a step command' >&2
    exit 1
  fi
  test ! -s "$d/trace-error-row"
done
echo 'PASS exact unsigned trace grammar'

echo 'PASS runtime integration'
