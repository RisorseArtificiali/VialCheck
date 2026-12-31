#!/usr/bin/env python3
"""Check the representative rollback anchor in decoded WASM."""

from pathlib import Path
import re
import sys


def main():
    decoded = Path(sys.argv[1]).read_text()
    decoded = re.sub(r";;[^\n]*", "", decoded)
    compact = " ".join(decoded.split())
    expected = "(i32.eq (local.get $tag) (i32.const 7)) (then (local.get $available))"
    if expected not in compact:
        print("rollback tag 7 does not preserve the available value", file=sys.stderr)
        return 1
    print("decoded rollback tag 7 preserves the available value")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
