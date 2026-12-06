#!/usr/bin/env python3
"""Direct-run tests for Parklet -> ANY agent session delivery (owner decision 2026-12-03):
a tag maps to a session BY NAME + project; the note is written to a file and a one-line message
with its path is sent through the Agent Bar Send path, only when the agent is idle, retried while
no matching session runs. Fake MCP, fake sessions/send, temp dirs, fixed clock.
Hostile input: only the inert sentinel `$(echo INJECTED)`."""
import json
import os
import sys
import tempfile
from datetime import datetime

HERE = os.path.dirname(os.path.abspath(__file__))
DASH = os.path.dirname(HERE)
sys.path.insert(0, os.path.join(DASH, "server", "lib"))
sys.path.insert(0, HERE)
import app_hook_events as ahe  # noqa: E402
import parklet_chief as pc  # noqa: E402

SENTINEL = "$(echo INJECTED)"
ITEM = "6F1C2D3E-0000-4000-8000-000000000002"
TAG = "project/aptusfit"
fails = []


def check(label, got, want):
    ok = got == want
    if not ok:
        fails.append(f"{label}: got {got!r} want {want!r}")
    print(f"  {'PASS' if ok else 'FAIL'}  {label}")


def local_ts(hour):
    return datetime(2026, 12, 3, hour, 30).timestamp()


class FakeMcp:
    def __init__(self, fail_get=None, fail_comment=None):
        self.note = {"id": ITEM, "title": "Fix the paywall", "createdAt": "2026-12-03T09:00:00Z",
                     "tags": [TAG], "body": f"Line 1\nLine 2 {SENTINEL}\n\n- bullet"}
        self.fail_get, self.fail_comment = fail_get, fail_comment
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
        if name == "get_item" and self.fail_get:
            raise pc.McpError(self.fail_get)
        if name == "add_comment" and self.fail_comment:
            raise pc.McpError(self.fail_comment)
        return self.note if name == "get_item" else {"added": True}


class World:
    def __init__(self, hour=10, running=True, busy=False, reply=None):
        self.tmp = tempfile.mkdtemp()
        self.root = os.path.join(self.tmp, "AptusFit")
        os.makedirs(self.root)
        self.now_ts = local_ts(hour)
        self.mcp = FakeMcp()
        self.sent, self.writes = [], []
        self.reply = reply or {"ok": True, "state": "sent"}
        self.rows = []
        if running:
            self.add_row("aptus-chief", self.root, busy=busy)
        self.svc = pc.Service(os.path.join(self.tmp, "cfg"), lambda: [], lambda n, r: None,
                              lambda n, r, t: {"ok": False}, mcp_factory=self.mcp,
                              find=lambda: "/fake/parklet-mcp", now=lambda: self.now_ts,
                              sessions=lambda: list(self.rows), send=self._send, write_note=self._write)
        self.svc.store.save([{"tag": TAG, "session": "aptus-chief", "project": "aptusfit", "enabled": True}])

    def add_row(self, name, cwd, machine="local", busy=False, row_id=None):
        self.rows.append({"name": name, "cwd": cwd, "machine": machine, "busy": busy,
                          "rowId": row_id or f"row-{len(self.rows)}"})

    def _send(self, row, text):
        self.sent.append((row["rowId"], text))
        return self.reply(row) if callable(self.reply) else self.reply

    def _write(self, row, path, text):
        self.writes.append((row["machine"], path))
        if row["machine"] == "local":
            pc.write_local_file(path, text)

    def deliver(self, tags=(TAG,), name="entry.created"):
        e = {"event": name, "v": 1, "app": "parklet", "eventId": f"evt-{name}",
             "occurredAt": "2026-12-03T09:00:00Z",
             "item": {"id": ITEM, "tags": list(tags), "kind": "note", "origin": "local"},
             "paths": {"library": "/Users/me/lib.sqlite"}}
        if name == "entry.created":
            e["item"]["hasSecrets"] = False
        else:
            e["added"] = [tags[0]]
            e["source"] = "user"
        return self.svc.deliverer().handle_event(ahe.validate(e))

    def rec(self):
        return self.svc.log.get(ITEM, TAG)


print("project key: same folder name on every machine, worktrees fold to their checkout")
for cwd, want in [("/Users/trungluong/01_Project/AptusFit", "aptusfit"),
                  ("/home/ubuntu/01_Project/AptusFit/", "aptusfit"),
                  ("/Users/t/01_Project/AptusFit/.claude/worktrees/fe-paywall", "aptusfit"),
                  ("/Users/t/01_Project/GPT Breeze", "gpt breeze"), ("", ""), (None, "")]:
    check(f"project_key({cwd!r})", pc.project_key(cwd), want)
check("note path under the checkout root",
      pc.note_path("/r/AptusFit/.claude/worktrees/x", "AB/../C"), "/r/AptusFit/.claude/parklet-inbox/AB-..-C.md")

print("idle target: note file + one-line message with its path")
w = World()
res = w.deliver()
check("delivered", [r["result"] for r in res], ["delivered"])
path = os.path.join(w.root, ".claude", "parklet-inbox", f"{ITEM}.md")
check("note file written", os.path.isfile(path), True)
body = open(path).read()
check("file keeps the full multi-line note, sentinel inert", f"Line 1\nLine 2 {SENTINEL}\n\n- bullet" in body, True)
check("one send", len(w.sent), 1)
text = w.sent[0][1]
check("message is one line", "\n" in text or "\r" in text, False)
check("message names the file", path in text, True)
check("message names the title and tag", "Fix the paywall" in text and TAG in text, True)
check("receipt comment", w.mcp.calls[-1], ("add_comment", {"id": ITEM, "body": "Sent to aptus-chief"}))
rec = w.rec()
check("record delivered, note dropped", (rec["state"], "note" in rec), ("delivered", False))
check("dedupe: second event = duplicate", [r["result"] for r in w.deliver(name="item.tags.added")], ["duplicate"])
check("still one send", len(w.sent), 1)

print("target not running: queued, then delivered when a session with that name appears")
w = World(running=False)
res = w.deliver()
check("queued", [r["result"] for r in res], ["queued"])
check("reason says not running", w.rec()["error"], "target not running")
check("nothing sent, nothing written", (w.sent, w.writes), ([], []))
check("note kept for the retry", w.rec()["note"]["title"], "Fix the paywall")
w.svc.retry_pending()
check("retry with nobody there stays queued", w.rec()["state"], "queued")
w.add_row("aptus-chief", "/home/ubuntu/01_Project/AptusFit", machine="oracle", row_id="row-oracle")
w.svc.retry_pending()
check("restarted session (same name, other machine) receives it", (w.rec()["state"], w.sent[0][0]),
      ("delivered", "row-oracle"))
check("remote file written on that machine",
      w.writes, [("oracle", f"/home/ubuntu/01_Project/AptusFit/.claude/parklet-inbox/{ITEM}.md")])
check("get_item called once across retries", [c[0] for c in w.mcp.calls].count("get_item"), 1)

print("name must match AND project must match")
w = World(running=False)
w.add_row("aptus-chief", "/r/OtherProject")
w.add_row("aptus-chief-2", w.root)
w.deliver()
check("no wrong-project / wrong-name send", (w.rec()["state"], w.sent), ("queued", []))

print("busy target is never interrupted: waits until idle")
w = World(busy=True)
w.deliver()
check("busy row skipped before any send", (w.rec()["state"], w.sent), ("queued", []))
check("reason says busy", "busy" in w.rec()["error"], True)
w.rows[0]["busy"] = False
w.reply = {"ok": False, "needsConfirm": True, "reason": "that pane is mid-turn"}
w.svc.retry_pending()
check("fresh read says mid-turn -> still queued, no confirm", (w.rec()["state"], len(w.sent)), ("queued", 1))
w.reply = {"ok": True, "state": "sent"}
w.svc.retry_pending()
check("idle later -> delivered", w.rec()["state"], "delivered")

print("send refused (picker open) -> retried, not failed")
w = World(reply={"ok": False, "error": "refused: a question picker is open"})
w.deliver()
check("refusal keeps it queued with the reason", (w.rec()["state"], "picker" in w.rec()["error"]), ("queued", True))

print("two live sessions with the name: idle one, local first")
w = World(running=False)
w.add_row("aptus-chief", "/home/ubuntu/01_Project/AptusFit", machine="oracle", row_id="r-remote")
w.add_row("aptus-chief", w.root, machine="local", row_id="r-local")
w.deliver()
check("local chosen", w.sent[0][0], "r-local")
w = World(running=False)
w.add_row("aptus-chief", w.root, machine="local", busy=True, row_id="r-busy")
w.add_row("aptus-chief", "/home/ubuntu/01_Project/AptusFit", machine="oracle", row_id="r-idle")
w.deliver()
check("idle one chosen over busy local", [s[0] for s in w.sent], ["r-idle"])

print("quiet hours 00:00-07:00: queued, sends at 07:00")
w = World(hour=3)
w.deliver()
check("no send at 03:30", (w.rec()["state"], w.sent), ("queued", []))
check("reason says quiet hours", "quiet" in w.rec()["error"], True)
w.now_ts = local_ts(7)
w.svc.retry_pending()
check("sent at 07:30", w.rec()["state"], "delivered")

print("bounds: age and queue size")
w = World(running=False)
w.deliver()
w.now_ts += pc.QUEUE_MAX_AGE_SEC + 1
w.svc.retry_pending()
check("expired -> failed", (w.rec()["state"], "expired" in w.rec()["error"]), ("failed", True))
check("expired drops the stored note", "note" in w.rec(), False)
w = World(running=False)
for i in range(pc.QUEUE_MAX):
    w.svc.log.put({"itemId": f"x{i}", "tag": TAG, "chief": "aptus-chief", "state": "queued", "at": w.now_ts,
                   "createdAt": w.now_ts, "error": "target not running", "woke": False, "inboxWritten": False})
res = w.deliver()
check("queue full -> failed, not stored", (res[0]["result"], "queue full" in res[0]["reason"]), ("failed", True))

print("receipt / read failures")
w = World()
w.mcp.fail_comment = "not own entry"
w.deliver()
check("receipt failure -> failed but sent (never re-sent)", (w.rec()["state"], w.rec()["inboxWritten"]),
      ("failed", True))
w.mcp.fail_comment = None
check("no re-delivery", ([r["result"] for r in w.deliver(name="item.tags.added")], len(w.sent)), (["duplicate"], 1))
w = World()
w.mcp.fail_get = "AI access off"
check("read failure -> failed", w.deliver()[0]["result"], "failed")
w.mcp.fail_get = None
check("next event retries a never-sent failure", w.deliver(name="item.tags.added")[0]["result"], "delivered")

print("write failure on the target machine -> queued, retried")
w = World()
w._write = lambda row, path, text: (_ for _ in ()).throw(OSError("disk full"))
w.svc.write_note = w._write
w.deliver()
check("write failure keeps it queued, nothing sent", (w.rec()["state"], w.sent), ("queued", []))

print("mapping API: sessions + legacy chiefs")
w = World()
w.add_row("zz-worker", "/home/ubuntu/01_Project/jevdump", machine="oracle")
w.add_row("zz-worker", "/Users/t/01_Project/jevdump/.claude/worktrees/a", machine="local")


def call(method, path, body=None):
    return w.svc.handle(method, path, (lambda: json.dumps(body).encode()), False, "127.0.0.1", "application/json")


reply, status = call("GET", pc.PREFIX)
check("GET lists every session once by (name, project)",
      [(s["name"], s["project"], s["machines"]) for s in reply["sessions"]],
      [("aptus-chief", "aptusfit", ["local"]), ("zz-worker", "jevdump", ["local", "oracle"])])
check("mapping status: running", reply["targets"][TAG], {"running": True})
good = {"tag": "project/x", "session": "zz-worker", "project": "jevdump", "enabled": True}
check("PUT session mapping", call("PUT", pc.PREFIX, {"mappings": [good]})[1], 200)
check("PUT a session that is not running is allowed (it may start later)",
      call("PUT", pc.PREFIX, {"mappings": [dict(good, session="later-chief")]})[1], 200)
for label, m in [("empty session", dict(good, session="")), ("newline in name", dict(good, session="a\nb")),
                 ("empty project", dict(good, project="")), ("slash in project", dict(good, project="a/b")),
                 ("both kinds", dict(good, chief="c")), ("long name", dict(good, session="x" * 201))]:
    check(f"PUT {label} -> 400", call("PUT", pc.PREFIX, {"mappings": [m]})[1], 400)
call("PUT", pc.PREFIX, {"mappings": [dict(good, session="later-chief")]})
check("not-running mapping shows it", call("GET", pc.PREFIX)[0]["targets"]["project/x"], {"running": False})
check("suggestion for an unmapped *chief* session",
      [s for s in call("GET", pc.PREFIX)[0]["suggestions"] if s.get("session")],
      [{"tag": "project/aptusfit", "session": "aptus-chief", "project": "aptusfit", "enabled": False}])

print("legacy chief mapping (Digital) keeps working through the repo inbox")
w = World()
legacy_repo = os.path.join(w.tmp, "digital")
os.makedirs(legacy_repo)
w.svc.chiefs = lambda: [{"name": "Digital", "repo": legacy_repo}]
w.svc.store.save([{"tag": "project/digital", "chief": "Digital", "repo": legacy_repo, "enabled": True}])
check("legacy mapping still validates", call("PUT", pc.PREFIX, {"mappings": w.svc.store.load()})[1], 200)
res = w.deliver(tags=("project/digital",))
check("legacy delivered to the chief inbox", [r["result"] for r in res], ["delivered"])
check("legacy inbox file", len(os.listdir(os.path.join(legacy_repo, ".claude", "chief-inbox", "pending"))), 1)
check("legacy never uses the session send", w.sent, [])

print("/test on a session mapping: harmless file + one-line message now")
w = World()
reply, _ = call("POST", pc.PREFIX + "/test", {"tag": TAG})
check("test ok", reply, {"ok": True, "error": None})
check("test sent one line naming a test file", ("\n" in w.sent[0][1], "parklet-inbox/test.md" in w.sent[0][1]),
      (False, True))
check("test does not read Parklet", w.mcp.calls, [])
w = World(running=False)
check("test with target not running", call("POST", pc.PREFIX + "/test", {"tag": TAG})[0],
      {"ok": False, "error": "target not running"})
w = World(busy=True)
check("test on a busy target refuses, nothing sent", (call("POST", pc.PREFIX + "/test", {"tag": TAG})[0]["ok"], w.sent),
      (False, []))

print("recent row carries the project for sessions")
w = World(running=False)
w.deliver()
r = w.svc.get()["recent"][0]
check("recent", {k: r[k] for k in ("chief", "project", "state", "error")},
      {"chief": "aptus-chief", "project": "aptusfit", "state": "queued", "error": "target not running"})

if fails:
    print(f"\n{len(fails)} FAILED:")
    for f in fails:
        print("  " + f)
    sys.exit(1)
print("\nall passed")
