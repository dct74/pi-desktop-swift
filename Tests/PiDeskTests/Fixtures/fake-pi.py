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
    data = {"echo": command.get("type"), "ok": True}
    if command.get("type") == "get_commands":
        data["commands"] = [
            {"name": "review", "description": "Review the diff", "source": "prompt",
             "sourceInfo": {"path": "/tmp/prompts/review.md"}},
            {"name": "deploy", "description": "Ship it", "source": "extension",
             "sourceInfo": {"path": "/tmp/ext/deploy.js"}},
            {"name": "skill:creatorskill", "description": "Write a skill", "source": "skill",
             "sourceInfo": {"path": "/tmp/skills/creatorskill"}},
        ]
    print(json.dumps({
        "type": "response",
        "id": command.get("id"),
        "command": command.get("type"),
        "success": True,
        "data": data,
    }), flush=True)
