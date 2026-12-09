#!/usr/bin/env python3
"""Direct-run tests for Parklet -> chief delivery (server/lib/parklet_chief.py) and the
parklet-to-chief plugin (plugins/parklet-to-chief). Fake MCP, temp dirs, fixed clock.
Hostile input: only the inert sentinel `$(echo INJECTED)`."""
import hashlib
import json
import os
import stat
import subprocess
import sys
import tempfile
from datetime import datetime

HERE = os.path.dirname(os.path.abspath(__file__))
DASH = os.path.dirname(HERE)
sys.path.insert(0, os.path.join(DASH, "server", "lib"))
import app_hook_events as ahe  # noqa: E402
import parklet_chief as pc  # noqa: E402

SENTINEL = "$(echo INJECTED)"
ITEM = "6F1C2D3E-0000-4000-8000-000000000001"
fails = []


def check(label, got, want):
    ok = got == want
    if not ok:
        fails.append(f"{label}: got {got!r} want {want!r}")
    print(f"  {'PASS' if ok else 'FAIL'}  {label}")


def local_ts(hour):
    return datetime(2026, 12, 1, hour, 30).timestamp()  # local time (tz=None everywhere)


class FakeMcp:
    def __init__(self, note=None, fail_get=None, fail_comment=None, tools=("get_item", "add_comment", "list_tags"),
                 fail_probe=None):
        self.note = note or {"id": ITEM, "title": "Ship the thing", "createdAt": "2026-12-01T09:00:00Z",
                             "tags": ["project/aptusfit", "todo"], "body": f"Full text line 1\nline 2 {SENTINEL}"}
        self.fail_get, self.fail_comment, self.tools, self.fail_probe = fail_get, fail_comment, tools, fail_probe
        self.calls = []

    def __call__(self, helper):
        return self

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False

    def list_tools(self):
        return list(self.tools)

    def call(self, name, args):
        self.calls.append((name, args))
        if name == "get_item" and self.fail_get:
            raise pc.McpError(self.fail_get)
        if name == "add_comment" and self.fail_comment:
            raise pc.McpError(self.fail_comment)
        if name == "list_tags" and self.fail_probe:
            raise pc.McpError(self.fail_probe)
        return self.note if name == "get_item" else {"added": True}


class World:
    def __init__(self, activity="idle", hour=10, mcp=None, helper="/fake/parklet-mcp", enabled=True):
        self.tmp = tempfile.mkdtemp()
        self.repo = os.path.join(self.tmp, "AptusFit")
        os.makedirs(self.repo)
        self.config = os.path.join(self.tmp, "cfg")
        self.activity, self.now_ts = activity, local_ts(hour)
        self.mcp = mcp or FakeMcp()
        self.wakes = []
        self.roster = [{"name": "aptus-chief", "repo": self.repo}]
        self.svc = pc.Service(self.config, lambda: self.roster, lambda n, r: self.activity, self._wake,
                              mcp_factory=self.mcp, find=lambda: helper, now=lambda: self.now_ts)
        self.svc.store.save([{"tag": "project/aptusfit", "chief": "aptus-chief", "repo": self.repo,
                              "enabled": enabled}])

    def _wake(self, name, repo, text):
        self.wakes.append((name, repo, text))
        return {"ok": True}

    def inbox(self):
        d = os.path.join(self.repo, ".claude", "chief-inbox", "pending")
        files = sorted(os.listdir(d)) if os.path.isdir(d) else []
        return [(f, json.load(open(os.path.join(d, f)))) for f in files]

    def deliver(self, event):
        return self.svc.deliverer().handle_event(event)


def ev(name, tags, item_id=ITEM):
    e = {"event": name, "v": 1, "app": "parklet", "eventId": f"evt-{name}", "occurredAt": "2026-12-01T09:00:00Z",
         "item": {"id": item_id, "tags": tags, "kind": "note", "origin": "local"},
         "paths": {"library": "/Users/me/lib.sqlite"}}
    if name == "entry.created":
        e["item"]["hasSecrets"] = False
    else:
        e["added"] = [tags[0]]
        e["source"] = "user"
    return ahe.validate(e)


print("both events, mapped and unmapped tags")
for name in ("entry.created", "item.tags.added"):
    w = World()
    res = w.deliver(ev(name, ["project/aptusfit", "todo"]))
    check(f"{name}: mapped -> delivered, unmapped todo -> skipped", [(r["tag"], r["result"]) for r in res],
          [("project/aptusfit", "delivered"), ("todo", "skipped")])
    check(f"{name}: one inbox file", len(w.inbox()), 1)
    w2 = World()
    res = w2.deliver(ev(name, ["project/other"]))
    check(f"{name}: unmapped -> skipped", [r["result"] for r in res], ["skipped"])
    check(f"{name}: unmapped -> no inbox, no MCP", (len(w2.inbox()), w2.mcp.calls), (0, []))
w = World(enabled=False)
check("disabled mapping skipped", [r["result"] for r in w.deliver(ev("entry.created", ["project/aptusfit"]))],
      ["skipped"])
check("any unmapped tag -> skipped (2026-12-09)", [r["result"] for r in World().deliver(ev("entry.created", ["todo"]))],
      ["skipped"])
check("untagged note = nothing", World().deliver(ev("entry.created", [])), [])

print("a skipped note leaves a visible record (never a silent drop)")
w = World()
w.deliver(ev("entry.created", ["project/parklet", "todo"]))
rows = w.svc.get()["recent"]
check("unmapped tags -> one skipped row each", sorted((r["tag"], r["state"]) for r in rows),
      [("project/parklet", "skipped"), ("todo", "skipped")])
rows = [r for r in rows if r["tag"] == "project/parklet"]
check("skip reason names the tag", "project/parklet" in (rows[0]["error"] or "") and "mapping" in rows[0]["error"], True)
w.deliver(ev("item.tags.added", ["project/parklet"]))
check("repeat skip = still one row per tag", len(w.svc.get()["recent"]), 2)
w.svc.store.save([{"tag": "project/parklet", "chief": "aptus-chief", "repo": w.repo, "enabled": True}])
check("skipped note delivers once a mapping exists",
      [r["result"] for r in w.deliver(ev("item.tags.added", ["project/parklet"]))], ["delivered"])
check("row is now delivered (todo stays skipped)", sorted((r["tag"], r["state"]) for r in w.svc.get()["recent"]),
      [("project/parklet", "delivered"), ("todo", "skipped")])
w = World(enabled=False)
w.deliver(ev("entry.created", ["project/aptusfit"]))
check("disabled mapping -> skipped row says disabled",
      [(r["state"], "disabled" in (r["error"] or "")) for r in w.svc.get()["recent"]], [("skipped", True)])

print("dedupe across both events")
w = World()
w.deliver(ev("entry.created", ["project/aptusfit"]))
res = w.deliver(ev("item.tags.added", ["project/aptusfit"]))
check("second event = duplicate", [r["result"] for r in res], ["duplicate"])
check("still one inbox file", len(w.inbox()), 1)
check("get_item called once", [c[0] for c in w.mcp.calls].count("get_item"), 1)
w.svc.log.put(dict(w.svc.log.get(ITEM, "project/aptusfit"), state="queued"))
check("stale queued never re-runs", [r["result"] for r in w.deliver(ev("entry.created", ["project/aptusfit"]))],
      ["duplicate"])
mode = stat.S_IMODE(os.stat(os.path.join(w.config, pc.DELIVERIES_FILE)).st_mode)
check("deliveries file 0600", oct(mode), oct(0o600))
check("mappings file 0600", oct(stat.S_IMODE(os.stat(os.path.join(w.config, pc.MAPPINGS_FILE)).st_mode)), oct(0o600))
w.now_ts += pc.KEEP_SEC + 10
w.svc.log.put({"itemId": "other", "tag": "project/x", "chief": "c", "state": "delivered", "at": w.now_ts})
check("records older than 90 days pruned", w.svc.log.get(ITEM, "project/aptusfit"), None)

print("failed read retries; inbox untouched")
mcp = FakeMcp(fail_get="Parklet AI access is off")
w = World(mcp=mcp)
res = w.deliver(ev("entry.created", ["project/aptusfit"]))
check("get_item failure -> failed", [r["result"] for r in res], ["failed"])
check("no inbox on read failure", len(w.inbox()), 0)
mcp.fail_get = None
check("next event retries a never-written failure",
      [r["result"] for r in w.deliver(ev("item.tags.added", ["project/aptusfit"]))], ["delivered"])

print("inbox format + full text")
w = World()
w.deliver(ev("entry.created", ["project/aptusfit", "todo"]))
name, entry = w.inbox()[0]
check("file name shape", name.endswith(".json") and name[:8] == "20261201", True)
check("keys", sorted(entry), ["from", "message", "postedAt"])
check("from=parklet", entry["from"], "parklet")
msg = entry["message"]
for part in ("Title: Ship the thing", "Date: 2026-12-01T09:00:00Z", "Tags: project/aptusfit, todo",
             "Full text line 1\nline 2 " + SENTINEL):
    check(f"message has {part[:20]!r}", part in msg, True)
check("sentinel kept inert", "INJECTED" in msg and SENTINEL in msg, True)

print("wake rule")
for activity, hour, want in [("idle", 10, 1), ("sleeping", 10, 1), ("busy", 10, 0), ("waiting", 10, 0),
                             (None, 10, 0), ("idle", 0, 0), ("idle", 6, 0), ("sleeping", 3, 0), ("idle", 7, 1)]:
    w = World(activity=activity, hour=hour)
    res = w.deliver(ev("entry.created", ["project/aptusfit"]))
    check(f"{activity} at {hour:02d}:30 -> wakes={want}", (len(w.wakes), res[0]["woke"]), (want, bool(want)))
    check(f"{activity} at {hour:02d}:30 inbox still written", len(w.inbox()), 1)
w = World()
w.deliver(ev("entry.created", ["project/aptusfit"]))
check("wake text one line", "\n" in w.wakes[0][2], False)

print("receipt")
w = World()
w.deliver(ev("entry.created", ["project/aptusfit"]))
check("add_comment body", w.mcp.calls[-1], ("add_comment", {"id": ITEM, "body": "Sent to aptus-chief"}))
check("state delivered", w.svc.log.get(ITEM, "project/aptusfit")["state"], "delivered")
w = World(mcp=FakeMcp(fail_comment="not own entry"))
res = w.deliver(ev("entry.created", ["project/aptusfit"]))
rec = w.svc.log.get(ITEM, "project/aptusfit")
check("receipt failure -> failed + error", (rec["state"], "receipt" in rec["error"]), ("failed", True))
w.mcp.fail_comment = None
check("receipt failure never re-delivers",
      [r["result"] for r in w.deliver(ev("item.tags.added", ["project/aptusfit"]))], ["duplicate"])
check("one inbox file after receipt failure", len(w.inbox()), 1)

print("chief gone / helper missing")
w = World()
w.roster = []
res = w.deliver(ev("entry.created", ["project/aptusfit"]))
check("gone chief -> failed, no crash", (res[0]["result"], "gone" in res[0]["reason"]), ("failed", True))
w = World(helper=None)
check("no helper -> failed", w.deliver(ev("entry.created", ["project/aptusfit"]))[0]["result"], "failed")

print("mapping API")
w = World()


def put(body):
    return w.svc.handle("PUT", pc.PREFIX, lambda: json.dumps(body).encode(), False, "127.0.0.1",
                        "application/json")


good = {"tag": "project/aptusfit", "chief": "aptus-chief", "repo": w.repo, "enabled": True}
check("valid PUT", put({"mappings": [good]})[1], 200)
check("repo filled from roster", put({"mappings": [{"tag": "project/a", "chief": "aptus-chief"}]})[0]["mappings"][0]["repo"],
      w.repo)
for label, body in [("duplicate tag", [good, good]), ("unknown chief", [dict(good, chief="nobody")]),
                    ("bad enabled", [dict(good, enabled="yes")]), ("unknown key", [dict(good, x=1)])]:
    reply, status = put({"mappings": body})
    check(f"PUT {label} -> 400", (status, reply["ok"]), (400, False))
check("not a list -> 400", put({"mappings": "x"})[1], 400)
check("remote listener refused", w.svc.handle("GET", pc.PREFIX, None, True, "127.0.0.1")[1], 403)
check("non-loopback refused", w.svc.handle("GET", pc.PREFIX, None, False, "10.0.0.5")[1], 403)
check("PUT needs JSON content type",
      w.svc.handle("PUT", pc.PREFIX, lambda: b"{}", False, "127.0.0.1", "text/plain")[1], 400)
check("other paths untouched", w.svc.handle("GET", "/api/state", None, False, "127.0.0.1"), None)

print("GET: suggestions, chiefs, recent, parkletReady")
w = World()
other = os.path.join(w.tmp, "GPT Breeze")
w.roster.append({"name": "breeze-chief", "repo": other})
reply, status = w.svc.handle("GET", pc.PREFIX, None, False, "127.0.0.1")
check("GET 200", status, 200)
check("suggest unmapped chief", reply["suggestions"],
      [{"tag": "project/gpt-breeze", "chief": "breeze-chief", "repo": other, "enabled": False}])
check("chiefs list", [c["name"] for c in reply["chiefs"]], ["aptus-chief", "breeze-chief"])
check("parkletReady with fake helper", (reply["parkletReady"], reply["parkletProblem"]), (True, None))
w.deliver(ev("entry.created", ["project/aptusfit"]))
recent = w.svc.get()["recent"]
check("recent row", {k: recent[0][k] for k in ("itemId", "tag", "chief", "state", "woke")},
      {"itemId": ITEM, "tag": "project/aptusfit", "chief": "aptus-chief", "state": "delivered", "woke": True})
check("recent keys", sorted(recent[0]), ["at", "chief", "error", "itemId", "project", "state", "tag", "woke"])
w = World(helper=None)
r = w.svc.get()
check("parkletReady false when helper missing", (r["parkletReady"], "not found" in r["parkletProblem"]), (False, True))
w = World(mcp=FakeMcp(fail_probe="AI access is off in Parklet"))
r = w.svc.get()
check("parkletReady false when gated", (r["parkletReady"], "off" in r["parkletProblem"]), (False, True))
check("find_helper env override", pc.find_helper({"PARKLET_MCP_PATH": "/x"}, exists=lambda p: p == "/x"), "/x")
check("find_helper none", pc.find_helper({}, exists=lambda p: False), None)

print("/test endpoint")
w = World()


def post(path, body):
    return w.svc.handle("POST", path, lambda: json.dumps(body).encode(), False, "127.0.0.1", "application/json")


reply, _ = post(pc.PREFIX + "/test", {"tag": "project/aptusfit"})
check("test ok", reply, {"ok": True, "error": None})
check("test wrote one harmless message", (len(w.inbox()), w.inbox()[0][1]["from"]), (1, "parklet"))
check("test does not read Parklet", w.mcp.calls, [])
check("test unknown tag", post(pc.PREFIX + "/test", {"tag": "project/none"})[0]["ok"], False)

print("/deliver endpoint")
w = World()
reply, status = post(pc.PREFIX + "/deliver", ev("entry.created", ["project/aptusfit"]))
check("deliver 200 delivered", (status, [r["result"] for r in reply["results"]]), (200, ["delivered"]))
check("deliver validates event", post(pc.PREFIX + "/deliver", {"event": "nope"})[1], 400)

print("plugin manifest + forwarder")
pdir = os.path.join(DASH, "plugins", "parklet-to-chief")
cfg = tempfile.mkdtemp()
env = dict(os.environ, THEINDIE_CONFIG_DIR=cfg)
subprocess.run([sys.executable, os.path.join(DASH, "scripts", "install-parklet-to-chief.py"), "--enable"],
               env=env, check=True, capture_output=True)
check("installed plugin is a valid spec manifest",
      ahe._manifest(os.path.join(cfg, "plugins", "parklet-to-chief"), "parklet-to-chief") is not None, True)
check("enabled for both events",
      [[t[0] for t in ahe.targets(e, cfg)] for e in ("entry.created", "item.tags.added")],
      [["parklet-to-chief"], ["parklet-to-chief"]])
sha = hashlib.sha256(open(os.path.join(pdir, "plugin.json"), "rb").read()).hexdigest()
check("approval hash recorded", json.load(open(os.path.join(cfg, "plugins-enabled.json")))["enabled"]
      ["parklet-to-chief"]["sha256"], sha)
out = subprocess.run([os.path.join(pdir, "forward.py")], input=json.dumps(ev("entry.created", ["todo"])).encode(),
                     capture_output=True, env=dict(os.environ, CHIEF_DASHBOARD_PORT="1"))
check("forwarder sends any tagged event (tries the dashboard)", (out.returncode, b"unreachable" in out.stderr), (1, True))
out = subprocess.run([os.path.join(pdir, "forward.py")], input=json.dumps(ev("entry.created", [])).encode(),
                     capture_output=True, env=dict(os.environ, CHIEF_DASHBOARD_PORT="1"))
check("forwarder skips untagged events (no network)", out.returncode, 0)
out = subprocess.run([os.path.join(pdir, "forward.py")],
                     input=json.dumps(ev("entry.created", ["project/aptusfit"])).encode(),
                     capture_output=True, env=dict(os.environ, CHIEF_DASHBOARD_PORT="1"))
check("forwarder fails loudly when dashboard is down", (out.returncode, b"unreachable" in out.stderr), (1, True))

print("any Parklet tag can be mapped (2026-12-09: the project/ prefix rule is gone)")
w = World()
cases = [("ideas", "ideas"), ("  Ideas ", "ideas"), ("project/Aptus", "project/aptus"),
         ("Bảo hiểm / TBI", "bao-hiem/tbi"), ("Đọc sách", "doc-sach"), ("C++ & Swift", "c-swift"),
         ("a_b", "a-b"), ("project/" + SENTINEL, "project/echo-injected")]
good = dict(good, repo=w.repo)
for raw, want in cases:
    reply, status = put({"mappings": [dict(good, tag=raw)]})
    check(f"PUT tag {raw!r} -> stored as {want!r}", (status, reply.get("mappings", [{}])[0].get("tag")), (200, want))
for label, raw in [("empty", ""), ("whitespace", "   "), ("only slashes", " / "), ("no letters", "!!!"),
                   ("emoji segment", "reading/🚀"), ("non-Latin letters", "中文"), ("too long", "a" * 101),
                   ("not a string", 5)]:
    reply, status = put({"mappings": [dict(good, tag=raw)]})
    check(f"PUT {label} tag -> 400", (status, reply["ok"]), (400, False))
    check(f"PUT {label}: no project/ wording", "project/" in (reply.get("error") or ""), False)
reply, status = put({"mappings": [good, dict(good, tag="Ideas"), dict(good, tag="ideas ")]})
check("PUT same tag after normalizing -> 400", (status, "twice" in reply.get("error", "")), (400, True))

w = World()
w.svc.store.save([{"tag": "project/aptusfit", "chief": "aptus-chief", "repo": w.repo, "enabled": True},
                  {"tag": "ideas", "chief": "aptus-chief", "repo": w.repo, "enabled": True}])
res = w.deliver(ev("entry.created", ["project/aptusfit", "ideas", "todo"]))
check("note delivered once per mapped tag, any tag", sorted((r["tag"], r["result"]) for r in res),
      [("ideas", "delivered"), ("project/aptusfit", "delivered"), ("todo", "skipped")])
check("two inbox files", len(w.inbox()), 2)
check("unmapped non-project tag: a skipped Recent row", sorted((r["tag"], r["state"]) for r in w.svc.get()["recent"]),
      [("ideas", "delivered"), ("project/aptusfit", "delivered"), ("todo", "skipped")])
check("dedupe per (item, tag) unchanged", [r["result"] for r in w.deliver(ev("item.tags.added", ["ideas"]))],
      ["duplicate"])
w = World()
res = w.deliver(ev("entry.created", ["todo", "project/zz-new"]))
check("unmapped: every tag leaves a skipped row", [(r["tag"], r["result"]) for r in res],
      [("todo", "skipped"), ("project/zz-new", "skipped")])

print("Recent: skipped rows never push delivered/queued/failed rows out")
w = World()
w.deliver(ev("entry.created", ["project/aptusfit"]))
for i in range(30):
    w.now_ts += 1
    w.deliver(ev("entry.created", [f"tag-{i}"], item_id=f"skip-{i}"))
recent = w.svc.get()["recent"]
others = [r for r in recent if r["state"] != "skipped"]
skips = [r for r in recent if r["state"] == "skipped"]
check("the old delivered row is still in Recent", [(r["tag"], r["state"]) for r in others],
      [("project/aptusfit", "delivered")])
check("skipped rows capped separately (newest 20)", (len(skips), skips[0]["tag"]), (pc.RECENT_LIMIT, "tag-29"))
check("Recent stays newest first", [r["at"] for r in recent] == sorted((r["at"] for r in recent), reverse=True), True)

w = World()
jobs = []
w.svc.spawn = jobs.append
w.svc.store.save([{"tag": "ideas", "chief": "aptus-chief", "repo": w.repo, "enabled": False}])
check("disabled non-project mapping -> skipped row", [r["result"] for r in w.deliver(ev("entry.created", ["ideas"]))],
      ["skipped"])
reply, status = put({"mappings": [{"tag": "Ideas", "chief": "aptus-chief", "repo": w.repo, "enabled": True}]})
check("enable it -> background re-send scheduled", (status, len(jobs)), (200, 1))
jobs[0]()
check("auto re-send works for a non-project tag", (w.svc.log.get(ITEM, "ideas")["state"], len(w.inbox())),
      ("delivered", 1))
post_resend = lambda body: w.svc.handle("POST", pc.PREFIX + "/resend", lambda: json.dumps(body).encode(), False,
                                        "127.0.0.1", "application/json")
reply, status = post_resend({"itemId": "nope", "tag": "ideas"})
check("resend accepts any tag (200, nothing to send)", (status, reply["ok"]), (200, False))
reply, status = post_resend({"itemId": "nope", "tag": "  "})
check("resend: empty tag -> 400 without project/ wording", (status, "project/" in reply.get("error", "")), (400, False))

if fails:
    print(f"\n{len(fails)} FAILED:")
    for f in fails:
        print("  " + f)
    sys.exit(1)
print("\nall passed")
