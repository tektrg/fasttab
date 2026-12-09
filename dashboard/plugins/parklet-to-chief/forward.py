#!/usr/bin/env python3
"""parklet-to-chief plugin: forward a Parklet event (stdin JSON) to the agent dashboard.

The dashboard does the work (dashboard/server/lib/parklet_chief.py): it owns the dedupe lock and
knows each chief's live state, which a short-lived plugin process cannot. This script only skips
untagged events and POSTs the rest to the loopback dashboard (any tag may be mapped; the dashboard
decides). Exit 1 = failed run
(logged by the host in ~/.config/theindie/logs/plugin-runs.jsonl). Stdlib only.
"""
import json
import os
import sys
import urllib.error
import urllib.request


def main():
    raw = sys.stdin.buffer.read()
    try:
        event = json.loads(raw)
    except ValueError:
        print("parklet-to-chief: stdin is not JSON", file=sys.stderr)
        return 1
    tags = ((event.get("item") or {}).get("tags") or []) if isinstance(event, dict) else []
    if not any(isinstance(t, str) and t.strip() for t in tags):
        return 0
    port = os.environ.get("CHIEF_DASHBOARD_PORT") or "4711"
    req = urllib.request.Request(f"http://127.0.0.1:{port}/api/parklet-chiefs/deliver", data=raw,
                                 headers={"Content-Type": "application/json"}, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=80) as resp:
            reply = json.loads(resp.read() or b"{}")
    except (urllib.error.URLError, OSError, ValueError) as e:
        print(f"parklet-to-chief: dashboard unreachable on :{port}: {e}", file=sys.stderr)
        return 1
    failed = [r for r in reply.get("results") or [] if r.get("result") == "failed"]
    for r in failed:
        print(f"parklet-to-chief: {r.get('tag')}: {r.get('reason')}", file=sys.stderr)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
