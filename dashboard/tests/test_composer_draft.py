#!/usr/bin/env python3
"""Unsent draft in Claude Code's input box -> Needs you "Typing".

Owner ask (2026-12-12): a herdr Claude pane whose input box holds typed but
unsent text (typed and walked away) shows in Needs you as "Typing", with
Submit / Replace & send.

Fixture: tests/fixtures/draft-screens.json = real `herdr pane read --ansi`
screens from a throwaway Claude Code pane (2026-12-12), plus two input lines
copied verbatim from live idle panes (dim Try hint, dim prompt suggestion).
Copied byte-identical to Tests/AgentBarTests/Fixtures/draft-screens.json.

Layers proven here:
  1. classify_pane.parse_composer_draft: only NON-dim text is a draft.
  2. chief_dashboard_feeds.read_one_pane_screen: one extra --ansi read, only
     when the plain box shows text, cached while the box text is unchanged.
  3. chief_dashboard_views.build_needs_you: a draft on an idle pane is a
     `typing` row (below question/permission), never while working or with a
     prompt open, never a push (waitReason None).
  4. needs_you_sections: reason `typing`, answerMode `draft`, ask kind `draft`.
Run: python3 dashboard/tests/test_composer_draft.py
"""
import json
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
os.environ.setdefault("CHIEF_DASHBOARD_CONFIG_HOME", tempfile.mkdtemp(prefix="draft-cfg-"))
os.environ.setdefault("CHIEF_DASHBOARD_STATE_HOME", tempfile.mkdtemp(prefix="draft-state-"))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "server", "lib"))

import classify_pane  # noqa: E402

FIXTURE = os.path.join(HERE, "fixtures", "draft-screens.json")
SWIFT_COPY = os.path.join(REPO, "Tests", "AgentBarTests", "Fixtures", "draft-screens.json")
CASES = {c["name"]: c for c in json.load(open(FIXTURE, encoding="utf-8"))}

fails = []


def check(label, got, want):
    ok = got == want
    print(("PASS " if ok else "FAIL ") + label + ("" if ok else f": got {got!r} want {want!r}"))
    if not ok:
        fails.append(label)


def plain(lines):
    return [classify_pane._plain(l) for l in lines]


# ── 1. parser ────────────────────────────────────────────────────────────────
WANT_DRAFT = {
    "empty-input": None,
    "placeholder-try-hint": None,
    "prompt-suggestion": None,
    "short-draft-idle": "draft typed while working",
    "draft-after-queued-turn": "and this is a fresh draft",
    "multi-line-draft-idle": ("draft typed while working\nand a second line that is long enough to wrap "
                              "around the terminal width because the owner keeps typing their thoughts "
                              "here, more words\nthird"),
    "draft-while-working": "draft typed while working",
    "queued-plus-draft-while-working": "and this is a fresh draft",
    "queued-hint-only": None,
    "question-open-draft-in-picker": None,
}
WANT_STATE = {"draft-while-working": "ACTIVE", "queued-plus-draft-while-working": "ACTIVE",
              "queued-hint-only": "ACTIVE", "question-open-draft-in-picker": "NEEDS_HUMAN"}
for name, want in WANT_DRAFT.items():
    case = CASES[name]
    got = classify_pane.parse_composer_draft(case["ansi"])
    check(f"draft text: {name}", got and got["text"], want)
    check(f"fixture expectation current: {name}", got, case["expected"]["draft"])
    state, _ = classify_pane.classify("\n".join(plain(case["ansi"])[-40:]))
    check(f"classify state: {name}", state, WANT_STATE.get(name, "WAITING"))

# Dim hints are drawn in the box too: the cheap plain pre-check sees them,
# the ANSI parse does not.
check("plain pre-check sees the dim suggestion",
      classify_pane.composer_box_text(plain(CASES["prompt-suggestion"]["ansi"])), "fix the tests and push")
check("plain pre-check: empty box is None",
      classify_pane.composer_box_text(plain(CASES["empty-input"]["ansi"])), None)
check("multi-line rows", classify_pane.parse_composer_draft(CASES["multi-line-draft-idle"]["ansi"])["rows"], 4)

# Ghost completion: typed prefix plain, Claude's completion dim.
base = list(CASES["empty-input"]["ansi"])
idx = next(i for i, l in enumerate(base) if l == "❯\xa0")
ghost = list(base)
ghost[idx] = "❯\xa0fix the\x1b[0m\x1b[2m tests and push\x1b[0m"
check("ghost completion: only the typed prefix", classify_pane.parse_composer_draft(ghost)["text"], "fix the")
pasted = list(base)
pasted[idx] = "❯\xa0look at this [Pasted text #1 +20 lines]"
got = classify_pane.parse_composer_draft(pasted)
check("collapsed paste flagged", (got["text"], got["collapsed"]),
      ("look at this [Pasted text #1 +20 lines]", True))
# 256-colour spec whose value is 2 must not read as dim.
coloured = list(base)
coloured[idx] = "❯\xa0\x1b[38;5;2mgreen typed text\x1b[0m"
check("colour value 2 is not dim", classify_pane.parse_composer_draft(coloured)["text"], "green typed text")
long_draft = list(base)
long_draft[idx] = "❯\xa0" + "x" * 5000
got = classify_pane.parse_composer_draft(long_draft)
check("capped + truncated flag", (len(got["text"]), got["truncated"]), (classify_pane.DRAFT_MAX_CHARS, True))
starting = list(CASES["short-draft-idle"]["ansi"])
body_i = max(i for i, l in enumerate(starting) if classify_pane._plain(l).startswith("❯"))
starting.insert(body_i - 1, "\x1b[0m\x1b[38;2;215;119;87m✻ Deliberating…\x1b[0m")
check("spinner before its clock = turn running", classify_pane.spinner_above_box(starting), True)
check("done line is not a spinner", classify_pane.spinner_above_box(CASES["short-draft-idle"]["ansi"]), False)
check("draft_key ignores wrap points",
      classify_pane.draft_key("a b\nc  d"), classify_pane.draft_key("a b c d"))
check("no screen", classify_pane.parse_composer_draft([]), None)
# A shell under a dead Claude box: the bottom has no box.
dead = list(CASES["short-draft-idle"]["ansi"]) + ["oracle-dev draft-probe % "] * 14
check("box scrolled away under a shell", classify_pane.parse_composer_draft(dead), None)

# ── fixture copies ───────────────────────────────────────────────────────────
check("Swift fixture copy is byte-identical",
      os.path.exists(SWIFT_COPY) and open(SWIFT_COPY, "rb").read() == open(FIXTURE, "rb").read(), True)

# ── 2. feed read ─────────────────────────────────────────────────────────────
import chief_dashboard_feeds as feeds  # noqa: E402

_orig = feeds.herdr_transport.herdr_cmd_text
calls = []


def fake_reader(screens):
    def herdr_cmd_text(machine, args, **kw):
        calls.append(list(args))
        return screens["ansi" if "--ansi" in args else "plain"]
    return herdr_cmd_text


def screens_for(name):
    ansi = "\n".join(CASES[name]["ansi"])
    return {"ansi": ansi, "plain": "\n".join(plain(CASES[name]["ansi"]))}


try:
    feeds._DRAFT_CACHE.clear()
    feeds.herdr_transport.herdr_cmd_text = fake_reader(screens_for("short-draft-idle"))
    calls.clear()
    _key, entry = feeds.read_one_pane_screen("w9:p1")
    check("feed: idle draft attached", (entry.get("draft") or {}).get("text"), "draft typed while working")
    check("feed: idle draft is not a running turn", (entry.get("draft") or {}).get("turnRunning"), False)
    check("feed: one extra --ansi read", sum("--ansi" in c for c in calls), 1)
    calls.clear()
    _key, entry = feeds.read_one_pane_screen("w9:p1")
    check("feed: unchanged box reuses the cached verdict (no 2nd ansi read)",
          (sum("--ansi" in c for c in calls), entry["draft"]["text"]), (0, "draft typed while working"))

    feeds.herdr_transport.herdr_cmd_text = fake_reader(screens_for("prompt-suggestion"))
    calls.clear()
    _key, entry = feeds.read_one_pane_screen("w9:p2")
    check("feed: dim suggestion is no draft", entry.get("draft"), None)

    feeds.herdr_transport.herdr_cmd_text = fake_reader(screens_for("empty-input"))
    calls.clear()
    _key, entry = feeds.read_one_pane_screen("w9:p3")
    check("feed: empty box -> no ansi read", (entry.get("draft"), sum("--ansi" in c for c in calls)), (None, 0))

    feeds.herdr_transport.herdr_cmd_text = fake_reader(screens_for("draft-while-working"))
    _key, entry = feeds.read_one_pane_screen("w9:p4")
    check("feed: working draft still read (quiet hint)",
          (entry["draft"]["text"], entry["draft"]["turnRunning"]), ("draft typed while working", True))

    feeds.herdr_transport.herdr_cmd_text = fake_reader(screens_for("question-open-draft-in-picker"))
    calls.clear()
    _key, entry = feeds.read_one_pane_screen("w9:p5")
    check("feed: picker open -> no draft, no ansi read",
          (entry.get("draft"), sum("--ansi" in c for c in calls)), (None, 0))

    def broken(machine, args, **kw):
        if "--ansi" in args:
            raise feeds.herdr_transport.HerdrError("ansi read failed")
        return screens_for("short-draft-idle")["plain"]
    feeds._DRAFT_CACHE.clear()
    feeds.herdr_transport.herdr_cmd_text = broken
    got = feeds.read_one_pane_screen("w9:p6")
    check("feed: failed ansi read keeps the pane, no draft",
          (got is not None, got and got[1].get("draft")), (True, None))
finally:
    feeds.herdr_transport.herdr_cmd_text = _orig

# ── 3. build_needs_you ───────────────────────────────────────────────────────
import chief_dashboard_views as views  # noqa: E402

DRAFT = {"text": "draft typed while working", "rows": 1, "collapsed": False, "truncated": False}


def agent(**kw):
    a = {"paneId": "w9:p1", "label": "probe", "hookState": "idle", "hookSinceSec": 120,
         "screenState": "WAITING", "screenSignal": "Done. What next?", "screenQuestion": None,
         "screenPermission": None, "screenDraft": DRAFT, "hookQuestion": None,
         "machine": "local", "source": "herdr", "agentSession": "s-1"}
    a.update(kw)
    return a


FEEDS_OK = {"paneScreen": {"lastSuccessTs": 1.0, "ageSec": 5, "lastDurationSec": 0.1, "broken": False,
                           "error": None}}


def rows_for(*agents):
    return views.build_needs_you(FEEDS_OK, list(agents))


rows = rows_for(agent())
check("views: idle draft -> one typing row", [r["kind"] for r in rows], ["typing"])
if rows:
    r = rows[0]
    check("views: row carries the draft", r.get("draft"), DRAFT)
    check("views: row carries the last screen line", r.get("lastMessage"), "Done. What next?")
    check("views: never a push (waitReason None)", r.get("waitReason"), None)
    check("views: detail names the draft", "draft typed while working" in (r.get("detail") or ""), True)
for state in ("WAITING_ON_BACKGROUND", "UNKNOWN"):
    check(f"views: {state} + draft -> typing", [r["kind"] for r in rows_for(agent(screenState=state))], ["typing"])
check("views: working screen -> no row", rows_for(agent(screenState="ACTIVE")), [])
check("views: hook working -> no row", rows_for(agent(hookState="working")), [])
check("views: crashed -> no typing row", [r["kind"] for r in rows_for(agent(screenState="CRASHED"))], [])
check("views: no draft -> no row", rows_for(agent(screenDraft=None)), [])
check("views: turn starting (spinner, no clock yet) -> no row",
      rows_for(agent(screenDraft=dict(DRAFT, turnRunning=True))), [])
q = {"title": "Color", "question": "Which?", "options": [{"index": 1, "label": "Red"}], "multi": False}
check("views: picker outranks draft (one row, question)",
      [r["kind"] for r in rows_for(agent(screenState="NEEDS_HUMAN", screenQuestion=q))], ["question"])
check("views: typing sorts after a question on another pane",
      [r["kind"] for r in rows_for(agent(paneId="w9:p2", hookSinceSec=9999),
                                   agent(paneId="w9:p3", screenState="NEEDS_HUMAN", screenQuestion=q,
                                         screenDraft=None))],
      ["question", "typing"])
check("views: desktop status-only row never types",
      rows_for({"label": "desk", "hookState": "idle", "hookSinceSec": 5, "source": "claude-desktop",
                "agentSession": "d1", "screenDraft": DRAFT}), [])

# ── 4. sections ──────────────────────────────────────────────────────────────
import needs_you_sections as nys  # noqa: E402

entry = dict(rows_for(agent())[0]) if rows_for(agent()) else {}
reason = nys.entry_reason(entry)
check("sections: reason typing", reason, "typing")
check("sections: answerMode draft", nys.entry_answer_mode(entry, reason), "draft")
ask = nys.entry_ask(entry, "draft")
check("sections: ask", (ask["kind"], ask["text"], ask["context"], ask["answerMode"]),
      ("draft", "draft typed while working", "Done. What next?", "draft"))
check("sections: typing ranks after waiting", nys.REASON_RANK["typing"] > nys.REASON_RANK["waiting"], True)
check("sections: draft is an ask kind", "draft" in nys.ASK_KINDS, True)

# ── 5. shared client fixture: the typing entry + its agent row ──────────────
# What Agent Bar (Mac) and the web app decode, built by the real server path
# (build_needs_you + annotate). Regenerate after a deliberate change:
#   UPDATE_FIXTURE=1 python3 dashboard/tests/test_composer_draft.py
ENTRY_FIXTURE = os.path.join(HERE, "fixtures", "needs-you-draft.json")
ENTRY_COPIES = [os.path.join(REPO, "dashboard", "ui", "src", "__tests__", "fixtures", "needs-you-draft.json"),
                os.path.join(REPO, "Tests", "AgentBarTests", "Fixtures", "needs-you-draft.json")]
row = agent(paneId="oracle:w2:pN", label="draft-probe", agentSession="0f0e0d0c-draft-probe",
            cwd="/tmp/draft-probe", machine="oracle",
            screenDraft=dict(classify_pane.parse_composer_draft(CASES["multi-line-draft-idle"]["ansi"]),
                             turnRunning=False))
built = rows_for(row)
nys.annotate([row], built, [], set(), 1_800_000_000)
payload = {"agents": [row], "needsYou": built,
           "action": {"path": "/api/session/draft",
                      "submit": {"rowId": row["rowId"], "actor": "po", "mode": "submit",
                                 "draft": row["screenDraft"]["text"]},
                      "replace": {"rowId": row["rowId"], "actor": "po", "mode": "replace",
                                  "draft": row["screenDraft"]["text"], "text": "edited text\nsecond line"},
                      "refusalCodes": ["draft-changed", "no-draft", "working", "prompt-open", "login",
                                       "not-cleared", "not-landed", "stuck", "bad-text"]}}
text = json.dumps(payload, ensure_ascii=False, indent=1, sort_keys=True) + "\n"
if os.environ.get("UPDATE_FIXTURE"):
    for path in [ENTRY_FIXTURE] + ENTRY_COPIES:
        open(path, "w", encoding="utf-8").write(text)
check("needs-you-draft.json matches the server", open(ENTRY_FIXTURE, encoding="utf-8").read()
      if os.path.exists(ENTRY_FIXTURE) else None, text)
for path in ENTRY_COPIES:
    check(f"copy byte-identical: {os.path.relpath(path, REPO)}",
          os.path.exists(path) and open(path, "rb").read() == open(ENTRY_FIXTURE, "rb").read(), True)

print(f"\n{len(fails)} failure(s)" if fails else "\nall passed")
sys.exit(1 if fails else 0)
