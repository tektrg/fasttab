#!/usr/bin/env python3
"""Direct-run tests for re-sending SKIPPED Parklet notes (owner decision 2026-12-04):
- PUT that newly maps / re-enables a tag re-delivers that tag's skipped records from the last
  3 days, in the background (the PUT answers first), through the normal delivery path.
- POST /api/parklet-chiefs/resend {itemId, tag}: re-delivers one skipped record now, or a clear
  error when nothing is mapped. No-op when the record is no longer skipped.
Fake MCP, fake sessions/send, temp dirs, fixed clock. Hostile input: only `$(echo INJECTED)`."""
import json
import os
import sys
import tempfile
import threading
from datetime import datetime

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "server", "lib"))
import app_hook_events as ahe  # noqa: E402
import parklet_chief as pc  # noqa: E402

SENTINEL = "$(echo INJECTED)"
ITEM = "6F1C2D3E-0000-4000-8000-000000000003"
ITEM2 = "6F1C2D3E-0000-4000-8000-000000000004"
TAG = "project/aptusfit"
MAP = {"tag": TAG, "session": "aptus-chief", "project": "aptusfit", "enabled": True}
fails = []


def check(label, got, want):
    ok = got == want
    if not ok:
        fails.append(f"{label}: got {got!r} want {want!r}")
    print(f"  {'PASS' if ok else 'FAIL'}  {label}")


class FakeMcp:
    def __init__(self):
        self.missing = set()
        self.calls = []

    def __call__(self, helper):
        return self

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False

    def list_tools(self):
        return ["get_item", "add_comment", "list_tags"]

    def call(self, name, args):
        self.calls.append((name, args))
        if name == "get_item":
            if args["id"] in self.missing:
                raise pc.McpError("item not found")
            return {"id": args["id"], "title": f"Note {SENTINEL}", "tags": [TAG], "body": "body"}
        return {"added": True}


class World:
    def __init__(self):
        self.tmp = tempfile.mkdtemp()
        self.root = os.path.join(self.tmp, "AptusFit")
        os.makedirs(self.root)
        self.now_ts = datetime(2026, 12, 4, 10, 30).timestamp()
        self.mcp = FakeMcp()
        self.sent = []
        self.jobs = []  # background jobs captured, run by hand
        self.rows = [{"name": "aptus-chief", "cwd": self.root, "machine": "local", "busy": False, "rowId": "r0"}]
        self.svc = pc.Service(os.path.join(self.tmp, "cfg"), lambda: [], lambda n, r: None,
                              lambda n, r, t: {"ok": False}, mcp_factory=self.mcp,
                              find=lambda: "/fake/parklet-mcp", now=lambda: self.now_ts,
                              sessions=lambda: list(self.rows), send=self._send,
                              write_note=lambda row, path, text: pc.write_local_file(path, text),
                              spawn=self.jobs.append)

    def _send(self, row, text):
        self.sent.append(text)
        return {"ok": True}

    def event(self, item=ITEM, tags=(TAG,)):
        e = {"event": "entry.created", "v": 1, "app": "parklet", "eventId": "evt",
             "occurredAt": "2026-12-04T09:00:00Z",
             "item": {"id": item, "tags": list(tags), "kind": "note", "origin": "local", "hasSecrets": False},
             "paths": {"library": "/x/lib.sqlite"}}
        return self.svc.deliverer().handle_event(ahe.validate(e))

    def call(self, method, path, body=None):
        return self.svc.handle(method, path, (lambda: json.dumps(body).encode()), False, "127.0.0.1",
                               "application/json")

    def put(self, mappings):
        return self.call("PUT", pc.PREFIX, {"mappings": mappings})

    def run_jobs(self):
        jobs, self.jobs[:] = list(self.jobs), []
        for j in jobs:
            j()

    def state(self, item=ITEM, tag=TAG):
        return (self.svc.log.get(item, tag) or {}).get("state")


print("auto: newly mapped tag re-delivers its skipped notes, in the background")
w = World()
w.event()
w.event(item=ITEM2)
check("both skipped", (w.state(), w.state(ITEM2)), ("skipped", "skipped"))
reply, status = w.put([MAP])
check("PUT answers ok before any delivery", (status, reply["ok"], w.sent), (200, True, []))
check("one background job queued", len(w.jobs), 1)
w.run_jobs()
check("both delivered", (w.state(), w.state(ITEM2)), ("delivered", "delivered"))
check("two sends", len(w.sent), 2)
check("receipt comments", sum(1 for n, _ in w.mcp.calls if n == "add_comment"), 2)
w.put([MAP])
check("PUT with no change: no job", len(w.jobs), 0)

print("auto: re-enabling a disabled mapping re-delivers; disabled stays skipped")
w = World()
w.put([MAP | {"enabled": False}])
w.run_jobs()
w.event()
check("skipped while disabled", w.state(), "skipped")
w.put([MAP | {"enabled": False}])
check("still disabled: no job", len(w.jobs), 0)
w.put([MAP])
w.run_jobs()
check("re-enabled -> delivered", w.state(), "delivered")

print("auto: skips older than 3 days are ignored")
w = World()
w.event()
w.now_ts += 3 * 86400 + 60
w.put([MAP])
w.run_jobs()
check("old skip untouched", (w.state(), w.sent), ("skipped", []))

print("auto: mapping deleted while the job runs -> remaining notes stay skipped")
w = World()
w.event()
w.event(item=ITEM2)
w.put([MAP])
orig = w._send


def send_then_unmap(row, text):
    w.svc.store.save([])
    return orig(row, text)


w.svc.send = send_then_unmap
w.run_jobs()
check("first delivered, second left skipped", sorted([w.state(), w.state(ITEM2)]), ["delivered", "skipped"])

print("auto: note deleted in Parklet -> failed with a reason")
w = World()
w.event()
w.mcp.missing.add(ITEM)
w.put([MAP])
w.run_jobs()
rec = w.svc.log.get(ITEM, TAG)
check("failed, reason says it could not be read", (rec["state"], "could not read the note" in rec["error"]),
      ("failed", True))

print("auto: the background job never raises")
w = World()
w.event()
w.put([MAP])
w.svc.sessions = lambda: 1 / 0
try:
    w.run_jobs()
    check("no exception", True, True)
except Exception as e:  # noqa: BLE001
    check("no exception", repr(e), None)

print("button: resend with no mapping -> clear error, record unchanged")
w = World()
w.event()
reply, status = w.call("POST", pc.PREFIX + "/resend", {"itemId": ITEM, "tag": TAG})
check("not ok, says no mapping", (status, reply["ok"], "no mapping" in (reply["error"] or "").lower()), (200, False, True))
check("still skipped", w.state(), "skipped")
w.svc.store.save([MAP | {"enabled": False}])
reply, _ = w.call("POST", pc.PREFIX + "/resend", {"itemId": ITEM, "tag": TAG})
check("disabled mapping -> says disabled", (reply["ok"], "disabled" in (reply["error"] or "")), (False, True))

print("button: resend with a mapping delivers, even older than 3 days")
w.now_ts += 5 * 86400
w.svc.store.save([MAP])
reply, _ = w.call("POST", pc.PREFIX + "/resend", {"itemId": ITEM, "tag": TAG})
check("ok, delivered", (reply["ok"], reply.get("state"), w.state()), (True, "delivered", "delivered"))
reply, _ = w.call("POST", pc.PREFIX + "/resend", {"itemId": ITEM, "tag": TAG})
check("second press = no-op, no second send", (reply["ok"], reply.get("state"), len(w.sent)), (True, "delivered", 1))

print("button: target not running -> queued (normal path), reply says so")
w = World()
w.rows = []
w.event()
w.svc.store.save([MAP])
reply, _ = w.call("POST", pc.PREFIX + "/resend", {"itemId": ITEM, "tag": TAG})
check("queued with reason", (reply["ok"], reply.get("state"), reply.get("error")), (True, "queued", "target not running"))

print("button: double press concurrently = single flight")
w = World()
w.event()
w.svc.store.save([MAP])
gate = threading.Event()
orig = w._send


def slow_send(row, text):
    gate.wait(2)
    return orig(row, text)


w.svc.send = slow_send
replies = []
ts = [threading.Thread(target=lambda: replies.append(w.call("POST", pc.PREFIX + "/resend",
                                                             {"itemId": ITEM, "tag": TAG})[0])) for _ in range(2)]
for t in ts:
    t.start()
gate.set()
for t in ts:
    t.join(5)
check("one send", len(w.sent), 1)
check("both replies ok", [r["ok"] for r in replies], [True, True])

print("button: bad input and unknown record")
w = World()
for body in (None, {}, {"itemId": ITEM}, {"itemId": 5, "tag": TAG}, {"itemId": ITEM, "tag": " "}, {"itemId": ITEM, "tag": "!!!"}):
    reply, status = w.call("POST", pc.PREFIX + "/resend", body)
    check(f"bad body {body!r} -> 400", (status, reply["ok"]), (400, False))
reply, status = w.call("POST", pc.PREFIX + "/resend", {"itemId": ITEM, "tag": TAG})
check("unknown record -> clear error", (reply["ok"], "no skipped" in (reply["error"] or "").lower()), (False, True))

if fails:
    print(f"\n{len(fails)} FAILED:")
    for f in fails:
        print("  " + f)
    sys.exit(1)
print("\nall passed")
