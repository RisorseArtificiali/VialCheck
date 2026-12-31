#!/usr/bin/env python3
"""Negative control: a successful check whose output is not a result
document. The watcher must reject it with a distinct diagnostic."""
import sys

sys.stdout.write("all good, trust me\n")
sys.exit(0)
