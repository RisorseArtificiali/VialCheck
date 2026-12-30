import argparse
import sys
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("readme")
parser.add_argument("--break", dest="break_example", action="store_true")
args = parser.parse_args()

lines = Path(args.readme).read_text().splitlines(keepends=True)

matches = []
i = 0
while i < len(lines):
    if lines[i].strip() == "## Example":
        j = i + 1
        while j < len(lines) and not lines[j].strip().startswith("## "):
            j += 1
        k = i + 1
        in_fence = False
        opening_line = None
        body_start = None
        while k < j:
            stripped = lines[k].strip()
            if not in_fence and stripped.startswith("```"):
                opening_line = lines[k]
                body_start = k + 1
                in_fence = True
                k += 1
                continue
            if in_fence and stripped == "```":
                if opening_line.strip() == "```sh":
                    body = lines[body_start:k]
                    if any(l.strip().startswith("vialcheck validate wasm") for l in body):
                        matches.append((body_start, k))
                in_fence = False
                opening_line = None
                body_start = None
                k += 1
                continue
            k += 1
        i = j
    else:
        i += 1

if len(matches) != 1:
    sys.exit(f"expected exactly one matching example block, found {len(matches)}")

body_start, end_index = matches[0]

if args.break_example:
    lines[body_start:body_start] = ["printf \"%s\\n\" README_CONTROL_RAN\n", "false\n"]
    sys.stdout.write("".join(lines))
else:
    sys.stdout.write("".join(lines[body_start:end_index]))
