#!/usr/bin/env python3
"""Watch check wrapper: bounded delay, then the standalone one-shot verifier.

The delay file lets the acceptance driver make one revision's check slow
without changing the watched inputs. The real work is always the ordinary
one-shot `vialcheck agent collect` invocation whose revision argument the
watcher substituted. Every invocation appends a line to check.log inside the
project so the acceptance can audit what each check actually did.
"""
import os
import subprocess
import sys
import time

def log(message):
    with open(os.path.join(os.getcwd(), "check.log"), "a", encoding="utf-8") as handle:
        handle.write(f"{time.monotonic():12.3f} {message}\n")

def main():
    revision = sys.argv[1]
    try:
        with open("check-delay-ms", encoding="utf-8") as handle:
            delay_ms = int((handle.read().strip() or "0").strip() or "0")
    except OSError:
        delay_ms = 0
    log(f"start rev={revision} delay={delay_ms} cli={os.environ.get('VC_CLI', '')}")
    if delay_ms > 0:
        time.sleep(delay_ms / 1000.0)
    cli = os.environ.get("VC_CLI", "vialcheck")
    proc = subprocess.run(
        [cli, "agent", "collect", ".", "proof-receipts.json", revision],
        capture_output=True, text=True,
    )
    log(f"done rev={revision} rc={proc.returncode} out={len(proc.stdout)}")
    sys.stdout.write(proc.stdout)
    sys.exit(proc.returncode)

main()
