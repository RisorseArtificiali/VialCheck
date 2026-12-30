#!/bin/sh
set -eu

# Resolve the repository from this script, independently of the caller's cwd.
script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
root=$(CDPATH= cd -- "$script_dir/../.." && pwd)
fixture="$root/tests/fixtures/migration/sequence"

d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT HUP INT TERM

# Build and compile every artifact used by the checks.
cargo build --locked --manifest-path "$root/runtimes/wasmtime/Cargo.toml" --target-dir "$d/wasmtime"
wasmtime_bin="$d/wasmtime/debug/wasm_check"
sh "$root/runtimes/endive/build.sh" "$d/endive" "$ENDIVE_JARS"
endive_bin="$d/endive/endive-trace"
wasm-tools parse "$fixture/indicator.wat" -o "$d/indicator.wasm"

# Keep the scenario input in the exact form consumed by the bridges.
jq -r '.steps[] | ["step", (.input[1] | tostring)] | join(" ")' "$fixture/scenario.json" > "$d/steps"
initial=$(jq -r '.initial_state.value' "$fixture/scenario.json")

mapped_init=$(jq -r '.init' "$fixture/mapping.json")
mapped_step=$(jq -r '.step' "$fixture/mapping.json")
mapped_state=$(jq -r '.state' "$fixture/mapping.json")

# Convert the three-column bridge output into the ordered state/effect model.
# A zero effect argument denotes no effect; a positive argument denotes the
# increment effect with that argument.
make_observed() {
    awk -F '\t' '
        BEGIN { OFS = "\t" }
        NF != 3 { invalid = 10; exit 10 }
        $1 !~ /^[0-9]+$/ || $2 !~ /^[0-9]+$/ || $3 !~ /^[0-9]+$/ { invalid = 11; exit 11 }
        $1 != NR - 1 { invalid = 12; exit 12 }
        {
            states = states (NR > 1 ? "," : "") $2
            if ($3 == 0) {
                effects = effects (NR > 1 ? "," : "") "[]"
            } else {
                effects = effects (NR > 1 ? "," : "") "[{\"operation\":\"increment-applied\",\"sequence\":0,\"arguments\":[" $3 "]}]"
            }
        }
        END {
            if (invalid) exit invalid
            if (NR == 0) exit 13
            print "{\"states\":[" states "],\"effects\":[" effects "]}"
        }
    ' "$1" > "$2"
}

# Compare all rows, including their positions, with the expected model.
compare_observed() {
    observed=$1
    expected=$2
    jq -e --slurpfile expected "$expected" '
        . as $actual |
        $expected[0] as $want |
        ($actual.states | length) == ($want.states | length) and
        ($actual.effects | length) == ($want.effects | length) and
        ($actual.states == $want.states) and
        ($actual.effects == $want.effects) and
        ([range(0; $actual.states | length) as $i |
          $actual.states[$i] == $want.states[$i]] | all) and
        ([range(0; $actual.effects | length) as $i |
          $actual.effects[$i] == $want.effects[$i]] | all)
    ' "$observed" >/dev/null
}

run_standard() {
    bin=$1
    out=$2
    "$bin" instance "$d/indicator.wasm" hk_init hk_step hk_state "$initial" < "$d/steps" > "$out"
}

run_mapped() {
    bin=$1
    out=$2
    "$bin" instance "$d/indicator.wasm" "$mapped_init" "$mapped_step" "$mapped_state" "$initial" < "$d/steps" > "$out"
}

run_adapter() {
    bin=$1
    out=$2
    bash "$root/tests/migration/project-adapter.sh" "$bin" "$d/indicator.wasm" "$initial" < "$d/steps" > "$out"
}

# Run all six paths; no engine or adapter path is optional.
run_standard "$wasmtime_bin" "$d/wasmtime-standard.out"
run_mapped "$wasmtime_bin" "$d/wasmtime-mapped.out"
run_adapter "$wasmtime_bin" "$d/wasmtime-adapter.out"
run_standard "$endive_bin" "$d/endive-standard.out"
run_mapped "$endive_bin" "$d/endive-mapped.out"
run_adapter "$endive_bin" "$d/endive-adapter.out"

for name in wasmtime-standard wasmtime-mapped wasmtime-adapter endive-standard endive-mapped endive-adapter; do
    make_observed "$d/$name.out" "$d/$name.observed.json"
    compare_observed "$d/$name.observed.json" "$fixture/expected.json"
done

# A disposable, altered expectation must fail in the comparison itself.
cp "$fixture/expected.json" "$d/expected-negative.json"
jq '.states[0] += 1' "$d/expected-negative.json" > "$d/expected-negative.tmp"
mv "$d/expected-negative.tmp" "$d/expected-negative.json"
if compare_observed "$d/wasmtime-standard.observed.json" "$d/expected-negative.json"; then
    echo 'negative control unexpectedly passed' >&2
    exit 1
else
    status=$?
    if [ "$status" -ne 1 ]; then
        echo 'negative control did not reach comparison' >&2
        exit 1
    fi
fi

printf '%s\n' 'PASS APPROVED SEQUENCE PARITY'
