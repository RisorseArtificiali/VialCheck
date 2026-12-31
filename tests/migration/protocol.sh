#!/bin/sh
set -eu

# Resolve the repository root from this script, not from the caller's cwd.
script_dir=$(CDPATH= cd "$(dirname "$0")" && pwd)
root=$(CDPATH= cd "$script_dir/../.." && pwd)
fixture="$root/tests/fixtures/migration/protocol"

d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT HUP INT TERM
mkdir "$d/source" "$d/captures" "$d/lean"

# Put all Blood modules in one namespace for the capture exporter.
cat "$fixture/outbox.blood" > "$d/source/budget.blood"
tail -n +2 "$fixture/protocol.blood" >> "$d/source/budget.blood"
tail -n +2 "$fixture/replay_export.blood" >> "$d/source/budget.blood"
cp "$fixture/package.blood" "$d/source/package.blood"

(
    cd "$root/frontends/blood"
    blood --all-errors build --dev capture_cli.main -o "$d/exporter"
)

for profile in minimal production; do
    "$d/exporter" \
        "$CAPTURE_COMPILER" \
        "$CAPTURE_CLANG" \
        "$CAPTURE_STD_STORE" \
        "$d/source" \
        budget \
        "$profile" \
        "$d/captures/$profile" \
        "$CAPTURE_COMPILER_SHA256" \
        '(u32,u32) to u64'
    python3 "$root/frontends/blood/validate_capture.py" \
        "$d/captures/$profile" \
        "$CAPTURE_COMPILER" \
        "$d/source" \
        "$profile"
done

# Build the Endive runner only once; both profiles use the same runtime.
sh "$root/runtimes/endive/build.sh" "$d/endive" "$ENDIVE_JARS"

cp "$REFERENCE_LEAN" "$d/lean/Reference.lean"
cp "$fixture/Replay.lean" "$d/lean/Replay.lean"
(
    cd "$d/lean"
    LEAN_PATH="$d/lean"
    export LEAN_PATH
    "$LEAN_BIR" -o Reference.olean Reference.lean
    "$LEAN_BIR" --run Replay.lean trace > trace.tsv
    "$LEAN_BIR" --run Replay.lean overspend > overspend.tsv
)

mkdir "$d/observations"
for profile in minimal production; do
    ev="$d/observations/$profile"
    mkdir "$ev"
    cp "$d/lean/trace.tsv" "$d/lean/overspend.tsv" "$ev/"

    for n in 0 1 2 3 4 5 6 7 8 10 11 12 13 14 15; do
        "$CAPTURE_COMPILER" --vialcheck-bir \
            "$d/captures/$profile/consume.bir" consume 10 "$n" > "$ev/bir-$n"
        "$WASMTIME" run --invoke consume \
            "$d/captures/$profile/consume.wasm" 10 "$n" > "$ev/wasmtime-$n"
        "$d/endive/endive-call" \
            "$d/captures/$profile/consume.wasm" consume 10 "$n" > "$ev/endive-$n"
    done

    python3 "$fixture/compare.py" "$ev"
done

# A disposable, real observation set must reject a deliberately wrong value.
control="$d/control"
mkdir "$control"
cp "$d/observations/minimal"/* "$control/"
printf '%s\n' 'wrong value' > "$control/bir-0"
if python3 "$fixture/compare.py" "$control"; then
    echo 'protocol parity control unexpectedly passed' >&2
    exit 1
fi

echo 'PASS APPROVED PROTOCOL PARITY'
