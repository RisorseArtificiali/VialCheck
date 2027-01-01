#!/usr/bin/env bash
set -euo pipefail

# Exit-audit validator acceptance (issue #58, hardened checkpoint).
# Stage one runs the SYNTHETIC structural fixtures in tests/fixtures/exit.
# Stage two runs the REAL partial index under docs/qualification: the
# public-safe preparation assembled from actually reviewed receipts while
# the final candidate identity and owner authorization stay pending (#57
# and final integration). Controls include the hardened cases: a
# synthetic-complete index can never report unconditional ready, a stale
# candidate approval blocks with its own diagnostic, receipt files are
# validated for existence, digest and declared kind, and the identity is
# compared against the exact expected candidate.

root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../../.." && pwd)
output=${1:-$(mktemp -d)}
mkdir -p "$output"
output=$(cd -- "$output" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
unset PYTHONOPTIMIZE

checker="$root/tools/qualification/exit-check.py"
criteria="$root/tests/fixtures/exit/synthetic-criteria.json"
evidence="$root/tests/fixtures/exit/synthetic-evidence.json"

# --- synthetic-stage expected arguments (placeholders; never real data) ----
SYN_COMMIT="1111111111111111111111111111111111111111"
SYN_TAG="v0.0.0-synthetic"
SYN_INVENTORY="2222222222222222222222222222222222222222222222222222222222222222"

# --- real-stage expected arguments ------------------------------------------
# PRE-FINAL: the real index records no identity yet, so the placeholders
# stand in only for control construction. AT FINAL BINDING replace these
# three assignments with the verified candidate's pinned commit, tag and
# inventory digest as LITERALS in this file (never derived from the index
# under test), update CARRIED/UNCOVERED to the final counts, un-gate the
# final audit assertions below (drop the FINAL_AUDIT env requirement and
# the FINAL_* lookups) and replace the completion marker.
REAL_COMMIT="${FINAL_COMMIT:-$SYN_COMMIT}"
REAL_TAG="${FINAL_TAG:-$SYN_TAG}"
REAL_INVENTORY="${FINAL_INVENTORY:-$SYN_INVENTORY}"

fail() { echo "exit-audit: FAIL $1" >&2; exit 1; }

# One scratch copy of the fixtures so mutated evidence files sit BESIDE the
# receipt files they reference (receipts resolve relative to the evidence).
cp -r "$root/tests/fixtures/exit" "$work/fixtures"

run_check() { # name evidence-json expected-exit
    local name=$1 json=$2 want=$3 rc
    set +e
    python3 "$checker" --criteria "$criteria" --evidence "$json" \
        --expect-commit "$SYN_COMMIT" --expect-tag "$SYN_TAG" --expect-inventory "$SYN_INVENTORY" \
        --out "$output/$name.json" > "$output/$name.stdout" 2>&1
    rc=$?
    set -e
    test "$rc" = "$want" || fail "$name: exit $rc, expected $want"
}

expect_cause() { grep -qF "$2" "$output/$1.json" || fail "$1: missing cause '$2' in $(cat "$output/$1.json")"; }
expect_outstanding() { grep -qF "$2" "$output/$1.json" || fail "$1: missing outstanding '$2'"; }

mutate() { # out-name jq-filter
    python3 - "$work/fixtures/synthetic-evidence.json" "$work/fixtures/$1.json" "$2" <<'PY'
import json, subprocess, sys
src, dst, filt = sys.argv[1:4]
value = json.load(open(src))
patched = json.loads(subprocess.run(["jq", filt], input=json.dumps(value),
                                    capture_output=True, text=True, check=True).stdout)
json.dump(patched, open(dst, "w"), indent=2)
PY
}

# --- baseline: complete synthetic receipts, identity + authorization pending,
# owner-deferred follow-ups recorded -> pending, never ready
run_check baseline "$evidence" 1
grep -q '"status": "pending"' "$output/baseline.json" || fail "baseline: status must be pending"
grep -q '"technical_readiness": "complete"' "$output/baseline.json" || fail "baseline: technical receipts complete"
grep -q '"publish": false' "$output/baseline.json" || fail "baseline: publication must stay gated"
expect_outstanding baseline "release candidate identity pending"
expect_outstanding baseline "owner authorization to publish not recorded"
expect_outstanding baseline "owner-deferred: #109 reference-host performance measurements"
expect_outstanding baseline "owner-deferred: #110 actual blind agent executions"
expect_outstanding baseline "owner-deferred: #113 Apple Silicon onboarding qualification"
expect_outstanding baseline "synthetic index: unconditional readiness is disabled by construction"

# --- hardening control A: a synthetic-COMPLETE index with a matching identity
# and authorization can never report unconditional ready
mutate ready-attempt '((.synthetic) = true) | .release_candidate = {"commit": "'"$SYN_COMMIT"'", "tag": "'"$SYN_TAG"'", "inventory_sha256": "'"$SYN_INVENTORY"'"} | .owner_authorization = {"approved": true, "decision_ref": "synthetic ready-attempt control", "commit": "'"$SYN_COMMIT"'", "tag": "'"$SYN_TAG"'", "inventory_sha256": "'"$SYN_INVENTORY"'"}'
run_check ready-attempt "$work/fixtures/ready-attempt.json" 1
grep -q '"status": "pending"' "$output/ready-attempt.json" || fail "ready-attempt: synthetic index must never be ready"
grep -q '"status": "ready"' "$output/ready-attempt.json" && fail "ready-attempt: reported ready"
expect_outstanding ready-attempt "synthetic index: unconditional readiness is disabled by construction"

# --- hardening control B: a stale candidate approval blocks with its own cause
mutate stale-approval '.release_candidate = {"commit": "'"$SYN_COMMIT"'", "tag": "'"$SYN_TAG"'", "inventory_sha256": "'"$SYN_INVENTORY"'"} | .owner_authorization = {"approved": true, "decision_ref": "stale approval control", "commit": "9999999999999999999999999999999999999999", "tag": "v0.0.0-old", "inventory_sha256": "8888888888888888888888888888888888888888888888888888888888888888"}'
run_check stale-approval "$work/fixtures/stale-approval.json" 1
# separation semantics: a stale approval is an OWNER-side defect — the
# technical side stays complete, the precise diagnostic moves to
# outstanding, and publication is blocked
expect_outstanding stale-approval "owner authorization is bound to a different candidate: commit"
grep -q '"technical_readiness": "complete"' "$output/stale-approval.json" \
    || fail "stale-approval: technical readiness must stay complete"
grep -q '"owner_authorization": "stale"' "$output/stale-approval.json" \
    || fail "stale-approval: the stale approval must be reported in its own field"
grep -q '"status": "blocked"' "$output/stale-approval.json" || fail "stale-approval: status must be blocked"

# --- hardening control C: the recorded identity must match the EXPECTED candidate
mutate identity-mismatch '.release_candidate = {"commit": "'"$SYN_COMMIT"'", "tag": "v9.9.9-wrong", "inventory_sha256": "'"$SYN_INVENTORY"'"}'
run_check identity-mismatch "$work/fixtures/identity-mismatch.json" 1
expect_cause identity-mismatch "release candidate mismatch: tag (expected $SYN_TAG, recorded v9.9.9-wrong)"

# --- hardening control D: receipt FILE validation (digest, existence, kind)
cp -r "$root/tests/fixtures/exit" "$work/fixtures-tamper"
jq '(.criteria[2].receipt) = "receipts/S_1-01.json"' "$work/fixtures-tamper/synthetic-evidence.json" > "$work/fixtures-tamper/ctl.json"
printf 'x' >> "$work/fixtures-tamper/receipts/S_1-01.json"
run_check tamper-receipt "$work/fixtures-tamper/ctl.json" 1
expect_cause tamper-receipt "receipt digest mismatch: S.1-01"

cp -r "$root/tests/fixtures/exit" "$work/fixtures-missing"
jq '(.criteria[5].receipt) = "receipts/S_4-01.json"' "$work/fixtures-missing/synthetic-evidence.json" > "$work/fixtures-missing/ctl.json"
rm "$work/fixtures-missing/receipts/S_4-01.json"
run_check missing-receipt "$work/fixtures-missing/ctl.json" 1
expect_cause missing-receipt "receipt file missing: S.4-01"

mutate kind-receipt '(.criteria[0].receipt_kind) = "study-report"'
run_check kind-receipt "$work/fixtures/kind-receipt.json" 1
expect_cause kind-receipt "receipt kind mismatch: S.0-01: expected feature-receipt, got 'study-report'"

# --- criteria index integrity: declared counts must match the carried rows
jq '.criteria_count = 99' "$criteria" > "$work/bad-counts.json"
set +e
python3 "$checker" --criteria "$work/bad-counts.json" --evidence "$evidence" \
    --expect-commit "$SYN_COMMIT" --expect-tag "$SYN_TAG" --expect-inventory "$SYN_INVENTORY" \
    > "$output/bad-counts.json" 2>&1
bad_rc=$?
set -e
test "$bad_rc" = 2 || fail "bad-counts: expected exit 2, got $bad_rc"
grep -qF "criteria index declares 99 criteria but carries" "$output/bad-counts.json" || fail "bad-counts: wrong diagnostic"

# --- original controls: reason-specific missing receipts, duplicates,
# substitution, unknown ids, input errors
# --- checkpoint control S: a receipt symlink escaping the evidence root
cp -r "$root/tests/fixtures/exit" "$work/fixtures-symlink"
ln -sf /etc/passwd "$work/fixtures-symlink/receipts/escape.json"
jq '(.criteria[2].receipt) = "receipts/escape.json"' "$work/fixtures-symlink/synthetic-evidence.json" > "$work/fixtures-symlink/ctl.json"
run_check ctl-symlink "$work/fixtures-symlink/ctl.json" 1
expect_cause ctl-symlink "out-of-scope receipt path: S.1-01: receipts/escape.json (resolves outside the evidence root)"

# --- checkpoint control R: a feature receipt that does not say pass with a
# successful check result cannot satisfy the criterion
cp -r "$root/tests/fixtures/exit" "$work/fixtures-fail"
python3 - "$work/fixtures-fail" <<'PY'
import hashlib, json, sys
from pathlib import Path
d = Path(sys.argv[1])
p = d / "receipts/S_2-01.json"
body = json.loads(p.read_text()); body["status"] = "fail"; body["check_exit"] = 1
p.write_text(json.dumps(body, indent=1) + "\n")
ev = json.loads((d / "synthetic-evidence.json").read_text())
for row in ev["criteria"]:
    if row["id"] == "S.2-01":
        row["receipt_sha256"] = hashlib.sha256(p.read_bytes()).hexdigest()
(d / "synthetic-evidence.json").write_text(json.dumps(ev, indent=2) + "\n")
PY
run_check ctl-receipt-fail "$work/fixtures-fail/synthetic-evidence.json" 1
expect_cause ctl-receipt-fail "receipt result mismatch: S.2-01: feature receipt must record a pass with a successful check result"

# --- checkpoint control I: malformed investigation entries fail deterministically
jq '((.synthetic) = false) | .investigations = [{"name": "ok-study", "criteria": ["S.0-02"]}, "not-an-object", {"name": "", "criteria": []}, {"name": "x", "criteria": "not-a-list"}]' \
    "$work/fixtures/synthetic-criteria.json" > "$work/fixtures/ctl-investigations-criteria.json"
set +e
jq '(.synthetic) = false' "$work/fixtures/synthetic-evidence.json" > "$work/fixtures/ctl-investigations-evidence.json"
python3 "$checker" --criteria "$work/fixtures/ctl-investigations-criteria.json" --evidence "$work/fixtures/ctl-investigations-evidence.json" \
    --expect-commit "$SYN_COMMIT" --expect-tag "$SYN_TAG" --expect-inventory "$SYN_INVENTORY" \
    --out "$output/ctl-investigations.json" > "$output/ctl-investigations.stdout" 2>&1
inv_rc=$?
set -e
test "$inv_rc" = 1 || fail "ctl-investigations: exit $inv_rc, expected 1"
grep -qF "malformed investigation entry 1: not an object" "$output/ctl-investigations.json" || fail "ctl-investigations: entry 1 not named"
grep -qF "malformed investigation entry 2: missing or empty name" "$output/ctl-investigations.json" || fail "ctl-investigations: entry 2 not named"
grep -qF "malformed investigation entry 3: criteria must be a list of ids" "$output/ctl-investigations.json" || fail "ctl-investigations: entry 3 not named"
grep -qF "Traceback" "$output/ctl-investigations.stdout" && fail "ctl-investigations: crashed"

# --- edge control 1: malformed owner_deferred (wrong shape, then bad entries)
mutate ctl-deferred-shape '.owner_deferred = "not-a-list"'
run_check ctl-deferred-shape "$work/fixtures/ctl-deferred-shape.json" 1
expect_cause ctl-deferred-shape "malformed owner-deferred record: expected a list"
grep -qF "Traceback" "$output/ctl-deferred-shape.stdout" && fail "ctl-deferred-shape: crashed"

mutate ctl-deferred-entry '.owner_deferred = [{"issue": 109, "scope": "perf", "link": "https://x/109"}, {"issue": "bad"}]'
run_check ctl-deferred-entry "$work/fixtures/ctl-deferred-entry.json" 1
expect_cause ctl-deferred-entry "malformed owner-deferred record: entry 1 lacks issue, scope and link"
expect_outstanding ctl-deferred-entry "owner-deferred: #109 perf"
jq -e '.owner_deferred == ["#109"]' "$output/ctl-deferred-entry.json" >/dev/null || fail "ctl-deferred-entry: valid entry not carried"

# --- edge control 2: a relabeled/reduced index claiming ready — non-synthetic
# labels demand the AUTHORITATIVE 174/8/14 catalogue bound to a pinned digest;
# a relabeled synthetic subset can never satisfy them
mutate ctl-relabeled '((.synthetic) = false) | .release_candidate = {"commit": "'"$SYN_COMMIT"'", "tag": "'"$SYN_TAG"'", "inventory_sha256": "'"$SYN_INVENTORY"'"} | .owner_authorization = {"approved": true, "decision_ref": "relabeled subset control", "commit": "'"$SYN_COMMIT"'", "tag": "'"$SYN_TAG"'", "inventory_sha256": "'"$SYN_INVENTORY"'"}'
# the threat relabels the CRITERIA side too: a reduced subset posing as the catalogue
jq '(.synthetic) = false' "$work/fixtures/synthetic-criteria.json" > "$work/fixtures/ctl-relabeled-criteria.json"
set +e
python3 "$checker" --criteria "$work/fixtures/ctl-relabeled-criteria.json" --evidence "$work/fixtures/ctl-relabeled.json" \
    --expect-commit "$SYN_COMMIT" --expect-tag "$SYN_TAG" --expect-inventory "$SYN_INVENTORY" \
    --out "$output/ctl-relabeled.json" > "$output/ctl-relabeled.stdout" 2>&1
rel_rc=$?
set -e
test "$rel_rc" = 1 || fail "ctl-relabeled: exit $rel_rc, expected 1"
grep -q '"status": "ready"' "$output/ctl-relabeled.json" && fail "ctl-relabeled: reported ready"
expect_cause ctl-relabeled "authoritative catalogue required for readiness: carries 10 criteria, the approved catalogue has 174"
expect_cause ctl-relabeled "carries 3 investigations, the approved catalogue has 14"
expect_cause ctl-relabeled "no independently pinned catalogue digest was supplied"
expect_cause ctl-relabeled "synthetic receipt content in a non-synthetic index"
grep -q '"status": "blocked"' "$output/ctl-relabeled.json" || fail "ctl-relabeled: status must be blocked"

# --- edge control 3: receipt CONTENT binding
mutate ctl-out-of-scope '(.criteria[2].receipt) = "../../escape.json"'
run_check ctl-out-of-scope "$work/fixtures/ctl-out-of-scope.json" 1
expect_cause ctl-out-of-scope "out-of-scope receipt path: S.1-01: ../../escape.json"

mutate ctl-receipt-content '(.criteria[2].receipt) = "receipts/S_0-01.json" | (.criteria[2].receipt_sha256) = (.criteria[0].receipt_sha256)'
run_check ctl-receipt-content "$work/fixtures/ctl-receipt-content.json" 1
expect_cause ctl-receipt-content "receipt content mismatch: S.1-01: receipt is bound to"

mutate ctl-empty-receipt '(.criteria[] | select(.id=="S.1-01") | .receipt) = ""'
run_check ctl-empty-receipt "$work/fixtures/ctl-empty-receipt.json" 1
expect_cause ctl-empty-receipt "missing mandatory receipt: S.1-01: receipt is empty"

mutate ctl-no-entry 'del(.criteria[] | select(.id=="S.4-01"))'
run_check ctl-no-entry "$work/fixtures/ctl-no-entry.json" 1
expect_cause ctl-no-entry "missing mandatory receipt: S.4-01: no evidence entry"

mutate ctl-no-study 'del(.criteria[] | select(.id=="S.3-01"))'
run_check ctl-no-study "$work/fixtures/ctl-no-study.json" 1
expect_cause ctl-no-study "missing study record: S.3-01: no evidence entry"

mutate ctl-duplicate '.criteria += [.criteria[] | select(.id=="S.0-01")]'
run_check ctl-duplicate "$work/fixtures/ctl-duplicate.json" 1
expect_cause ctl-duplicate "duplicate criterion id in evidence: S.0-01 (2 entries)"

mutate ctl-substitute '(.criteria[] | select(.id=="S.6-01")) = {"id":"S.6-01","kind":"study","issue":"synthetic-issue-8","outcome":"supported","report":"receipts/S_6_01.json","report_sha256":"0","report_kind":"study-report"}'
run_check ctl-substitute "$work/fixtures/ctl-substitute.json" 1
expect_cause ctl-substitute "study substituted for required feature: S.6-01"

mutate ctl-unknown '.criteria += [{"id":"S.9-99","kind":"feature","issue":"x","tested_sha":"y","command":"z","receipt":"receipts/S_0_01.json","receipt_sha256":"0","receipt_kind":"feature-receipt"}]'
run_check ctl-unknown "$work/fixtures/ctl-unknown.json" 1
expect_cause ctl-unknown "unknown criterion id: S.9-99"

set +e
python3 "$checker" --criteria "$criteria" --evidence "$evidence" > "$output/ctl-usage.json" 2>&1
test $? = 2 || fail "usage: expected exit 2"
python3 "$checker" --criteria /nonexistent.json --evidence "$evidence" \
    --expect-commit "$SYN_COMMIT" --expect-tag "$SYN_TAG" --expect-inventory "$SYN_INVENTORY" \
    > "$output/ctl-badpath.json" 2>&1
test $? = 2 || fail "badpath: expected exit 2"
grep -qF "cannot read the criteria index" "$output/ctl-badpath.json" || fail "badpath: wrong diagnostic"
set -e

# --- every invalid copy blocks unconditional readiness
for name in stale-approval identity-mismatch tamper-receipt missing-receipt kind-receipt \
            ctl-symlink ctl-receipt-fail ctl-investigations \
            ctl-deferred-shape ctl-deferred-entry ctl-relabeled ctl-out-of-scope ctl-receipt-content \
            ctl-empty-receipt ctl-no-entry ctl-no-study ctl-duplicate ctl-substitute ctl-unknown; do
    grep -q '"status": "blocked"' "$output/$name.json" || fail "$name: status must be blocked"
    grep -q '"publish": false' "$output/$name.json" || fail "$name: publication must stay gated"
done

# --- the fixtures themselves stay explicitly synthetic
grep -q '"synthetic": true' "$criteria" || fail "criteria fixture must be explicitly synthetic"
grep -q '"synthetic": true' "$evidence" || fail "evidence fixture must be explicitly synthetic"

# --- stage two: the REAL partial index (docs/qualification) ---------------
# The public-safe preparation assembled from actually reviewed receipts:
# pinned catalogue copy, sixteen validated receipt rows, distinctly-marked
# unresolved criteria and owner deferrals — blocked and non-qualifying.
qual="$root/docs/qualification"
real_catalogue="$qual/approved-criteria-catalogue.json"
PINNED_CATALOGUE_SHA256="dc848e5af84c242bea886c1e3ce4f3ea5ce281fccd291563d51dfb8b003f51b7"

test "$(sha256sum "$real_catalogue" | cut -d' ' -f1)" = "$PINNED_CATALOGUE_SHA256" \
    || fail "real-catalogue: the in-tree catalogue is not the pinned approved copy"

run_real() { # name evidence-json expected-exit catalogue-pin
    local name=$1 json=$2 want=$3 pin=$4 rc
    set +e
    python3 "$checker" --criteria "$real_catalogue" --evidence "$json" \
        --expect-commit "$REAL_COMMIT" --expect-tag "$REAL_TAG" --expect-inventory "$REAL_INVENTORY" \
        --expect-catalogue-digest "$pin" \
        --out "$output/$name.json" > "$output/$name.stdout" 2>&1
    rc=$?
    set -e
    test "$rc" = "$want" || fail "$name: exit $rc, expected $want"
}

# baseline: every carried receipt validates; the only causes are the exact
# uncovered remainder; identity, authorization and deferrals outstanding
CARRIED=167    # receipt rows pinned for this candidate; silent additions fail
UNCOVERED=7   # 174 - CARRIED; the honest remainder (open issues + deferrals)
run_real real-baseline "$qual/phase-2-evidence.json" 1 "$PINNED_CATALOGUE_SHA256"
grep -q '"criteria_checked": 174' "$output/real-baseline.json" || fail "real-baseline: all 174 approved criteria must be checked"
carried=$(jq '.criteria | length' "$qual/phase-2-evidence.json")
test "$carried" = "$CARRIED" || fail "real-baseline: index carries $carried rows, pinned expectation is $CARRIED"
jq -e '[.causes[] | select(endswith(": no evidence entry"))] | length == '"$UNCOVERED"'' \
    "$output/real-baseline.json" >/dev/null || fail "real-baseline: expected exactly $UNCOVERED uncovered criteria"
jq -e '[.causes[] | select(endswith(": no evidence entry") | not)] | length == 0' \
    "$output/real-baseline.json" >/dev/null || fail "real-baseline: every carried receipt must validate (zero integrity causes)"
jq -e '.owner_deferred == ["#109","#110","#113","#70"]' \
    "$output/real-baseline.json" >/dev/null || fail "real-baseline: owner deferrals must carry #109/#110/#113/#70"
if [[ "${FINAL_AUDIT:-0}" != "1" ]]; then
    expect_outstanding real-baseline "release candidate identity pending"
    expect_outstanding real-baseline "owner authorization to publish not recorded"
fi
expect_outstanding real-baseline "owner-deferred: #70 final native release PR-check rehearsal"
# a deferral or unresolved marker is never a pass: the criteria stay uncovered
expect_cause real-baseline "missing mandatory receipt: 2.4-11: no evidence entry"

# control: removing a carried receipt row re-adds its own missing cause
cp -r "$qual" "$work/qual-row"
jq 'del(.criteria[] | select(.id=="2.4-07"))' "$work/qual-row/phase-2-evidence.json" > "$work/qual-row/ctl.json"
run_real real-remove-row "$work/qual-row/ctl.json" 1 "$PINNED_CATALOGUE_SHA256"
expect_cause real-remove-row "missing mandatory receipt: 2.4-07: no evidence entry"
jq -e '[.causes[] | select(endswith(": no evidence entry"))] | length == '"$((UNCOVERED + 1))"'' \
    "$output/real-remove-row.json" >/dev/null || fail "real-remove-row: expected $((UNCOVERED + 1)) uncovered criteria"

# control: tampering with a REAL receipt file breaks its digest binding
cp -r "$qual" "$work/qual-tamper"
printf 'x' >> "$work/qual-tamper/receipts/2_4-07.json"
run_real real-tamper "$work/qual-tamper/phase-2-evidence.json" 1 "$PINNED_CATALOGUE_SHA256"
expect_cause real-tamper "receipt digest mismatch: 2.4-07: receipts/2_4-07.json"

# control: a study record can never satisfy a required feature receipt
cp -r "$qual" "$work/qual-subst"
jq '(.criteria[] | select(.id=="2.4-07")) = {"id":"2.4-07","kind":"study","issue":"#37","outcome":"supported","report":"receipts/2_4-07.json","report_sha256":"0000000000000000000000000000000000000000000000000000000000000000","report_kind":"study-report"}' \
    "$work/qual-subst/phase-2-evidence.json" > "$work/qual-subst/ctl.json"
run_real real-substitute "$work/qual-subst/ctl.json" 1 "$PINNED_CATALOGUE_SHA256"
expect_cause real-substitute "study substituted for required feature: 2.4-07"

# control: readiness demands the PINNED catalogue digest, not just any copy
run_real real-wrong-pin "$qual/phase-2-evidence.json" 1 "0000000000000000000000000000000000000000000000000000000000000000"
expect_cause real-wrong-pin "authoritative catalogue required for readiness: catalogue digest mismatch"

# control (final-identity fix): a correctly recorded THREE-FIELD identity
# under the matching real catalogue pin produces NO identity mismatch —
# the old comparison iterated the catalogue digest too and failed a
# correct candidate with a spurious "catalogue_sha256 ... recorded None"
cp -r "$qual" "$work/qual-ident"
jq --arg c "$REAL_COMMIT" --arg t "$REAL_TAG" --arg i "$REAL_INVENTORY" \
    '.release_candidate = {"commit": $c, "tag": $t, "inventory_sha256": $i}
     | .owner_authorization = {"approved": false, "decision_ref": ""}' \
    "$work/qual-ident/phase-2-evidence.json" > "$work/qual-ident/ctl.json"
run_real real-identity-positive "$work/qual-ident/ctl.json" 1 "$PINNED_CATALOGUE_SHA256"
jq -e '[.causes[] | select(startswith("release candidate mismatch"))] | length == 0' \
    "$output/real-identity-positive.json" >/dev/null \
    || fail "real-identity-positive: a correct three-field identity must not mismatch"
jq -e '[.causes[] | select(endswith(": no evidence entry"))] | length == '"$UNCOVERED"'' \
    "$output/real-identity-positive.json" >/dev/null \
    || fail "real-identity-positive: uncovered criteria must be unchanged"
grep -q '"owner_authorization": "not-recorded"' "$output/real-identity-positive.json" \
    || fail "real-identity-positive: authorization must stay not-recorded"
grep -q '"publish": false' "$output/real-identity-positive.json" \
    || fail "real-identity-positive: publication must stay gated"
expect_outstanding real-identity-positive "owner authorization to publish not recorded"


for name in real-baseline real-remove-row real-tamper real-substitute real-wrong-pin real-identity-positive; do
    grep -q '"status": "blocked"' "$output/$name.json" || fail "$name: status must be blocked"
    grep -q '"publish": false' "$output/$name.json" || fail "$name: publication must stay gated"
done

# --- staged final audit assertions (inactive until final assembly) ---------
# Run with FINAL_AUDIT=1 FINAL_COMMIT=... FINAL_TAG=... FINAL_INVENTORY=...
# AFTER final assembly has bound the last receipts and recorded the identity
# and the owner authorization. The approved end state keeps the out-of-scope
# measurement criterion 2.4-11 EXPLICITLY UNCOVERED (owner follow-up #109):
# the audit is then blocked BY DESIGN on that single criterion — no owner
# approval is manufactured and no readiness is claimed. Closing #109 is an
# owner decision that deliberately re-parameterizes these assertions.
if [[ "${FINAL_AUDIT:-0}" = "1" ]]; then
    : "${FINAL_COMMIT:?FINAL_AUDIT=1 requires FINAL_COMMIT}"
    : "${FINAL_TAG:?FINAL_AUDIT=1 requires FINAL_TAG}"
    : "${FINAL_INVENTORY:?FINAL_AUDIT=1 requires FINAL_INVENTORY}"
    set +e
    python3 "$checker" --criteria "$real_catalogue" --evidence "$qual/phase-2-evidence.json" \
        --expect-commit "$REAL_COMMIT" --expect-tag "$REAL_TAG" --expect-inventory "$REAL_INVENTORY" \
        --expect-catalogue-digest "$PINNED_CATALOGUE_SHA256" \
        --out "$output/real-final.json" > "$output/real-final.stdout" 2>&1
    final_rc=$?
    set -e
    test "$final_rc" = 1 || fail "real-final: exit $final_rc, expected 1 (blocked by design)"
    jq -e '[.causes[] | select(endswith(": no evidence entry"))] | length == 1' \
        "$output/real-final.json" >/dev/null \
        || fail "real-final: exactly one criterion may remain uncovered"
    expect_cause real-final "missing mandatory receipt: 2.4-11: no evidence entry"
    jq -e '[.causes[] | select(endswith(": no evidence entry") | not)] | length == 0' \
        "$output/real-final.json" >/dev/null \
        || fail "real-final: every carried receipt must still validate (zero integrity causes)"
    jq -e '(.unresolved_criteria | keys) == ["2.4-11"]' "$qual/phase-2-evidence.json" >/dev/null \
        || fail "real-final: the index must carry exactly the approved out-of-scope 2.4-11"
    jq -e '.unresolved_criteria["2.4-11"] | contains("#109")' "$qual/phase-2-evidence.json" >/dev/null \
        || fail "real-final: the 2.4-11 reason must reference the owner follow-up #109"
    jq -e '(.release_candidate.commit == "'"${FINAL_COMMIT}"'") and (.release_candidate.tag == "'"${FINAL_TAG}"'") and (.release_candidate.inventory_sha256 == "'"${FINAL_INVENTORY}"'")' \
        "$output/real-final.json" >/dev/null \
        || fail "real-final: the exact designated identity must be recorded"
    grep -q '"owner_authorization": "not-recorded"' "$output/real-final.json" \
        || fail "real-final: the publication authorization must be honestly NOT-RECORDED (the owner authorized Phase 2 merge work only; no separate release approval exists)"
    expect_outstanding real-final "owner authorization to publish not recorded"
    if grep -q '"owner_authorization": "stale"' "$output/real-final.json"; then
        fail "real-final: no authorization may be recorded by the audit itself"
    fi
    grep -q '"status": "blocked"' "$output/real-final.json" \
        || fail "real-final: the approved end state is blocked BY DESIGN on the uncovered 2.4-11"
    grep -q '"publish": false' "$output/real-final.json" \
        || fail "real-final: publication must stay gated on the owner's separate decision"
    expect_outstanding real-final "owner-deferred: #109 reference-host performance measurements"
    echo "EXIT AUDIT FINAL ASSERTIONS VERIFIED (173 carried, 2.4-11 explicitly uncovered per owner scope #109; publication authorization honestly absent; blocked by design)"
fi

echo "EXIT AUDIT VALIDATOR HARDENED CHECKPOINT VERIFIED (synthetic structural data; readiness non-qualifying)"
echo "EXIT AUDIT REAL PARTIAL INDEX VERIFIED (167 validated receipts, 7 uncovered, blocked; readiness non-qualifying)"
