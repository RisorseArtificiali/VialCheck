#!/usr/bin/env bash
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../../.." && pwd)
out=${1:-$(mktemp -d)}
mode=${2:-full}
mkdir -p "$out"
out=$(cd -- "$out" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
unset PYTHONOPTIMIZE

python3 - "$root" "$work" "$out" <<'PYTHON'
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile

root, work, out = map(Path, sys.argv[1:])
source = root / "packaging/release/rehearsal.py"
spec = importlib.util.spec_from_file_location("rehearsal", source)
sys.dont_write_bytecode = True
rehearsal = importlib.util.module_from_spec(spec)
spec.loader.exec_module(rehearsal)
version = "0.9.0-rehearsal"
revision = "a" * 40
pristine = work / "synthetic"
pristine.mkdir()
approval_path = Path("approval/release-approval.json")
report_path = Path("deep-checks/report.json")
(pristine / approval_path.parent).mkdir()
(pristine / report_path.parent).mkdir()
archive = pristine / f"vialcheck-{version}-linux-x86_64.tar.gz"

def write_archive(path, embedded_version):
    data = f"{embedded_version}\n".encode()
    member = tarfile.TarInfo(f"{archive.name.removesuffix('.tar.gz')}/VERSION")
    member.size = len(data)
    with tarfile.open(path, "w:gz") as package:
        package.addfile(member, io.BytesIO(data))

write_archive(archive, version)
digest = rehearsal.sha256(archive)
checksum = Path(archive.name + ".sha256")
(pristine / checksum).write_text(f"{digest}  {archive.name}\n")
inventory = {
    "revision": revision, "version": version,
    "artifacts": [{"kind": "native-linux", "status": "present", "path": archive.name,
                   "sha256": digest, "bytes": archive.stat().st_size}] + [
        {"kind": kind, "status": "unavailable", "reason": "synthetic control fixture"}
        for kind in rehearsal.ARTIFACT_KINDS if kind != "native-linux"
    ],
}
rehearsal.write_json(pristine / "inventory.json", inventory)
log = pristine / "deep-checks/synthetic.log"
log.write_text("synthetic successful gate receipt\n")
report = {
    "revision": revision, "version": version,
    "checks": [{"gate": gate, "status": "pass", "exit": 0, "command": ["synthetic", gate],
                "receipt": log.name, "receipt_sha256": rehearsal.sha256(log)}
               for gate in rehearsal.GATES],
}
rehearsal.write_json(pristine / report_path, report)
approval = {"approver": "synthetic reviewer", "decision": "approved",
            "revision": revision, "version": version}
rehearsal.write_json(pristine / approval_path, approval)


def write_report(directory, transform):
    path = directory / report_path
    data = json.loads(path.read_text())
    transform(data)
    rehearsal.write_json(path, data)


def write_approval(directory, transform):
    path = directory / approval_path
    data = json.loads(path.read_text())
    transform(data)
    rehearsal.write_json(path, data)


def rename_archive(directory):
    old = directory / archive.name
    new = directory / "vialcheck-wrong-linux-x86_64.tar.gz"
    old.rename(new)
    (directory / checksum).rename(Path(str(new) + ".sha256"))
    index = directory / "inventory.json"
    data = json.loads(index.read_text())
    data["artifacts"][0]["path"] = new.name
    rehearsal.write_json(index, data)


def substitute_archive_content(directory):
    path = directory / archive.name
    write_archive(path, "synthetic-other-version")
    actual_sha = rehearsal.sha256(path)
    (directory / checksum).write_text(f"{actual_sha}  {path.name}\n")
    index = directory / "inventory.json"
    data = json.loads(index.read_text())
    data["artifacts"][0].update(sha256=actual_sha, bytes=path.stat().st_size)
    rehearsal.write_json(index, data)


def expect(name, mutate, cause=None, outstanding=None):
    target = work / name
    shutil.copytree(pristine, target)
    if mutate:
        mutate(target)
    files = [p for p in target.rglob("*") if p.is_file()]
    original = {p: hashlib.sha256(p.read_bytes()).digest() for p in files}
    command = ["bash", str(root / "packaging/release/verify.sh"), str(target), revision, version]
    result = subprocess.run(command, capture_output=True, text=True, check=True)
    parsed = json.loads(result.stdout)
    assert parsed["publish"] is False, parsed
    assert parsed["status"] == ("blocked" if cause else "ready-dry-run"), (name, parsed)
    assert parsed["qualification_complete"] is False, parsed
    if cause:
        assert cause in parsed["causes"], (name, cause, parsed)
    if outstanding:
        assert outstanding in parsed["outstanding"], (name, outstanding, parsed)
    assert all(hashlib.sha256(path.read_bytes()).digest() == sha for path, sha in original.items()), name
    previous = (target / "decision.json").read_bytes()
    subprocess.run(command, stdout=subprocess.DEVNULL, check=True)
    assert (target / "decision.json").read_bytes() == previous, name
    rehearsal.write_json(out / f"control-{name}.json", parsed)
    print(f"control {name}: {parsed['status']}")


expect("matching", None, outstanding="artifact:portable")
expect("no-approval", lambda d: (d / approval_path).unlink(), "approval:absent")
expect("stale-approval", lambda d: write_approval(d, lambda a: a.update(revision="b"*40)),
       "approval:revision-mismatch")
expect("stale-approval-version", lambda d: write_approval(d, lambda a: a.update(version="old")),
       "approval:version-mismatch")
expect("null-approval", lambda d: rehearsal.write_json(d / approval_path, None), "input:malformed-approval")
expect("array-approval", lambda d: rehearsal.write_json(d / approval_path, []), "input:malformed-approval")
expect("incomplete-approval", lambda d: write_approval(d, lambda a: a.pop("version")),
       "input:incomplete-approval-record")
expect("not-approved", lambda d: write_approval(d, lambda a: a.update(decision="refused")),
       "approval:not-approved")
expect("missing-checksum", lambda d: (d / checksum).unlink(), "input:missing-checksum:native-linux")
expect("empty-checksum", lambda d: (d / checksum).write_text(""), "input:empty-checksum:native-linux")
expect("bad-checksum", lambda d: (d / checksum).write_text("0"*64+"  "+archive.name+"\n"),
       "input:archive-checksum-mismatch:native-linux")
expect("wrong-version", rename_archive, "input:misversioned-archive:vialcheck-wrong-linux-x86_64.tar.gz")
expect("wrong-embedded-version", substitute_archive_content, "inventory:embedded-artifact-identity-mismatch:native-linux")
expect("null-report", lambda d: rehearsal.write_json(d / report_path, None), "input:malformed-deep-check-json")
expect("array-report", lambda d: rehearsal.write_json(d / report_path, []), "input:malformed-deep-check-json")
expect("broken-json", lambda d: (d / report_path).write_text("["), "input:malformed-deep-check-json")
expect("null-check-list", lambda d: write_report(d, lambda r: r.update(checks=None)),
       "input:malformed-check-list")
expect("nonobject-check", lambda d: write_report(d, lambda r: r["checks"].append("native")),
       "input:incomplete-status-record:unnamed-or-unknown")
expect("partial-check", lambda d: write_report(d, lambda r: r["checks"][0].pop("exit")),
       "input:incomplete-status-record:policy")
expect("missing-gate", lambda d: write_report(d, lambda r: r["checks"].pop(0)), "missing-mandatory:policy")
expect("duplicate-gate", lambda d: write_report(d, lambda r: r["checks"].append(r["checks"][0])),
       "input:duplicate-status-record:policy")
expect("failed-gate", lambda d: write_report(d, lambda r: r["checks"][0].update(status="fail", exit=1)),
       "failed-mandatory:policy")
expect("stale-report", lambda d: write_report(d, lambda r: r.update(revision="b"*40)),
       "input:report-revision-mismatch")
expect("changed-receipt", lambda d: (d / "deep-checks/synthetic.log").write_text("changed\n"),
       "input:unbound-check-receipt:policy")
expect("unavailable-gate", lambda d: write_report(d, lambda r: r["checks"][0].update(
       status="unavailable", reason="synthetic missing prerequisite")), outstanding="policy")

for name in ("release.yml", "deep-checks.yml"):
    text = (root / ".github/workflows" / name).read_text()
    assert "workflow_dispatch:" in text and "ref: ${{ inputs.revision }}" in text, name
    assert "CANDIDATE_REVISION: ${{ inputs.revision }}" in text and "CANDIDATE_VERSION:" in text, name
    assert "schedule:" not in "\n".join(line for line in text.splitlines() if not line.lstrip().startswith("#"))
    assert "contents: write" not in text and "git push" not in text, name
    assert "packaging/release/rehearsal.py" in text, name
text = (root / ".github/workflows/release.yml").read_text()
assert "release-approval" in text and "Publication is intentionally inert" in text
print("RELEASE DECISION CONTROLS VERIFIED")
PYTHON

if [ "$mode" = decision-only ]; then exit 0; fi
test "$mode" = full
revision=$(git -C "$root" rev-parse HEAD)
version=0.9.0-rehearsal
rehearsal=$(mktemp -d "$out/measured.XXXXXX")
python3 "$root/packaging/release/rehearsal.py" rehearse "$rehearsal" "$revision" "$version"

python3 - "$rehearsal" "$revision" "$version" <<'PYTHON'
import json
from pathlib import Path
import sys

directory, revision, version = Path(sys.argv[1]), sys.argv[2], sys.argv[3]
report = json.loads((directory / "deep-checks/report.json").read_text())
decision = json.loads((directory / "decision.json").read_text())
assert report["revision"] == decision["revision"] == revision
assert report["version"] == decision["version"] == version
assert decision["publish"] is False and decision["status"] == "blocked"
assert "approval:absent" in decision["causes"]
checks = {check["gate"]: check for check in report["checks"]}
for gate, check in checks.items():
    if check["status"] == "fail":
        assert f"failed-mandatory:{gate}" in decision["causes"], (gate, decision)
    if check["status"] == "unavailable":
        assert gate in decision["outstanding"], (gate, decision)
tools = checks["tools"]
if tools["status"] != "unavailable":
    assert len(tools["command"]) == 5, tools
    assert all(Path(path).is_absolute() for path in tools["command"][2:]), tools
print("Measured rehearsal receipts retained:", directory)
PYTHON

echo "RELEASE REHEARSAL ACCEPTANCE VERIFIED"
