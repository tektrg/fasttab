#!/usr/bin/env python3
"""POST /api/mdly/webhook (server/lib/mdly_webhook.py).

SAFETY: no pane is ever touched — resolve/send are fakes. Hostile values use
an inert sentinel only."""
import json
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
_tmp = tempfile.mkdtemp(prefix="mdly-webhook-test-")
TOKEN_FILE = os.path.join(_tmp, "tok")
os.environ["AGENT_DASHBOARD_MDLY_TOKEN_FILE"] = TOKEN_FILE
os.environ["CHIEF_DASHBOARD_CONFIG_HOME"] = os.path.join(_tmp, "config")
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "server", "lib"))
import mdly_webhook as m  # noqa: E402

fails = []
SENTINEL = "$(echo INJECTED)"


def check(label, got, want):
    ok = got == want
    if not ok:
        fails.append(f"{label}: got {got!r} want {want!r}")
    print(f"  {'PASS' if ok else 'FAIL'}  {label}")


def prop(**over):
    p = {"version": 2, "type": "agent.property_changed", "field": "review",
         "from": "needs-review", "to": "changes-requested", "path": "/n/plan.md",
         "eventsFile": "/n/.mdly/agent-hook/plan.events.jsonl",
         "agent": {"machine": "Pro", "meta": {"herdrPaneId": "w2:p1"}}}
    p.update(over)
    return p


def post(payload, resolve=lambda p: ("row-1", None), auth=None, host="127.0.0.1",
         remote=False, path=m.PATH):
    sent = []
    raw = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
    reply = m.handle_post(path, lambda: raw, remote, host, auth, resolve,
                          lambda r, t: sent.append((r, t)) or {"ok": True, "state": "message sent"})
    return reply, sent


print("routing + auth")
check("other path -> None", post(prop(), path="/x")[0], None)
check("remote listener 403", post(prop(), remote=True)[0][1], 403)
check("non-loopback 403", post(prop(), host="10.0.0.2")[0][1], 403)
with open(TOKEN_FILE, "w") as f:
    f.write("SENTINEL-TOKEN\n")
check("token set, none given 401", post(prop())[0][1], 401)
check("token wrong 401", post(prop(), auth="Bearer nope")[0][1], 401)
check("token right 200", post(prop(), auth="Bearer SENTINEL-TOKEN")[0][1], 200)
os.remove(TOKEN_FILE)

print("validation")
check("bad json 400", post(b"{nope")[0][1], 400)
check("array 400", post([1])[0][1], 400)
check("bad type 400", post(prop(type="x"))[0][1], 400)
check("no path 400", post(prop(path=""))[0][1], 400)
check("huge 400", post(b" " * (m.MAX_BODY_BYTES + 1))[0][1], 400)

print("messages")
(r, st), sent = post(prop())
check("property delivered", (st, r["delivered"], sent[0][0]), (200, True, "row-1"))
check("property text", sent[0][1],
      "[mdly] review of /n/plan.md changed needs-review -> changes-requested. Read comments "
      "via mdly MCP (list_threads path=/n/plan.md); events: /n/.mdly/agent-hook/plan.events.jsonl")
(r, st), sent = post({"type": "agent.send", "changes": 3, "comments": 2, "path": "/n/a.md",
                      "eventsFile": "/n/e.jsonl", "agent": None})
check("send text", sent[0][1], "[mdly] human sent 3 edits / 2 comments on /n/a.md; events: /n/e.jsonl")

print("untrusted values")
(r, st), sent = post(prop(path=f"/n/{SENTINEL}\n\x1b[2Jrm.md", to="x\r\nEnter", field="a" * 500))
t = sent[0][1]
check("sentinel kept literally", SENTINEL in t, True)
check("no control chars", any(ord(c) < 32 or c == "\x7f" for c in t), False)
check("field capped", "a" * 41 in t, False)
check("bogus counts -> 0", m.compose({"type": "agent.send", "path": "p", "changes": "9; x",
                                      "comments": True}).startswith("[mdly] human sent 0 edits / 0"), True)

print("target resolution")
agents = [{"paneId": "w2:p1", "id": "a"}, {"paneId": "oracle:w9", "id": "b"}, {"paneId": "w5", "id": "c"}]
rid = lambda a: a["id"]  # noqa: E731
check("local pane", m.match_row(agents, m.pane_keys(prop(), {}), rid), ("a", None))
remote = prop(agent={"machine": "oracle", "meta": {"herdrPaneId": "w9"}})
check("remote pane via machine", m.match_row(agents, m.pane_keys(remote, {"oracle": {}}), rid), ("b", None))
check("unknown machine not guessed", m.match_row(agents, m.pane_keys(remote, {}), rid)[0], None)
check("no meta", m.match_row(agents, m.pane_keys(prop(agent=None), {}), rid)[0], None)
check("hostile pane id ignored", m.pane_keys(prop(agent={"meta": {"herdrPaneId": "w1\nx"}}), {}), [])
check("ambiguous", m.match_row(agents + [{"paneId": "w5", "id": "d"}], ["w5"], rid)[0], None)
(r, st), sent = post(prop(), resolve=lambda p: (None, "no live agent on that pane"))
check("no target -> 202 undelivered", (st, r["delivered"], sent), (202, False, []))
reply = m.handle_post(m.PATH, lambda: json.dumps(prop()).encode(), False, "127.0.0.1", None,
                      lambda p: ("row-1", None), lambda r, t: {"ok": False, "error": "not a Claude pane"})
check("refused send -> 202", (reply[1], reply[0]["delivered"], reply[0]["reason"]),
      (202, False, "not a Claude pane"))

print(f"\n{'FAIL' if fails else 'OK'}: {len(fails)} failure(s)")
for f in fails:
    print("  " + f)
sys.exit(1 if fails else 0)
