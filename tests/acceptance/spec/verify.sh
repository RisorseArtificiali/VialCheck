#!/usr/bin/env bash
set -euo pipefail
root=$(CDPATH= cd -- "$(dirname -- "$0")/../../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

sh "$root/build.sh" "$tmp/bin"
PATH="$tmp/bin:$PATH"
export PATH

project="$tmp/project with spaces"
fixture_dir="$project"
mkdir -p "$fixture_dir"
cp "$root"/tests/fixtures/runtime/effect-replay/*.blood "$fixture_dir/"
fixture="$fixture_dir/budget.blood"
cat >> "$fixture" <<'BLOOD'
pub enum RuntimeState { Running, Suspended }
pub fn pure_debit(a: u32) -> u32 { return a; }
pub fn machine(s: RuntimeState) -> RuntimeState { return s; }
pub fn unsupported(s: str) -> str { return s.clone(); }
BLOOD

pure="$project/pure"
machine="$project/machine"
consume="$project/consume"
(
    cd "$fixture_dir"
    vialcheck spec generate --project "$project" --source budget.blood --symbol budget.pure_debit --out pure
    vialcheck spec generate --project "$project" --source budget.blood --symbol budget.machine --state budget.RuntimeState --out machine
    vialcheck spec generate --project "$project" --source budget.blood --symbol budget.consume --effect budget.ReplayTape.delivery --assumption "checked input" --out consume
)

for dir in "$pure" "$machine" "$consume"; do
    test -f "$dir/Spec.lean"
    test -f "$dir/draft.json"
done

vialcheck spec load --project "$project" --source pure/Spec.lean > "$pure/load.json"
vialcheck spec load --project "$project" --source machine/Spec.lean > "$machine/load.json"
vialcheck spec load --project "$project" --source consume/Spec.lean > "$consume/load.json"

manual="$project/manual"
mkdir -p "$manual"
printf '%s\n' 'def manual : UInt32 := 1' > "$manual/Spec.lean"
vialcheck spec load --project "$project" --source manual/Spec.lean > "$manual/load.json"

pure_again="$project/pure-again"
(
    cd "$fixture_dir"
    vialcheck spec generate --project "$project" --source budget.blood --symbol budget.pure_debit --out pure-again
)
cmp "$pure/Spec.lean" "$pure_again/Spec.lean"
cmp "$pure/draft.json" "$pure_again/draft.json"

edited="$project/edited"
cp -R "$pure" "$edited"
printf '%s\n' '-- acceptance edit' >> "$edited/Spec.lean"
edited_hash=$(cksum < "$edited/Spec.lean")
if (
    cd "$fixture_dir"
    vialcheck spec generate --project "$project" --source budget.blood --symbol budget.pure_debit --out edited
); then
    echo 'expected generation to refuse an edited output' >&2
    exit 1
fi
test "$edited_hash" = "$(cksum < "$edited/Spec.lean")"

if (
    cd "$fixture_dir"
    vialcheck spec generate --project "$project" --source budget.blood --symbol budget.unsupported --out unsupported > "$tmp/unsupported.json"
); then
    echo 'expected unsupported declaration to be rejected' >&2
    exit 1
fi
test ! -e "$project/unsupported"

bad="$project/bad"
mkdir -p "$bad"
printf '%s\n' 'def manual : UInt32 := "not a number"' > "$bad/Spec.lean"
if vialcheck spec load --project "$project" --source bad/Spec.lean; then
    echo 'expected handwritten Lean type error to be rejected' >&2
    exit 1
fi

grep -q '"status"[[:space:]]*:[[:space:]]*"draft"' "$pure/draft.json"
grep -q '"status"[[:space:]]*:[[:space:]]*"draft_checked"' "$pure/load.json"
grep -q '"status"[[:space:]]*:[[:space:]]*"draft"' "$machine/draft.json"
grep -q '"status"[[:space:]]*:[[:space:]]*"draft_checked"' "$machine/load.json"
grep -q '"status"[[:space:]]*:[[:space:]]*"draft"' "$consume/draft.json"
grep -q '"status"[[:space:]]*:[[:space:]]*"draft_checked"' "$consume/load.json"

unsupported_json="$tmp/unsupported.json"
test -f "$unsupported_json"
grep -q 'budget.blood' "$unsupported_json"
grep -Eq '"line"[[:space:]]*:[[:space:]]*[1-9][0-9]*' "$unsupported_json"
grep -Eq '"column"[[:space:]]*:[[:space:]]*[1-9][0-9]*' "$unsupported_json"

grep -q 'checked input' "$consume/draft.json"
grep -q 'budget.ReplayTape.delivery' "$consume/draft.json"
grep -Eq '"hash"[[:space:]]*:[[:space:]]*"[^"]+"' "$consume/draft.json"

cat > "$project/other.blood" <<'BLOOD'
namespace other;
pub enum Delivery { Wrong }
BLOOD
if (
    cd "$fixture_dir"
    vialcheck spec generate --project "$project" --source budget.blood --symbol budget.consume --effect budget.ReplayTape.delivery --state other.Delivery --out ambiguous > "$tmp/ambiguous.json"
); then
    echo 'expected ambiguous enum state to be rejected' >&2
    exit 1
fi
grep -q 'ambiguous enum type: Delivery' "$tmp/ambiguous.json"
test ! -e "$project/ambiguous"

cat >> "$fixture" <<'EOF'
pub fn collision(value: Delivery) -> Delivery { return value; }
EOF

if vialcheck spec generate --project "$project" --source budget.blood --symbol budget.collision --state other.Delivery --out ambiguous-entry > "$tmp/ambiguous-entry.json"; then
    echo "expected ambiguous enum type to be rejected" >&2
    exit 1
fi
grep -Fq "ambiguous enum type: Delivery" "$tmp/ambiguous-entry.json"
test ! -e "$project/ambiguous-entry"

echo SPEC PUBLIC ACCEPTANCE VERIFIED
