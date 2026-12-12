#!/usr/bin/env python3
"""POST /api/session/draft through handle_session_action (server wiring for
draft_actions.py): row resolution, guards, single-flight, audit row.
Herdr is faked at `_pane_run_raw`; never a real pane or the live board.
Run: python3 dashboard/tests/test_draft_endpoint.py
"""
import importlib.util
import json
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
os.environ.setdefault("CHIEF_DASHBOARD_CONFIG_HOME", tempfile.mkdtemp(prefix="draft-ep-cfg-"))
os.environ.setdefault("CHIEF_DASHBOARD_STATE_HOME", tempfile.mkdtemp(prefix="draft-ep-state-"))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "server", "lib"))
_spec = importlib.util.spec_from_file_location(
    "chief_dashboard_server", os.path.join(HERE, "..", "server", "chief-dashboard-server.py"))
_srv = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_srv)

import classify_pane  # noqa: E402

CASES = {c["name"]: c["ansi"] for c in json.load(open(os.path.join(HERE, "fixtures", "draft-screens.json"),
                                                       encoding="utf-8"))}
SHORT, EMPTY = CASES["short-draft-idle"], CASES["empty-input"]
ROW = "sess-draft"
fails = []


def check(label, got, want):
    ok = got == want
    print(("PASS " if ok else "FAIL ") + label + ("" if ok else f": got {got!r} want {want!r}"))
    if not ok:
        fails.append(label)


class Fake:
    def __init__(self, ansi_screens):
        self.ansi = list(ansi_screens)
        self.calls = []

    def run(self, args, machine="local", timeout=15):
        self.calls.append((machine, list(args)))
        if args[:2] == ["pane", "read"]:
            # Plain reads see the current screen; each ANSI read advances it.
            screen = self.ansi.pop(0) if "--ansi" in args and len(self.ansi) > 1 else self.ansi[0]
            lines = screen if "--ansi" in args else [classify_pane._plain(l) for l in screen]
            return "\n".join(lines)
        return ""

    def keys(self):
        return [a[3:] for _m, a in self.calls if a[:2] == ["pane", "send-keys"]]


def install(fake, **agent_kw):
    agent = {"paneId": "w9:p1", "label": "probe", "agentSession": ROW, "hookState": "idle",
             "source": "herdr", "agentKind": "claude", "messageVia": "pane"}
    agent.update(agent_kw)
    _srv._pane_run_raw = fake.run
    _srv.time.sleep = lambda *a, **k: None
    _srv.draft_actions.SETTLE_SEC = 0.0
    _srv.get_full_state = lambda: {"computed": {"agents": [agent]}, "feeds": {}}
    logged = []
    _srv.STORE.log_session_action = lambda *a, **k: logged.append((a, k))
    return logged


BODY = {"rowId": ROW, "actor": "po", "mode": "submit", "draft": "draft typed while working"}

fake = Fake([SHORT, EMPTY])
logged = install(fake)
r = _srv.handle_session_action("draft", dict(BODY))
check("submit ok", (r.get("ok"), r.get("state")), (True, "sent"))
check("submit pressed Enter once", fake.keys(), [["enter"]])
check("audited as a sent message", [(a[1], k.get("status"), k.get("text")) for a, k in logged],
      [("message", "sent", "draft typed while working")])

fake = Fake([SHORT])
install(fake, hookState="working")
r = _srv.handle_session_action("draft", dict(BODY))
check("hook says working -> refused before any read", (r.get("typed"), fake.calls), (False, []))

fake = Fake([SHORT])
install(fake)
r = _srv.handle_session_action("draft", dict(BODY, mode="explode"))
check("bad mode refused", (r.get("ok"), fake.calls), (False, []))
r = _srv.handle_session_action("draft", dict(BODY, actor="chief"))
check("only the owner (po) may send", (r.get("ok"), fake.calls), (False, []))
r = _srv.handle_session_action("draft", dict(BODY, rowId="nope"))
check("unknown row refused", "not live" in (r.get("error") or ""), True)

fake = Fake([SHORT])
install(fake, agentKind="codex", source="herdr")
_srv.message_gate.is_tui_row = (lambda orig: (lambda a: a.get("agentKind") == "codex" or orig(a)))(
    _srv.message_gate.is_tui_row)
r = _srv.handle_session_action("draft", dict(BODY))
check("non-Claude pane refused", (r.get("ok"), fake.calls), (False, []))

fake = Fake([SHORT])
install(fake)
lock = _srv._compact_jobs().row_lock(ROW)
lock.acquire()
try:
    r = _srv.handle_session_action("draft", dict(BODY))
finally:
    lock.release()
check("single-flight: a send in progress -> refused, nothing read",
      (r.get("ok"), "in progress" in (r.get("error") or ""), fake.calls), (False, True, []))

# Send message must not type into a box that holds the owner's draft: the
# text would be joined to it and both submitted as one message.
fake = Fake([SHORT])
install(fake)
r = _srv.handle_session_action("message", {"rowId": ROW, "actor": "po", "text": "hello", "confirm": True})
check("Send message refused while a draft sits in the box",
      (r.get("ok"), r.get("typed"), "unsent draft" in (r.get("error") or ""), fake.keys()), (False, False, True, []))
sugg = CASES["prompt-suggestion"]
fake = Fake([sugg, sugg])
install(fake)
r = _srv.handle_session_action("message", {"rowId": ROW, "actor": "po", "text": "hello", "confirm": True})
check("a dim suggestion does not block Send message", "unsent draft" in (r.get("error") or ""), False)

print(f"\n{len(fails)} failure(s)" if fails else "\nall passed")
sys.exit(1 if fails else 0)
