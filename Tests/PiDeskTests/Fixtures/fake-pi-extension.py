#!/usr/bin/env python3
"""Fake pi that asks one confirm dialog and reports the answer back."""
import json
import sys

state = {"confirmed": None, "value": None, "responses": 0}
first = True

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    record = json.loads(line)
    kind = record.get("type")

    if kind == "extension_ui_response":
        state["confirmed"] = record.get("confirmed")
        state["value"] = record.get("value")
        state["responses"] += 1
        print(json.dumps({"type": "extension_ui_response_acked", "id": record.get("id")}), flush=True)
        continue

    if first:
        first = False
        print(json.dumps({
            "type": "extension_ui_request",
            "id": "dlg-1",
            "method": "confirm",
            "title": "Proceed?",
            "message": "The extension wants confirmation.",
            "timeout": 30000,
        }), flush=True)

    print(json.dumps({
        "type": "response",
        "id": record.get("id"),
        "command": kind,
        "success": True,
        "data": {
            "confirmed": state["confirmed"],
            "value": state["value"],
            "responded": state["responses"] > 0,
        },
    }), flush=True)
