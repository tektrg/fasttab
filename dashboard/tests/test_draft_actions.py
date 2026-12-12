#!/usr/bin/env python3
"""Submit draft / Replace & send (POST /api/session/draft, draft_actions.py).

Screens are the real captures in tests/fixtures/draft-screens.json. The key
sequences were verified on a throwaway Claude Code pane (2026-12-12): ctrl+c
clears the whole box once; a second ctrl+c within ~2 s quits Claude; ctrl+c
during a turn interrupts it (it did, once, when the idle check trusted
classify() alone in the first seconds of a turn — the spinner case below).
Run: python3 dashboard/tests/test_draft_actions.py
"""
import json
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
os.environ.setdefault("CHIEF_DASHBOARD_CONFIG_HOME", tempfile.mkdtemp(prefix="draft-act-cfg-"))
os.environ.setdefault("CHIEF_DASHBOARD_STATE_HOME", tempfile.mkdtemp(prefix="draft-act-state-"))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "server", "lib"))

import classify_pane  # noqa: E402
import draft_actions as da  # noqa: E402

CASES = {c["name"]: c["ansi"] for c in json.load(open(os.path.join(HERE, "fixtures", "draft-screens.json"),
                                                       encoding="utf-8"))}
SHORT = CASES["short-draft-idle"]
MULTI = CASES["multi-line-draft-idle"]
EMPTY = CASES["empty-input"]
WORKING = CASES["draft-while-working"]
PICKER = CASES["question-open-draft-in-picker"]
SHORT_TEXT = "draft typed while working"
MULTI_TEXT = classify_pane.parse_composer_draft(MULTI)["text"]

fails = []


def check(label, got, want):
    ok = got == want
    print(("PASS " if ok else "FAIL ") + label + ("" if ok else f": got {got!r} want {want!r}"))
    if not ok:
        fails.append(label)


def with_line(screen, before_body, line):
    out = list(screen)
    body_i = max(i for i, l in enumerate(out) if classify_pane._plain(l).startswith("❯"))
    out.insert(body_i - 1 if before_body else len(out), line)
    return out


class FakePane:
    """Scripted screens: each read pops the next one (the last one repeats).
    Plain reads are the ANSI screens with escapes stripped, like herdr's."""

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


# ── Submit ───────────────────────────────────────────────────────────────────
p = FakePane([SHORT], [SHORT, EMPTY])
r = da.submit(p.io(), SHORT_TEXT)
check("submit: Enter only, verified drained", (r.get("ok"), r.get("state"), p.keys), (True, "sent", ["enter"]))
p = FakePane([SHORT], [SHORT, EMPTY])
r = da.submit(p.io(), "draft   typed while\nworking")
check("submit: whitespace/wrap differences are the same draft", (r.get("ok"), p.keys), (True, ["enter"]))
p = FakePane([SHORT], [SHORT])
r = da.submit(p.io(), "something the owner saw earlier")
check("submit: changed draft refused, nothing pressed",
      (r.get("code"), r.get("typed"), p.keys), ("draft-changed", False, []))
p = FakePane([EMPTY], [EMPTY])
r = da.submit(p.io(), SHORT_TEXT)
check("submit: box empty now -> refused", (r.get("code"), p.keys), ("no-draft", []))
p = FakePane([WORKING], [WORKING])
r = da.submit(p.io(), SHORT_TEXT)
check("submit: working -> refused", (r.get("code"), p.keys), ("working", []))
p = FakePane([PICKER], [PICKER])
r = da.submit(p.io(), SHORT_TEXT)
check("submit: picker open -> refused", (r.get("code"), p.keys), ("prompt-open", []))
p = FakePane([SHORT], [SHORT])
r = da.submit(p.io(), SHORT_TEXT)
check("submit: draft never leaves -> NOT SUBMITTED (one Enter, no retry)",
      (r.get("ok"), r.get("code"), p.keys), (False, "stuck", ["enter"]))

# ── Turn-running guard (ctrl+c would interrupt) ──────────────────────────────
spinner = with_line(SHORT, True, "\x1b[0m\x1b[38;2;215;119;87m✻ Deliberating…\x1b[0m")
p = FakePane([spinner], [spinner])
r = da.replace_and_send(p.io(), SHORT_TEXT, "new text")
check("replace: spinner before its clock -> refused, no ctrl+c", (r.get("code"), p.keys), ("working", []))
moved = with_line(SHORT, True, "  one more streamed line")
p = FakePane([SHORT, moved], [SHORT])
r = da.replace_and_send(p.io(), SHORT_TEXT, "new text")
check("replace: screen moved between two reads -> refused, no ctrl+c", (r.get("code"), p.keys), ("working", []))
interrupt = with_line(SHORT, False, "  esc to interrupt")
p = FakePane([interrupt], [interrupt])
r = da.replace_and_send(p.io(), SHORT_TEXT, "new text")
check("replace: 'esc to interrupt' -> refused", (r.get("code"), p.keys), ("working", []))
p = FakePane([WORKING], [WORKING])
r = da.replace_and_send(p.io(), SHORT_TEXT, "new text")
check("replace: ACTIVE -> refused, no ctrl+c", (r.get("code"), p.keys), ("working", []))

# ── Replace & send ───────────────────────────────────────────────────────────
exit_hint = with_line(EMPTY, False, "  ctrl+c again to exit")
p = FakePane([SHORT], [SHORT, exit_hint, EMPTY, MULTI, EMPTY])
r = da.replace_and_send(p.io(), SHORT_TEXT, MULTI_TEXT)
check("replace: ok", (r.get("ok"), r.get("state"), r.get("text")), (True, "sent", MULTI_TEXT))
check("replace: ctrl+c once, rows typed with ctrl+j between, then Enter", p.log,
      [("key", "ctrl+c"), ("text", MULTI_TEXT.split("\n")[0]), ("key", "ctrl+j"),
       ("text", MULTI_TEXT.split("\n")[1]), ("key", "ctrl+j"), ("text", "third"), ("key", "enter")])
p = FakePane([SHORT], [SHORT])
r = da.replace_and_send(p.io(), SHORT_TEXT, "new text")
check("replace: box never clears -> one ctrl+c only, nothing typed",
      (r.get("ok"), r.get("code"), p.keys, p.texts), (False, "not-cleared", ["ctrl+c"], []))
p = FakePane([SHORT], [SHORT, exit_hint])
r = da.replace_and_send(p.io(), SHORT_TEXT, "new text")
check("replace: exit window never closes -> never types into it",
      (r.get("code"), p.keys, p.texts), ("not-cleared", ["ctrl+c"], []))
p = FakePane([SHORT], [SHORT, EMPTY, SHORT])
r = da.replace_and_send(p.io(), SHORT_TEXT, "new text")
check("replace: typed text did not land -> no Enter",
      (r.get("code"), p.keys), ("not-landed", ["ctrl+c"]))
collapsed = list(EMPTY)
i = next(k for k, l in enumerate(collapsed) if l == "❯\xa0")
collapsed[i] = "❯\xa0[Pasted text #1]"
p = FakePane([SHORT], [SHORT, EMPTY, collapsed, EMPTY])
r = da.replace_and_send(p.io(), SHORT_TEXT, "x" * 2000)
check("replace: long text collapsed by Claude still counts as landed",
      (r.get("ok"), p.keys), (True, ["ctrl+c", "enter"]))
p = FakePane([SHORT], [SHORT])
r = da.replace_and_send(p.io(), "not what is there", "new text")
check("replace: changed draft refused before ctrl+c", (r.get("code"), p.keys), ("draft-changed", []))
for label, text in (("empty", "  "), ("control char", "a\x1bb"), ("slash command", "/model opus")):
    p = FakePane([SHORT], [SHORT])
    r = da.replace_and_send(p.io(), SHORT_TEXT, text)
    check(f"replace: {label} refused before any key", (r.get("code"), r.get("typed"), p.keys),
          ("bad-text", False, []))

print(f"\n{len(fails)} failure(s)" if fails else "\nall passed")
sys.exit(1 if fails else 0)
