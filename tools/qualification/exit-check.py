#!/usr/bin/env python3
"""Reusable Phase 2 exit evidence validator (issue #58, hardened).

Validates an exit evidence index against the approved criteria index:

- the criteria index is internally consistent (declared counts equal the
  carried rows; unique milestone sections);
- every approved criterion ID is covered exactly once (no missing, no
  duplicate, no unknown ID);
- every FEATURE criterion carries a mandatory receipt that is validated
  for real file identity AND content: the receipt file must exist inside
  the evidence scope, match its recorded SHA-256, parse as JSON, and bind
  to the row's criterion ID, tested revision (or study outcome) and
  declared evidence kind — a row label with a matching digest is not
  enough, and synthetic receipt contents are rejected in a non-synthetic
  index;
- every STUDY criterion carries an outcome and a validated report file;
- the release candidate is compared against the EXACT expected commit,
  tag and inventory digest supplied by the caller;
- the separate owner authorization must be bound to that SAME identity —
  an approval for a different (stale) candidate BLOCKS PUBLICATION while
  the technical side stays complete: it is reported as `stale` in the
  `owner_authorization` field and carried as an outstanding owner-side
  condition, never as a technical cause;
- owner-deferred follow-ups are validated in a single pass (a wrong shape
  or malformed entry is a specific error, never silently empty, never a
  second-iteration crash) and are carried as evidence distinct from
  passes that keep readiness gated;
- a NON-SYNTHETIC index can reach `ready` only with the AUTHORITATIVE
  approved catalogue: exactly the approved criterion IDs and kinds (174),
  eight milestones and fourteen unique investigations, bound to an
  independently pinned catalogue digest — counts of a submitter-provided
  subset are insufficient;
- an explicitly synthetic or incomplete index can NEVER report
  unconditional readiness.

Usage:
    exit-check.py --criteria CRITERIA.json --evidence EVIDENCE.json \
        --expect-commit SHA --expect-tag TAG --expect-inventory DIGEST \
        [--expect-catalogue-digest SHA256] [--out REPORT.json]

Exit codes: 0 = complete and ready (never for synthetic/pending inputs);
1 = blocked or pending (findings recorded); 2 = usage or input error
(distinct diagnostics).
"""

import argparse
import hashlib
import json
import sys
from pathlib import Path

STUDY_OUTCOMES = ("supported", "supported-with-gaps", "blocked")
FEATURE_FIELDS = ("issue", "tested_sha", "command", "receipt")
IDENTITY_FIELDS = ("commit", "tag", "inventory_sha256")
RECEIPT_KINDS = {"feature": "feature-receipt", "study": "study-report"}
# The authoritative approved Phase 2 catalogue shape. A submitter-provided
# subset with relabeled counts can never satisfy these.
AUTHORITATIVE = {"criteria": 174, "milestones": 8, "investigations": 14}


class InputError(Exception):
    pass


def load_index(path, what):
    p = Path(path)
    try:
        text = p.read_text(encoding="utf-8")
    except OSError as exc:
        raise InputError(f"cannot read the {what}: {path}: {exc.strerror or exc}")
    try:
        value = json.loads(text)
    except json.JSONDecodeError as exc:
        raise InputError(f"the {what} is not valid JSON: {path}: {exc}")
    if not isinstance(value, dict):
        raise InputError(f"the {what} must be a JSON object: {path}")
    return value


def file_digest(path):
    try:
        digest = hashlib.sha256()
        with open(path, "rb") as handle:
            for chunk in iter(lambda: handle.read(65536), b""):
                digest.update(chunk)
        return digest.hexdigest()
    except OSError:
        return ""


def in_scope(ref):
    """A receipt reference must stay inside the evidence scope."""
    ref = ref.strip()
    if not ref or ref.startswith("/") or ".." in Path(ref).parts:
        return False
    return True


def criterion_rows(criteria):
    rows = criteria.get("criteria")
    if not isinstance(rows, list) or not rows:
        raise InputError("the criteria index has no criteria list")
    seen = set()
    for row in rows:
        cid = row.get("id") if isinstance(row, dict) else None
        if not isinstance(cid, str) or not cid:
            raise InputError("a criterion entry has no id")
        if cid in seen:
            raise InputError(f"duplicate criterion id in the criteria index: {cid}")
        seen.add(cid)
        if row.get("kind") not in ("feature", "study"):
            raise InputError(f"unknown criterion kind for {cid}: {row.get('kind')!r}")
    declared = criteria.get("criteria_count")
    if isinstance(declared, int) and declared != len(rows):
        raise InputError(f"criteria index declares {declared} criteria but carries {len(rows)}")
    milestones = {row.get("milestone") for row in rows if isinstance(row.get("milestone"), str)}
    declared_m = criteria.get("milestones_count")
    if isinstance(declared_m, int) and declared_m != len(milestones):
        raise InputError(f"criteria index declares {declared_m} milestones but carries {len(milestones)}")
    return rows


def evidence_rows(evidence):
    rows = evidence.get("criteria")
    if not isinstance(rows, list):
        raise InputError("the evidence index has no criteria list")
    for row in rows:
        if not isinstance(row, dict) or not isinstance(row.get("id"), str) or not row.get("id"):
            raise InputError("an evidence entry has no id")
    return rows


def validate_receipt(root, row, cid, kind, causes, synthetic_index):
    """Validate one receipt/report reference: scope, existence, digest,
    and the file's CONTENT binding (criterion, revision/outcome, kind)."""
    field = "receipt" if kind == "feature" else "report"
    ref = row.get(field)
    if not isinstance(ref, str) or not ref.strip():
        causes.append(f"missing mandatory receipt: {cid}: {field} is empty")
        return
    if not in_scope(ref):
        causes.append(f"out-of-scope receipt path: {cid}: {ref}")
        return
    path = root / ref
    # Symlink control: the RESOLVED regular path must stay below the
    # (resolved) evidence root; a link escaping the scope is rejected
    # before any content is read.
    try:
        resolved = path.resolve()
        root_resolved = root.resolve()
        if resolved != root_resolved and root_resolved not in resolved.parents:
            causes.append(f"out-of-scope receipt path: {cid}: {ref} (resolves outside the evidence root)")
            return
    except OSError:
        causes.append(f"out-of-scope receipt path: {cid}: {ref} (cannot be resolved)")
        return
    digest = file_digest(path)
    if digest == "":
        causes.append(f"receipt file missing: {cid}: {ref}")
        return
    recorded = row.get(f"{field}_sha256")
    if not isinstance(recorded, str) or recorded != digest:
        causes.append(f"receipt digest mismatch: {cid}: {ref}")
    declared_kind = row.get(f"{field}_kind")
    if declared_kind != RECEIPT_KINDS[kind]:
        causes.append(
            f"receipt kind mismatch: {cid}: expected {RECEIPT_KINDS[kind]}, got {declared_kind!r}")
    # Content binding: the file itself must name this criterion, this
    # revision (or outcome) and this evidence kind.
    try:
        body = json.loads(path.read_text(encoding="utf-8"))
        if not isinstance(body, dict):
            raise ValueError
    except (OSError, ValueError):
        causes.append(f"receipt content unreadable: {cid}: {ref}")
        return
    if body.get("criterion") != cid:
        causes.append(f"receipt content mismatch: {cid}: receipt is bound to {body.get('criterion')!r}")
    if body.get("evidence_kind") != RECEIPT_KINDS[kind]:
        causes.append(f"receipt content mismatch: {cid}: evidence kind {body.get('evidence_kind')!r}")
    if kind == "feature":
        if body.get("tested_sha") != row.get("tested_sha"):
            causes.append(f"receipt content mismatch: {cid}: tested revision differs")
        if body.get("status") != "pass" or body.get("check_exit") != 0:
            causes.append(f"receipt result mismatch: {cid}: feature receipt must record a pass "
                          f"with a successful check result (status {body.get('status')!r}, "
                          f"check exit {body.get('check_exit')!r})")
    else:
        if body.get("outcome") != row.get("outcome"):
            causes.append(f"receipt content mismatch: {cid}: outcome differs")
    if not synthetic_index and body.get("synthetic") is True:
        causes.append(f"synthetic receipt content in a non-synthetic index: {cid}")


def parse_deferred(evidence, causes):
    """Single-pass owner_deferred validation: a wrong shape or malformed
    entry is a specific error; valid entries are returned once and never
    re-inspected."""
    raw = evidence.get("owner_deferred", [])
    if raw == []:
        return []
    if not isinstance(raw, list):
        causes.append("malformed owner-deferred record: expected a list")
        return []
    valid = []
    for index, entry in enumerate(raw):
        if isinstance(entry, dict) and isinstance(entry.get("issue"), int) \
                and str(entry.get("scope", "")).strip() and str(entry.get("link", "")).strip():
            valid.append(entry)
        else:
            causes.append(f"malformed owner-deferred record: entry {index} lacks issue, scope and link")
    return valid


def check_catalogue(criteria, rows, expected_digest, actual_digest, causes):
    """Non-synthetic readiness requires the authoritative approved
    catalogue: exact ID/kind count, eight milestones, fourteen unique
    investigations, and the independently pinned catalogue digest."""
    if len(rows) != AUTHORITATIVE["criteria"]:
        causes.append(f"authoritative catalogue required for readiness: "
                      f"carries {len(rows)} criteria, the approved catalogue has {AUTHORITATIVE['criteria']}")
    milestones = {row.get("milestone") for row in rows if isinstance(row.get("milestone"), str)}
    if len(milestones) != AUTHORITATIVE["milestones"]:
        causes.append(f"authoritative catalogue required for readiness: "
                      f"carries {len(milestones)} milestones, the approved catalogue has {AUTHORITATIVE['milestones']}")
    investigations = criteria.get("investigations")
    if not isinstance(investigations, list):
        causes.append("authoritative catalogue required for readiness: no investigations list")
        investigations = []
    valid_investigations = []
    for index, inv in enumerate(investigations):
        if not isinstance(inv, dict):
            causes.append(f"authoritative catalogue required for readiness: "
                          f"malformed investigation entry {index}: not an object")
            continue
        name = inv.get("name")
        crits = inv.get("criteria")
        if not isinstance(name, str) or not name.strip():
            causes.append(f"authoritative catalogue required for readiness: "
                          f"malformed investigation entry {index}: missing or empty name")
            continue
        if not isinstance(crits, list) or not all(isinstance(c, str) for c in crits):
            causes.append(f"authoritative catalogue required for readiness: "
                          f"malformed investigation entry {index}: criteria must be a list of ids")
            continue
        valid_investigations.append(inv)
    names = [inv["name"] for inv in valid_investigations]
    if len(set(names)) != len(names):
        causes.append("authoritative catalogue required for readiness: investigations must be unique")
    covered = {}
    for inv in valid_investigations:
        for cid in inv["criteria"]:
            covered[cid] = covered.get(cid, 0) + 1
    study_ids = {row["id"] for row in rows if row.get("kind") == "study"}
    multi = sorted(cid for cid, n in covered.items() if n > 1)
    if multi:
        causes.append(f"authoritative catalogue required for readiness: criteria in multiple investigations: {multi[:3]}")
    missing = sorted(study_ids - set(covered))
    if missing:
        causes.append(f"authoritative catalogue required for readiness: study criteria outside any investigation: {missing[:3]}")
    stray = sorted(set(covered) - study_ids)
    if stray:
        causes.append(f"authoritative catalogue required for readiness: feature criteria inside an investigation: {stray[:3]}")
    if len(set(names)) != AUTHORITATIVE["investigations"] and not any(
            c.startswith("authoritative catalogue required for readiness: malformed investigation")
            for c in causes):
        causes.append(f"authoritative catalogue required for readiness: "
                      f"carries {len(set(names))} investigations, the approved catalogue has {AUTHORITATIVE['investigations']}")
    if not expected_digest:
        causes.append("authoritative catalogue required for readiness: no independently pinned catalogue digest was supplied")
    elif actual_digest != expected_digest:
        causes.append(f"authoritative catalogue required for readiness: catalogue digest mismatch "
                      f"(expected {expected_digest}, computed {actual_digest})")


def check(criteria, evidence, expected, evidence_root, criteria_digest):
    causes = []
    outstanding = []
    approved = {row["id"]: row for row in criterion_rows(criteria)}
    supplied = evidence_rows(evidence)
    synthetic = bool(criteria.get("synthetic")) or bool(evidence.get("synthetic"))

    supplied_by_id = {}
    for row in supplied:
        supplied_by_id.setdefault(row["id"], []).append(row)
    for cid, rows in supplied_by_id.items():
        if len(rows) > 1:
            causes.append(f"duplicate criterion id in evidence: {cid} ({len(rows)} entries)")
    for cid in sorted(approved):
        rows = supplied_by_id.get(cid, [])
        if not rows:
            label = "mandatory receipt" if approved[cid]["kind"] == "feature" else "study record"
            causes.append(f"missing {label}: {cid}: no evidence entry")
            continue
        row = rows[0]
        kind = approved[cid]["kind"]
        if kind == "feature":
            if row.get("kind") == "study":
                causes.append(f"study substituted for required feature: {cid}")
                continue
            for field in FEATURE_FIELDS:
                value = row.get(field)
                if not isinstance(value, str) or not value.strip():
                    causes.append(f"missing mandatory receipt: {cid}: {field} is empty")
            validate_receipt(evidence_root, row, cid, "feature", causes, synthetic)
        else:
            if row.get("kind") not in (None, "study"):
                causes.append(f"study record has wrong kind: {cid}: {row.get('kind')!r}")
                continue
            for field in ("issue", "outcome", "report"):
                value = row.get(field)
                if not isinstance(value, str) or not value.strip():
                    causes.append(f"incomplete study record: {cid}: {field} is empty")
            if row.get("outcome") not in STUDY_OUTCOMES:
                causes.append(f"incomplete study record: {cid}: outcome must be one of {STUDY_OUTCOMES}")
            validate_receipt(evidence_root, row, cid, "study", causes, synthetic)
    for cid in sorted(supplied_by_id):
        if cid not in approved:
            causes.append(f"unknown criterion id: {cid}")

    # --- the exact expected release candidate -----------------------------
    identity = evidence.get("release_candidate")
    identity_recorded = isinstance(identity, dict) and all(
        isinstance(identity.get(f), str) and identity.get(f, "").strip()
        for f in ("commit", "tag", "inventory_sha256"))
    if not identity_recorded:
        pending_reason = ""
        if isinstance(identity, dict):
            pending_reason = str(identity.get("pending_reason", "")).strip()
        outstanding.append("release candidate identity pending"
                           + (f": {pending_reason}" if pending_reason else ""))
    else:
        # The candidate identity is exactly the three recorded fields; the
        # catalogue digest is validated SEPARATELY (check_catalogue) and
        # never participates in this comparison — comparing it here would
        # fail a correctly recorded identity whenever a pin is supplied.
        for field in IDENTITY_FIELDS:
            got = identity.get(field)
            if got != expected[field]:
                causes.append(f"release candidate mismatch: {field} (expected {expected[field]}, recorded {got})")

    # --- the owner authorization, bound to the SAME identity ----------------
    authorization = evidence.get("owner_authorization")
    authorized = isinstance(authorization, dict) and authorization.get("approved") is True \
        and isinstance(authorization.get("decision_ref"), str) and authorization["decision_ref"].strip()
    stale_authorization = False
    if not authorized:
        outstanding.append("owner authorization to publish not recorded")
    elif identity_recorded:
        for field in IDENTITY_FIELDS:
            if authorization.get(field) != identity.get(field):
                stale_authorization = True
                # Owner-side defect, not a technical one: a stale approval
                # blocks PUBLICATION while the technical side stays complete.
                outstanding.append(
                    f"owner authorization is bound to a different candidate: {field} "
                    f"(approval records {authorization.get(field)!r}, candidate is {identity.get(field)!r})")

    # --- owner-deferred follow-ups: single pass, evidence, never passes ----
    deferred = parse_deferred(evidence, causes)
    for entry in deferred:
        outstanding.append(f"owner-deferred: #{entry['issue']} {entry['scope']} "
                           f"({entry['link']}) — distinct from a pass; qualification pending")

    # --- the authoritative catalogue gates NON-SYNTHETIC readiness ----------
    if not synthetic:
        check_catalogue(criteria, list(approved.values()), expected.get("catalogue_sha256"),
                        criteria_digest, causes)

    # --- synthetic indexes can never report unconditional readiness ----------
    if synthetic:
        outstanding.append("synthetic index: unconditional readiness is disabled by construction")

    technical_ready = not causes
    if technical_ready and identity_recorded and authorized and not stale_authorization \
            and not deferred and not synthetic:
        status = "ready"
    elif technical_ready and not stale_authorization:
        status = "pending"
    else:
        status = "blocked"
    return {
        "schema_version": 1,
        "status": status,
        "publish": False,
        "technical_readiness": "complete" if technical_ready else "incomplete",
        "owner_authorization": ("stale" if stale_authorization
                                else "recorded" if authorized else "not-recorded"),
        "owner_deferred": [f"#{entry['issue']}" for entry in deferred],
        "synthetic": synthetic,
        "release_candidate": identity if isinstance(identity, dict) else {},
        "criteria_checked": len(approved),
        "causes": causes,
        "outstanding": outstanding,
        "note": "readiness is non-qualifying until the final criterion receipts, the exact "
                "release candidate identity and the owner authorization are recorded and every "
                "owner-deferred follow-up is closed; non-synthetic readiness additionally "
                "requires the authoritative approved catalogue bound to its pinned digest; "
                "publication stays gated on the owner's separate decision",
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--criteria", required=True)
    parser.add_argument("--evidence", required=True)
    parser.add_argument("--expect-commit", required=True)
    parser.add_argument("--expect-tag", required=True)
    parser.add_argument("--expect-inventory", required=True)
    parser.add_argument("--expect-catalogue-digest")
    parser.add_argument("--out")
    args = parser.parse_args()
    expected = {"commit": args.expect_commit, "tag": args.expect_tag,
                "inventory_sha256": args.expect_inventory,
                "catalogue_sha256": args.expect_catalogue_digest}
    try:
        criteria = load_index(args.criteria, "criteria index")
        evidence = load_index(args.evidence, "evidence index")
        criteria_digest = file_digest(Path(args.criteria))
        if criteria_digest == "":
            raise InputError(f"cannot read the criteria index: {args.criteria}")
        evidence_root = Path(args.evidence).resolve().parent
        report = check(criteria, evidence, expected, evidence_root, criteria_digest)
    except InputError as exc:
        print(json.dumps({"schema_version": 1, "ok": False,
                          "diagnostic": str(exc)}))
        return 2
    text = json.dumps(report, indent=2) + "\n"
    if args.out:
        Path(args.out).write_text(text, encoding="utf-8")
    print(text, end="")
    return 0 if report["status"] == "ready" else 1


if __name__ == "__main__":
    sys.exit(main())
