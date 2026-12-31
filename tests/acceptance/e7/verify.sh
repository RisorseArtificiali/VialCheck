#!/usr/bin/env bash
# Public acceptance entry point for issue #25 (E7 declarative property input
# study). Takes inputs from the clean checkout and documented prerequisites.
# Uses an isolated output directory. Returns zero only when every expected
# result, including each negative control, matches.
#
# Prerequisites: blood, Lean 4 (LEAN, default `lean`), python3.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
cd "$ROOT"

LEAN=${LEAN:-lean}

command -v blood >/dev/null || { echo "blood not found in PATH" >&2; exit 1; }
command -v "$LEAN" >/dev/null || { echo "LEAN executable not found: $LEAN" >&2; exit 1; }
command -v python3 >/dev/null || { echo "python3 not found in PATH" >&2; exit 1; }

out=$(mktemp -d "${TMPDIR:-/tmp}/vialcheck-e7-test.XXXXXX")
trap 'rm -rf "$out"' EXIT HUP INT TERM

FIXTURES="$ROOT/tests/fixtures/e7"

fail() {
    echo "e7: FAIL $1" >&2
    exit 1
}

translate() {
    label=$1; rules=$2; dest=$3; expected=$4; needle=$5
    rc=0
    (cd "$ROOT/experiments/e7" && blood run -- "$rules" "$dest") >"$out/$label.out" 2>"$out/$label.err" || rc=$?
    if [ "$expected" = "ok" ] && [ "$rc" -ne 0 ]; then
        echo "e7: $label exited $rc, expected 0" >&2; cat "$out/$label.err" >&2; fail "$label"
    fi
    if [ "$expected" = "reject" ] && [ "$rc" -eq 0 ]; then
        echo "e7: $label unexpectedly succeeded" >&2; fail "$label"
    fi
    if [ "$expected" = "reject" ]; then
        if [ "$rc" -ne 2 ]; then
            echo "e7: $label exited $rc, expected 2" >&2; cat "$out/$label.err" >&2; fail "$label"
        fi
        if ! grep -q "$needle" "$out/$label.out"; then
            echo "e7: $label diagnostic missing '$needle'" >&2; cat "$out/$label.out" >&2; fail "$label"
        fi
        echo "$label: rejected as expected ($needle)"
    fi
}

check_lean() {
    label=$1; file=$2
    if ! "$LEAN" "$file" >"$out/lean-$label.out" 2>"$out/lean-$label.err"; then
        echo "e7: Lean rejected $file" >&2; cat "$out/lean-$label.err" >&2; fail "lean-$label"
    fi
    echo "lean-$label: accepted"
}

# 2.2-25: translate the toy ledger rules and compare with the handwritten
# statements.
translate translate-rules "$FIXTURES/rules.json" "$out/Draft.lean" ok ""
test -s "$out/Draft.lean" || fail "no draft produced"
translate translate-u32 "$FIXTURES/rules-u32.json" "$out/DraftU32.lean" ok ""
test -s "$out/DraftU32.lean" || fail "no u32 draft produced"

check_lean draft "$out/Draft.lean"
check_lean draft-u32 "$out/DraftU32.lean"
check_lean handwritten "$ROOT/experiments/e7/Properties.lean"

# The draft binds to the approved public ledger inputs.
python3 - "$ROOT" "$out" <<'PY'
import json, re, sys
from pathlib import Path

root, out = Path(sys.argv[1]), Path(sys.argv[2])
rules = json.loads((root / "tests/fixtures/e7/rules.json").read_text())
mapping = json.loads((root / "tests/fixtures/mapping/ledger.json").read_text())

# The toy ledger binds to the approved mapping fixture: same logical fields
# and the same operation names.
approved_fields = [f["logical"] for f in mapping["fields"]]
approved_ops = [o["name"] for o in mapping["operations"]]
study_fields = [f["name"] for f in rules["ledger"]["fields"]]
study_ops = [o["name"] for o in rules["ledger"]["operations"] if o["kind"] == "transfer"]
assert study_fields == approved_fields, (study_fields, approved_fields)
assert study_ops == approved_ops, (study_ops, approved_ops)
print("binding: study ledger matches the approved mapping fields and operations")

draft = (out / "Draft.lean").read_text()
draft_u32 = (out / "DraftU32.lean").read_text()
hand = (root / "experiments/e7/Properties.lean").read_text()


def theorems(text):
    found = []
    for match in re.finditer(r"theorem\s+(\w+)", text):
        found.append(match.group(1))
    return found


def binders(text, name):
    block = re.search(r"theorem\s+" + name + r"\b(.*?)(:=|where)", text, re.S)
    assert block, name
    return re.findall(r"[({]\s*(\w+)\s*:", block.group(1))


def has(text, needle):
    return needle in text


# Generated surface: one theorem per (rule, operation) pair in a fixed
# transition binder order.
gen_names = theorems(draft)
assert gen_names == [
    "rule_conservation_charge",
    "rule_conservation_rollback",
    "rule_monotonic_spending_charge",
    "rule_retransmission",
], gen_names
assert binders(draft, "rule_conservation_charge") == ["s", "s_prime", "h_charge"], gen_names
assert has(draft, "s_prime.available + s_prime.consumed = s.available + s.consumed"), draft
assert has(draft, "s_prime.consumed >= s.consumed"), draft
assert has(draft, "retransmit (retransmit s) = retransmit s"), draft
assert "UInt32" not in draft, draft

# Generated u32 surface: same statements over the concrete domain with the
# approved range obligations attached.
assert "UInt32" in draft_u32, draft_u32
assert has(draft_u32, "s.available.toNat < 2 ^ 32"), draft_u32
assert has(draft_u32, "s.consumed.toNat < 2 ^ 32"), draft_u32

# Handwritten statements: independently chosen quantifier structure.
hand_names = theorems(hand)
assert hand_names == ["conservation", "monotonic_spending", "retransmission"], hand_names
assert binders(hand, "conservation") == ["op", "pre", "post", "h"], hand_names
assert has(hand, "step op pre = post"), hand
assert has(hand, "step Op.retransmit post = post"), hand

# 2.2-25: the recorded semantic differences between the two surfaces.
# 1. Conservation scope: generated states one theorem per operation;
#    handwritten quantifies over a single operation argument.
assert gen_names.count("rule_conservation_charge") == 1 and gen_names.count("rule_conservation_rollback") == 1
assert has(hand, "theorem conservation (op : Op)"), hand
# 2. Monotonic spending scope: generated is charge-only; handwritten claims
#    non-decrease for every step, including retransmit.
assert has(draft, "theorem rule_monotonic_spending_charge"), draft
assert not has(draft, "rule_monotonic_spending_retransmit"), draft
assert has(hand, "theorem monotonic_spending (op : Op)"), hand
# 3. Retransmission form: generated uses functional idempotence over one
#    state; handwritten uses the transition form over pre and post.
assert has(draft, "retransmit (retransmit s) = retransmit s"), draft
assert has(hand, "step Op.retransmit pre = post"), hand
# 4. Binder naming: generated fixes s / s_prime / h_<op>; handwritten uses
#    op / pre / post / h.
assert binders(draft, "rule_conservation_charge") == ["s", "s_prime", "h_charge"]
assert binders(hand, "conservation") == ["op", "pre", "post", "h"]
# 5. Types and bounds: both nat statements carry no range hypothesis; the
#    u32 draft carries the approved 2^32 range obligations; the handwritten
#    surface works in the model domain only.
assert "2 ^ 32" not in draft and "2 ^ 32" not in hand
assert "2 ^ 32" in draft_u32

# Review burden metrics, reproducible from the parsed files.
metrics = {
    "generated": {
        "theorems": len(gen_names),
        "hypotheses": len(re.findall(r"\(h_\w+\s*:", draft)),
        "sorries": len(re.findall(r"(?m)^\s*sorry\s*$", draft)),
    },
    "generated_u32": {
        "theorems": len(theorems(draft_u32)),
        "hypotheses": len(re.findall(r"\(h_\w+\s*:", draft_u32)),
        "range_obligations": len(re.findall(r"2 \^ 32", draft_u32)),
    },
    "handwritten": {
        "theorems": len(hand_names),
        "hypotheses": len(re.findall(r"\(h\s*:", hand)),
        "sorries": len(re.findall(r"(?m)^\s*sorry\s*$", hand)),
    },
}
(out / "burden.json").write_text(json.dumps(metrics, indent=2) + "\n")
print("burden:", json.dumps(metrics))
PY

# 2.2-26: an ambiguous numeric domain is rejected; a rule mixing domains is
# rejected as inconsistent; a ledger mixing domains is rejected at the
# ledger level in either field order.
translate missing-domain "$FIXTURES/rules-missing-domain.json" "$out/none" reject "ambiguous numeric domain for field 'available'"
translate mixed-domain "$FIXTURES/rules-mixed-domain.json" "$out/none" reject "inconsistent domain in rule 'conservation'"
translate mixed-ledger-nat-first "$FIXTURES/rules-mixed-ledger-nat-first.json" "$out/none" reject "inconsistent domain in ledger 'Ledger'"
translate mixed-ledger-u32-first "$FIXTURES/rules-mixed-ledger-u32-first.json" "$out/none" reject "inconsistent domain in ledger 'Ledger'"

echo "E7 STUDY VERIFIED"
