#!/usr/bin/env python3
"""Stand-in for `pi --mode rpc` that reads commands and never answers."""
import sys
for _ in sys.stdin:
    pass
