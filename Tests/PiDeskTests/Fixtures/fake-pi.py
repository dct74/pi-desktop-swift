#!/usr/bin/env python3
"""Minimal stand-in for `pi --mode rpc`: answers every command instantly."""
import json
import sys
import time

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    command = json.loads(line)
    time.sleep(0.0)
    print(json.dumps({
        "type": "response",
        "id": command.get("id"),
        "command": command.get("type"),
        "success": True,
        "data": {"echo": command.get("type"), "ok": True},
    }), flush=True)
