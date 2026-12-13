#!/usr/bin/env python3
"""Send suggestion / Edit & send (POST /api/session/draft {suggested: true},
draft_actions.submit_suggestion / edit_and_send) and their server wiring.

Keys verified 2026-12-13 on a throwaway Claude Code pane (fixtures
draft-screens.json `suggestion-*`): Enter on the empty box does NOT send the
dim suggestion; Tab (or →) fills it in as plain text, then Enter sends it;
typing replaces the suggestion (no clearing). Never a ctrl+c here.
Herdr is faked; never a real pane.
Run: python3 dashboard/tests/test_suggestion_actions.py
"""
import importlib.util
import json
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
os.environ.setdefault("CHIEF_DASHBOARD_CONFIG_HOME", tempfile.mkdtemp(prefix="sugg-act-cfg-"))
os.environ.setdefault("CHIEF_DASHBOARD_STATE_HOME", tempfile.mkdtemp(prefix="sugg-act-state-"))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "server", "lib"))

import classify_pane  # noqa: E402
import draft_actions as da  # noqa: E402

CASES = {c["name"]: c["ansi"] for c in json.load(open(os.path.join(HERE, "fixtures", "draft-screens.json"),
                                                       encoding="utf-8"))}
SUGG = CASES["suggestion-after-turn"]          # dim "run the test", box otherwise empty
FILLED = CASES["suggestion-filled-by-tab"]     # "run the test" typed (after Tab)
TYPED_X = CASES["typed-over-suggestion"]       # "x" typed over it
TRY = CASES["placeholder-try-hint"]
WORKING = CASES["draft-while-working"]
PICKER = CASES["question-open-draft-in-picker"]
SEEN = "run the test"
fails = []


def check(label, got, want):
    ok = got == want
    print(("PASS " if ok else "FAIL ") + label + ("" if ok else f": got {got!r} want {want!r}"))
    if not ok:
        fails.append(label)


def box_with(screen, text):
    """`screen` with the live box's input row replaced by typed `text`."""
    out = list(screen)
    i = max(k for k, l in enumerate(out) if classify_pane._plain(l).startswith("❯"))
    out[i] = "❯\xa0" + text
    return out


def drained(screen):
    """After Enter: the box is empty (no suggestion yet), the turn started."""
    out = list(screen)
    i = max(k for k, l in enumerate(out) if classify_pane._plain(l).startswith("❯"))
    out[i] = "❯\xa0"
    return out


EMPTY_AFTER = drained(SUGG)


class FakePane:
    def __init__(self, plain, ansi):
        self.plain, self.ansi = list(plain), list(ansi)
        self.keys, self.texts, self.log = [], [], []

    def _next(self, seq):
        return seq.pop(0) if len(seq) > 1 else seq[0]

    def io(self):
        return {
            "read_plain": lambda: [classify_pane._plain(l) for l in self._next(self.plain)],
            "read_ansi": lambda: list(self._next(self.ansi)),
            "send_keys": lambda *k: (self.keys.extend(k), self.log.extend(("key", x) for x in k)),
            "send_text": lambda t: (self.texts.append(t), self.log.append(("text", t))),
            "sleep": lambda s: None,
        }


# ── Send suggestion: Tab fills it, Enter sends it ───────────────────────────
p = FakePane([SUGG], [SUGG, FILLED, EMPTY_AFTER])
r = da.submit_suggestion(p.io(), SEEN)
check("send: ok", (r.get("ok"), r.get("state"), r.get("text")), (True, "sent", SEEN))
check("send: Tab then Enter, nothing typed", (p.keys, p.texts), (["tab", "enter"], []))
p = FakePane([SUGG], [SUGG, FILLED, EMPTY_AFTER])
r = da.submit_suggestion(p.io(), "run  the\ntest")
check("send: whitespace differences are the same suggestion", r.get("ok"), True)
p = FakePane([SUGG], [SUGG])
r = da.submit_suggestion(p.io(), "push the branch")
check("send: a different suggestion now -> refused, nothing pressed",
      (r.get("code"), r.get("typed"), p.keys), ("suggestion-changed", False, []))
p = FakePane([TRY], [TRY])
r = da.submit_suggestion(p.io(), SEEN)
check("send: none shown (Try hint only) -> refused", (r.get("code"), p.keys), ("suggestion-changed", []))
p = FakePane([TYPED_X], [TYPED_X])
r = da.submit_suggestion(p.io(), SEEN)
check("send: owner typed in the box meanwhile -> refused (never Enter on their text)",
      (r.get("code"), p.keys), ("suggestion-changed", []))
p = FakePane([FILLED], [FILLED])
r = da.submit_suggestion(p.io(), SEEN)
check("send: already filled into the box (a draft now) -> refused", (r.get("code"), p.keys),
      ("suggestion-changed", []))
p = FakePane([WORKING], [WORKING])
r = da.submit_suggestion(p.io(), SEEN)
check("send: working -> refused", (r.get("code"), p.keys), ("working", []))
p = FakePane([PICKER], [PICKER])
r = da.submit_suggestion(p.io(), SEEN)
check("send: picker open -> refused", (r.get("code"), p.keys), ("prompt-open", []))
spinner = list(SUGG)
i = max(k for k, l in enumerate(spinner) if classify_pane._plain(l).startswith("❯"))
spinner.insert(i - 1, "\x1b[0m\x1b[38;2;215;119;87m✻ Deliberating…\x1b[0m")
p = FakePane([spinner], [spinner])
r = da.submit_suggestion(p.io(), SEEN)
check("send: spinner before its clock (early turn) -> refused", (r.get("code"), p.keys), ("working", []))
p = FakePane([SUGG], [SUGG, SUGG])
r = da.submit_suggestion(p.io(), SEEN)
check("send: Tab did not fill the box -> no Enter",
      (r.get("ok"), r.get("code"), p.keys), (False, "not-landed", ["tab"]))
p = FakePane([SUGG], [SUGG, FILLED, FILLED])
r = da.submit_suggestion(p.io(), SEEN)
check("send: Enter did not drain -> NOT SUBMITTED, one Enter, no retry",
      (r.get("ok"), r.get("code"), p.keys), (False, "stuck", ["tab", "enter"]))
p = FakePane([SUGG], [SUGG, FILLED, SUGG])
r = da.submit_suggestion(p.io(), SEEN)
check("send: a new identical suggestion after the turn still counts as drained", r.get("ok"), True)

# ── Edit & send: type over the suggestion (typing replaces it), Enter ───────
EDITED = "run the test with -v"
p = FakePane([SUGG], [SUGG, box_with(SUGG, EDITED), EMPTY_AFTER])
r = da.edit_and_send(p.io(), SEEN, EDITED)
check("edit: ok", (r.get("ok"), r.get("state"), r.get("text")), (True, "sent", EDITED))
check("edit: typed then Enter, no ctrl+c, no Tab", p.log, [("text", EDITED), ("key", "enter")])
two = "first line\nsecond line"
p = FakePane([SUGG], [SUGG, box_with(SUGG, "first line"), EMPTY_AFTER])
# the 2-row box: first row + an indented continuation row
landed = box_with(SUGG, "first line")
j = max(k for k, l in enumerate(landed) if classify_pane._plain(l).startswith("❯"))
landed.insert(j + 1, "  second line")
p = FakePane([SUGG], [SUGG, landed, EMPTY_AFTER])
r = da.edit_and_send(p.io(), SEEN, two)
check("edit: multi-line rows joined with ctrl+j", (r.get("ok"), p.log),
      (True, [("text", "first line"), ("key", "ctrl+j"), ("text", "second line"), ("key", "enter")]))
p = FakePane([SUGG], [SUGG])
r = da.edit_and_send(p.io(), "something else", EDITED)
check("edit: suggestion changed -> refused before typing", (r.get("code"), p.log), ("suggestion-changed", []))
p = FakePane([TYPED_X], [TYPED_X])
r = da.edit_and_send(p.io(), SEEN, EDITED)
check("edit: typed text in the box -> refused (would be joined)", (r.get("code"), p.log),
      ("suggestion-changed", []))
p = FakePane([SUGG], [SUGG, SUGG])
r = da.edit_and_send(p.io(), SEEN, EDITED)
check("edit: text did not land -> no Enter", (r.get("code"), p.keys), ("not-landed", []))
for label, text in (("empty", "  "), ("control char", "a\x1bb"), ("slash command", "/model opus")):
    p = FakePane([SUGG], [SUGG])
    r = da.edit_and_send(p.io(), SEEN, text)
    check(f"edit: {label} refused before any key", (r.get("code"), r.get("typed"), p.log), ("bad-text", False, []))
p = FakePane([WORKING], [WORKING])
r = da.edit_and_send(p.io(), SEEN, EDITED)
check("edit: working -> refused", (r.get("code"), p.log), ("working", []))

# ── Server wiring: POST /api/session/draft {suggested: true} ─────────────────
_spec = importlib.util.spec_from_file_location(
    "chief_dashboard_server", os.path.join(HERE, "..", "server", "chief-dashboard-server.py"))
_srv = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_srv)
ROW = "sess-sugg"


class Fake:
    def __init__(self, ansi_screens):
        self.ansi = list(ansi_screens)
        self.calls = []

    def run(self, args, machine="local", timeout=15):
        self.calls.append((machine, list(args)))
        if args[:2] == ["pane", "read"]:
            screen = self.ansi.pop(0) if "--ansi" in args and len(self.ansi) > 1 else self.ansi[0]
            lines = screen if "--ansi" in args else [classify_pane._plain(l) for l in screen]
            return "\n".join(lines)
        return ""

    def keys(self):
        return [a[3:] for _m, a in self.calls if a[:2] == ["pane", "send-keys"]]

    def texts(self):
        return [a[3] for _m, a in self.calls if a[:2] == ["pane", "send-text"]]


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


BODY = {"rowId": ROW, "actor": "po", "mode": "submit", "draft": SEEN, "suggested": True}
fake = Fake([SUGG, FILLED, EMPTY_AFTER])
logged = install(fake)
r = _srv.handle_session_action("draft", dict(BODY))
check("endpoint: send suggestion ok", (r.get("ok"), r.get("state")), (True, "sent"))
check("endpoint: Tab then Enter", fake.keys(), [["tab"], ["enter"]])
check("endpoint: audited as a sent message", [(a[1], k.get("status"), k.get("text")) for a, k in logged],
      [("message", "sent", SEEN)])
fake = Fake([SUGG, box_with(SUGG, EDITED), EMPTY_AFTER])
install(fake)
r = _srv.handle_session_action("draft", dict(BODY, mode="replace", text=EDITED))
check("endpoint: edit & send ok, typed then Enter",
      (r.get("ok"), fake.texts(), fake.keys()), (True, [EDITED], [["enter"]]))
fake = Fake([SUGG])
install(fake)
r = _srv.handle_session_action("draft", dict(BODY, draft="push the branch"))
check("endpoint: changed suggestion refused", (r.get("code"), fake.keys()), ("suggestion-changed", []))
fake = Fake([SUGG])
install(fake, hookState="working")
r = _srv.handle_session_action("draft", dict(BODY))
check("endpoint: hook says working -> refused before any read", (r.get("typed"), fake.calls), (False, []))
fake = Fake([SUGG])
install(fake)
lock = _srv._compact_jobs().row_lock(ROW)
lock.acquire()
try:
    r = _srv.handle_session_action("draft", dict(BODY))
finally:
    lock.release()
check("endpoint: single-flight (send in progress) -> refused, nothing read",
      (r.get("ok"), "in progress" in (r.get("error") or ""), fake.calls), (False, True, []))
# A plain Submit (no `suggested`) on a suggestion: the box holds no typed draft.
fake = Fake([SUGG])
install(fake)
r = _srv.handle_session_action("draft", {k: v for k, v in BODY.items() if k != "suggested"})
check("endpoint: old client's Submit draft on a suggestion -> no-draft, nothing pressed",
      (r.get("code"), fake.keys()), ("no-draft", []))

print(f"\n{len(fails)} failure(s)" if fails else "\nall passed")
sys.exit(1 if fails else 0)
