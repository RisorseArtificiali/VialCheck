#!/usr/bin/env bash
# Public acceptance entry point for issue #27 (E9 advanced constructs and
# component composition study). Takes inputs from the clean checkout and
# documented prerequisites. Uses an isolated output directory. Returns zero
# only when every expected result, including each negative control, matches.
#
# Prerequisites: blood, wasm-tools, Lean 4 (LEAN, default `lean`), python3,
# and for the capture stage a paired compiler, Clang and standard store via
# CAPTURE_COMPILER, CAPTURE_CLANG, CAPTURE_STD_STORE and
# CAPTURE_COMPILER_SHA256 (see docs/reference/capture.md).
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"

LEAN=${LEAN:-lean}

command -v blood >/dev/null || { echo "blood not found in PATH" >&2; exit 1; }
command -v wasm-tools >/dev/null || { echo "wasm-tools not found in PATH" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 not found in PATH" >&2; exit 1; }
command -v "$LEAN" >/dev/null || { echo "LEAN executable not found: $LEAN" >&2; exit 1; }
for v in CAPTURE_COMPILER CAPTURE_CLANG CAPTURE_STD_STORE CAPTURE_COMPILER_SHA256; do
    if [ -z "${!v:-}" ]; then echo "e9: $v is required for the capture stage" >&2; exit 1; fi
done
if [ ! -x "$CAPTURE_COMPILER" ] || [ ! -d "$CAPTURE_STD_STORE" ] || [ ! -x "$CAPTURE_CLANG" ]; then
    echo "e9: capture tools missing or not usable" >&2
    exit 1
fi

out=$(mktemp -d "${TMPDIR:-/tmp}/vialcheck-e9-test.XXXXXX")
trap 'rm -rf "$out"' EXIT HUP INT TERM

sh "$ROOT/build.sh" "$out" >"$out/build.log" 2>&1
cli="$out/vialcheck"

# The fixture is exercised from an isolated copy so probe outputs never
# touch the checkout.
fixture="$out/e9"
mkdir -p "$fixture"
cp "$ROOT/experiments/e9/package.blood" "$ROOT/experiments/e9/components.blood" "$fixture/"
cp "$ROOT/experiments/e9/Composition.lean" "$fixture/"

fail() { echo "e9: FAIL $1" >&2; exit 1; }

# Stage A: reproducible capture evidence for the supported constructs.
exporter="$out/capture_cli"
(cd "$ROOT/frontends/blood" && blood --all-errors build --dev capture_cli.main -o "$exporter") \
    >"$out/exporter.log" 2>&1 || fail "exporter build"
cap="$out/capture-minimal"
"$exporter" "$CAPTURE_COMPILER" "$CAPTURE_CLANG" "$CAPTURE_STD_STORE" "$fixture" components \
    minimal "$cap" "$CAPTURE_COMPILER_SHA256" "(u32,u32) to u64" >"$out/capture.log" 2>&1 \
    || fail "capture of the supported constructs"
python3 "$ROOT/frontends/blood/validate_capture.py" "$cap" "$CAPTURE_COMPILER" "$fixture" minimal \
    >"$out/validate.log" 2>&1 || { cat "$out/validate.log" >&2; fail "capture validation"; }

# Negative control: the production capture does not validate as minimal.
cap_prod="$out/capture-production"
"$exporter" "$CAPTURE_COMPILER" "$CAPTURE_CLANG" "$CAPTURE_STD_STORE" "$fixture" components \
    production "$cap_prod" "$CAPTURE_COMPILER_SHA256" "(u32,u32) to u64" >"$out/capture-prod.log" 2>&1 \
    || fail "production capture"
set +e
profile_out="$(python3 "$ROOT/frontends/blood/validate_capture.py" "$cap_prod" "$CAPTURE_COMPILER" "$fixture" minimal 2>&1)"
profile_rc=$?
set -e
if [ "$profile_rc" -eq 0 ]; then fail "wrong-profile capture unexpectedly validated"; fi
printf '%s\n' "$profile_out" | grep -F "requested profile mismatch" >/dev/null \
    || fail "expected requested profile mismatch"
echo "capture: supported constructs validated; wrong profile rejected"

# Stage B: mapping probes per construct on the same fixture.
probe() {
    symbol=$1; expected=$2
    if [ "$expected" = "ok" ]; then
        "$cli" spec generate --project "$fixture" --source components.blood \
            --symbol "components.$symbol" --out "out-$symbol" >"$out/gen-$symbol.json" 2>&1 \
            || { cat "$out/gen-$symbol.json" >&2; fail "generate $symbol"; }
    else
        if "$cli" spec generate --project "$fixture" --source components.blood \
            --symbol "components.$symbol" --out "out-$symbol" >"$out/gen-$symbol.json" 2>&1; then
            fail "generate $symbol unexpectedly succeeded"
        fi
    fi
}
probe capture_entry ok
probe bounded_ring_step ok
probe bounded_countdown ok
probe dynamic_push blocked
probe apply_twice blocked
probe client_drain blocked

python3 - "$out" "$LEAN" <<'PY'
import json, subprocess, sys
from pathlib import Path

out, lean = Path(sys.argv[1]), sys.argv[2]

# Mapping matrix (2.2-31): supported constructs draft; blocked constructs
# are rejected with a source position and an empty reason.
for symbol in ("capture_entry", "bounded_ring_step", "bounded_countdown"):
    report = json.loads((out / ("gen-%s.json" % symbol)).read_text())
    assert report["ok"] is True, (symbol, report)

draft = (out / "e9" / "out-capture_entry" / "Spec.lean").read_text()
# The monomorphized generic drafts the u32-instantiated signature.
assert "UInt32 -> UInt32 -> UInt64" in draft, draft

for symbol in ("dynamic_push", "apply_twice", "client_drain"):
    report = json.loads((out / ("gen-%s.json" % symbol)).read_text())
    assert report["ok"] is False and report["status"] == "rejected", (symbol, report)
    assert report["source"] == "components.blood" and report["line"] > 0, (symbol, report)
    assert report["diagnostic"] == "", (symbol, report)
print("mapping: 3 constructs draft; 3 rejected at a source position with an empty reason")

# Scope composition (2.2-33): both contract documents bind the boundary;
# the scope layer cannot distinguish contract strength.
def scope(contracts):
    args = [str(out / "vialcheck"), "scope", "--project", str(out / "e9"),
            "--source", "components.blood", "--function", "components.client_drain"]
    if contracts is not None:
        path = out / "e9" / ("contracts-%s.json" % contracts)
        path.write_text(json.dumps({
            "schema_version": 1,
            "contracts": [{"operation": "components.QueueCell.take",
                           "contract_id": "queue-take-%s-v1" % contracts}],
        }))
        args += ["--contracts", "contracts-%s.json" % contracts]
    return json.loads(subprocess.run(args, capture_output=True, text=True, check=True).stdout)

strong = scope("strong")
weak = scope("weak")
missing = scope(None)
for report, cid in ((strong, "queue-take-strong-v1"), (weak, "queue-take-weak-v1")):
    assert report["ok"] and report["contract_coverage_complete"] is True, report
    row, = report["findings"]
    assert row["status"] == "contract_bound" and row["evidence_status"] == "assumed", row
    assert row["contract_id"] == cid, row
row, = missing["findings"]
assert row["status"] == "missing_contract" and row["evidence_status"] == "unresolved", row
print("scope: binding is assumed in both documents; only the id differs; unbound is unresolved")

# Formal composition (2.2-32): the strong contract discharges the client
# premise; the weaker guarantee leaves the same goal open. Exactly one
# open obligation remains.
proc = subprocess.run([lean, "Composition.lean"], capture_output=True, text=True, cwd=out / "e9", timeout=300)
assert proc.returncode == 0, (proc.returncode, proc.stdout, proc.stderr)
composition = (out / "e9" / "Composition.lean").read_text()
assert "theorem client_discharged" in composition and "rw [provider b v h]" in composition
assert "theorem client_open" in composition
sorries = [line for line in composition.splitlines() if line.strip() == "sorry"]
assert len(sorries) == 1, sorries
print("composition: strong contract discharges the client premise; weak leaves exactly one open obligation")

# Trust ledger (2.2-33): runtime evidence, assumed bindings and discharged
# proofs stay separate; the open obligation is trusted to no one.
print("trust: capture evidence tested; scope binding assumed; provider_strong proved;"
      " client_open trusted to no one")
print("E9 STUDY VERIFIED")
PY
