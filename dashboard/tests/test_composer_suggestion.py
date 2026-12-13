#!/usr/bin/env python3
"""Claude's after-turn suggested next message -> Needs you "Suggested".

Owner ask (2026-12-13): the dim suggestion Claude Code draws in an idle,
empty input box ("run the test") shows as a "Suggested" row, answered with
Send suggestion / Edit & send. Typed text (a "typing" draft) always wins.

Fixture: tests/fixtures/draft-screens.json (`suggestion-after-turn`,
`suggestion-filled-by-tab`, `typed-over-suggestion` = real `--ansi` screens
from a throwaway pane, 2026-12-13; `prompt-suggestion` = a live idle pane's
input line). Entry payload: tests/fixtures/needs-you-suggested.json, copied
byte-identical to the web and Swift fixtures.

Layers proven here:
  1. classify_pane.parse_composer_suggestion: all-dim text in an empty box,
     not the Try hint / queued hint, never when anything is typed.
  2. chief_dashboard_feeds.read_one_pane_screen: `suggestion` on the screen
     entry, same single cached --ansi read as the draft.
  3. chief_dashboard_views.build_needs_you: idle pane -> `suggested` row,
     below `typing`, never a push; never while working / prompt open / typed.
  4. needs_you_sections: reason `suggested`, answerMode `draft`, ask kind
     `suggestion`, own section `suggested` (badge counts stay real asks).
Run: python3 dashboard/tests/test_composer_suggestion.py
"""
import json
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
os.environ.setdefault("CHIEF_DASHBOARD_CONFIG_HOME", tempfile.mkdtemp(prefix="sugg-cfg-"))
os.environ.setdefault("CHIEF_DASHBOARD_STATE_HOME", tempfile.mkdtemp(prefix="sugg-state-"))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "server", "lib"))

import classify_pane  # noqa: E402

CASES = {c["name"]: c for c in json.load(open(os.path.join(HERE, "fixtures", "draft-screens.json"),
                                              encoding="utf-8"))}
fails = []


def check(label, got, want):
    ok = got == want
    print(("PASS " if ok else "FAIL ") + label + ("" if ok else f": got {got!r} want {want!r}"))
    if not ok:
        fails.append(label)


def plain(lines):
    return [classify_pane._plain(l) for l in lines]


# ── 1. parser ────────────────────────────────────────────────────────────────
for name, case in CASES.items():
    got = classify_pane.parse_composer_suggestion(case["ansi"])
    check(f"suggestion: {name}", got and got["text"], case["expected"]["suggestion"])
    # A screen never holds both: typed text wins.
    check(f"never both draft and suggestion: {name}",
          bool(got) and bool(classify_pane.parse_composer_draft(case["ansi"])), False)

check("filled by Tab = a draft of the same text",
      classify_pane.parse_composer_draft(CASES["suggestion-filled-by-tab"]["ansi"])["text"], "run the test")
check("one key typed over it = draft 'x'",
      classify_pane.parse_composer_draft(CASES["typed-over-suggestion"]["ansi"])["text"], "x")

base = list(CASES["suggestion-after-turn"]["ansi"])
idx = max(i for i, l in enumerate(base) if classify_pane._plain(l).startswith("❯"))


def with_box(line, *more):
    out = list(base)
    out[idx:idx + 1] = [line, *more]
    return out


check("Try hint is not a suggestion",
      classify_pane.parse_composer_suggestion(with_box('❯\xa0\x1b[0m\x1b[2mTry "refactor <filepath>"\x1b[0m')), None)
check("queued hint is not a suggestion",
      classify_pane.parse_composer_suggestion(
          with_box("\x1b[0m\x1b[38;2;153;153;153m❯\xa0\x1b[0m\x1b[2mPress up to edit queued messages\x1b[0m")), None)
check("ghost completion after typed text is not a suggestion",
      classify_pane.parse_composer_suggestion(with_box("❯\xa0run\x1b[0m\x1b[2m the test\x1b[0m")), None)
check("empty box", classify_pane.parse_composer_suggestion(with_box("❯\xa0")), None)
check("reverse-video cursor only", classify_pane.parse_composer_suggestion(with_box("❯\xa0\x1b[0m\x1b[7m \x1b[0m")),
      None)
check("space after the prompt tolerated",
      classify_pane.parse_composer_suggestion(with_box("❯\xa0 \x1b[0m\x1b[2mship it\x1b[0m")), {"text": "ship it"})
check("a wrapped (two-row) suggestion is one line",
      classify_pane.parse_composer_suggestion(with_box("❯\xa0\x1b[0m\x1b[2mfirst half of a long\x1b[0m",
                                                       "  \x1b[0m\x1b[2msuggestion\x1b[0m")),
      {"text": "first half of a long suggestion"})
check("plain text on a continuation row = typed, no suggestion",
      classify_pane.parse_composer_suggestion(with_box("❯\xa0\x1b[0m\x1b[2mdim\x1b[0m", "  typed")), None)
check("no screen", classify_pane.parse_composer_suggestion([]), None)

# ── 2. feed read ─────────────────────────────────────────────────────────────
import chief_dashboard_feeds as feeds  # noqa: E402

_orig = feeds.herdr_transport.herdr_cmd_text
calls = []


def fake_reader(name):
    ansi = "\n".join(CASES[name]["ansi"])
    screens = {"ansi": ansi, "plain": "\n".join(plain(CASES[name]["ansi"]))}

    def herdr_cmd_text(machine, args, **kw):
        calls.append(list(args))
        return screens["ansi" if "--ansi" in args else "plain"]
    return herdr_cmd_text


try:
    feeds._DRAFT_CACHE.clear()
    feeds.herdr_transport.herdr_cmd_text = fake_reader("suggestion-after-turn")
    calls.clear()
    _key, entry = feeds.read_one_pane_screen("w9:s1")
    check("feed: suggestion attached", (entry.get("suggestion") or {}).get("text"), "run the test")
    check("feed: suggestion is no draft", entry.get("draft"), None)
    check("feed: suggestion idle (turnRunning False)", (entry.get("suggestion") or {}).get("turnRunning"), False)
    check("feed: one --ansi read", sum("--ansi" in c for c in calls), 1)
    calls.clear()
    _key, entry = feeds.read_one_pane_screen("w9:s1")
    check("feed: unchanged box reuses the cached verdict",
          (sum("--ansi" in c for c in calls), (entry.get("suggestion") or {}).get("text")), (0, "run the test"))
    # Tab fills the suggestion as typed text: the plain box text is unchanged,
    # so the cached verdict holds until it is _DRAFT_CACHE_TTL_SEC old.
    feeds.herdr_transport.herdr_cmd_text = fake_reader("suggestion-filled-by-tab")
    _key, entry = feeds.read_one_pane_screen("w9:s1")
    check("feed: same plain text inside the TTL -> cached verdict",
          (entry.get("suggestion") or {}).get("text"), "run the test")
    k = next(iter(kk for kk in feeds._DRAFT_CACHE if "s1" in kk))
    feeds._DRAFT_CACHE[k] = feeds._DRAFT_CACHE[k][:3] + (feeds._DRAFT_CACHE[k][3] - feeds._DRAFT_CACHE_TTL_SEC,)
    _key, entry = feeds.read_one_pane_screen("w9:s1")
    check("feed: same pane after Tab, verdict expired -> draft, no suggestion",
          (entry.get("suggestion"), (entry.get("draft") or {}).get("text")), (None, "run the test"))
    feeds.herdr_transport.herdr_cmd_text = fake_reader("placeholder-try-hint")
    _key, entry = feeds.read_one_pane_screen("w9:s2")
    check("feed: Try hint -> neither", (entry.get("suggestion"), entry.get("draft")), (None, None))
    feeds.herdr_transport.herdr_cmd_text = fake_reader("question-open-draft-in-picker")
    _key, entry = feeds.read_one_pane_screen("w9:s3")
    check("feed: picker open -> no suggestion", entry.get("suggestion"), None)
finally:
    feeds.herdr_transport.herdr_cmd_text = _orig

# ── 3. build_needs_you ───────────────────────────────────────────────────────
import chief_dashboard_views as views  # noqa: E402

SUGG = {"text": "run the test", "turnRunning": False}
DRAFT = {"text": "draft typed", "rows": 1, "collapsed": False, "truncated": False, "turnRunning": False}


def agent(**kw):
    a = {"paneId": "w9:p1", "label": "probe", "hookState": "idle", "hookSinceSec": 120,
         "screenState": "WAITING", "screenSignal": "Created both files. Nothing was run.",
         "screenQuestion": None, "screenPermission": None, "screenDraft": None,
         "screenSuggestion": SUGG, "hookQuestion": None,
         "machine": "local", "source": "herdr", "agentSession": "s-1"}
    a.update(kw)
    return a


FEEDS_OK = {"paneScreen": {"lastSuccessTs": 1.0, "ageSec": 5, "lastDurationSec": 0.1, "broken": False,
                           "error": None}}


def rows_for(*agents):
    return views.build_needs_you(FEEDS_OK, list(agents))


rows = rows_for(agent())
check("views: idle suggestion -> one suggested row", [r["kind"] for r in rows], ["suggested"])
if rows:
    r = rows[0]
    check("views: row carries the suggestion as a draft card",
          r.get("draft"), {"text": "run the test", "rows": 1, "collapsed": False, "truncated": False,
                           "suggested": True})
    check("views: row carries the suggestion text", r.get("suggestion"), "run the test")
    check("views: row carries the last message", r.get("lastMessage"), "Created both files. Nothing was run.")
    check("views: never a push (waitReason None)", r.get("waitReason"), None)
    check("views: detail names it", r.get("detail"), "suggested: run the test")
for state in ("WAITING_ON_BACKGROUND", "UNKNOWN"):
    check(f"views: {state} -> suggested", [r["kind"] for r in rows_for(agent(screenState=state))], ["suggested"])
check("views: working screen -> no row", rows_for(agent(screenState="ACTIVE")), [])
check("views: hook working -> no row", rows_for(agent(hookState="working")), [])
check("views: turn starting (spinner) -> no row",
      rows_for(agent(screenSuggestion=dict(SUGG, turnRunning=True))), [])
check("views: crashed -> no row", rows_for(agent(screenState="CRASHED")), [])
check("views: typed draft wins over a suggestion",
      [r["kind"] for r in rows_for(agent(screenDraft=DRAFT))], ["typing"])
q = {"title": "Color", "question": "Which?", "options": [{"index": 1, "label": "Red"}], "multi": False}
check("views: picker outranks it",
      [r["kind"] for r in rows_for(agent(screenState="NEEDS_HUMAN", screenQuestion=q))], ["question"])
check("views: suggested sorts after typing (older suggestion still after)",
      [r["kind"] for r in rows_for(agent(paneId="w9:p2", hookSinceSec=99999),
                                   agent(paneId="w9:p3", screenDraft=DRAFT, screenSuggestion=None))],
      ["typing", "suggested"])
check("views: desktop status-only row never suggests",
      rows_for({"label": "desk", "hookState": "idle", "hookSinceSec": 5, "source": "claude-desktop",
                "agentSession": "d1", "screenSuggestion": SUGG}), [])

# ── 4. sections ──────────────────────────────────────────────────────────────
import needs_you_sections as nys  # noqa: E402

entry = dict(rows_for(agent())[0])
reason = nys.entry_reason(entry)
check("sections: reason suggested", reason, "suggested")
check("sections: answerMode draft (the draft card answers it)", nys.entry_answer_mode(entry, reason), "draft")
ask = nys.entry_ask(entry, "draft")
check("sections: ask", (ask["kind"], ask["title"], ask["text"], ask["context"]),
      ("suggestion", "Suggested by Claude", "run the test", "Created both files. Nothing was run."))
check("sections: suggested ranks after typing", nys.REASON_RANK["suggested"] > nys.REASON_RANK["typing"], True)
check("sections: suggestion is an ask kind", "suggestion" in nys.ASK_KINDS, True)
check("sections: suggested is a section", "suggested" in nys.SECTIONS, True)


def annotate(*agents, parked=()):
    agents = [dict(a) for a in agents]
    built = views.build_needs_you(FEEDS_OK, agents)
    out = nys.annotate(agents, built, [], set(parked), 1_800_000_000)
    return agents, built, out


agents_, built, out = annotate(agent(), agent(paneId="w9:p2", agentSession="s-2", screenSuggestion=None,
                                            screenDraft=DRAFT),
                               agent(paneId="w9:p3", agentSession="s-3", screenSuggestion=None,
                                     screenState="NEEDS_HUMAN", screenQuestion=q))
check("sections: suggested row -> section suggested, typing/question stay needsYou",
      [(a["paneId"], a["section"], a["reason"]) for a in agents_],
      [("w9:p1", "suggested", "suggested"), ("w9:p2", "needsYou", "typing"), ("w9:p3", "needsYou", "question")])
check("sections: entry sections match", [(e["kind"], e["section"]) for e in built],
      [("question", "needsYou"), ("typing", "needsYou"), ("suggested", "suggested")])
check("sections: counts keep suggestions out of needsYou",
      (out["counts"]["needsYou"], out["counts"]["suggested"]), (2, 1))
old = agent(hookSinceSec=nys.OLDER_AFTER_SEC + 10)
agents_, built, out = annotate(old)
check("sections: an old suggestion stays in suggested (never Older questions)",
      (agents_[0]["section"], built[0]["section"]), ("suggested", "suggested"))
a0 = agent()
key = nys._agent_pin_key(a0)
agents_, built, out = annotate(a0, parked=[key])
check("sections: parked wins over suggested", (agents_[0]["section"], built[0]["section"]), ("parked", "parked"))

# ── 5. shared client fixture: the suggested entry + its agent row ───────────
# Regenerate after a deliberate change:
#   UPDATE_FIXTURE=1 python3 dashboard/tests/test_composer_suggestion.py
ENTRY_FIXTURE = os.path.join(HERE, "fixtures", "needs-you-suggested.json")
ENTRY_COPIES = [os.path.join(REPO, "dashboard", "ui", "src", "__tests__", "fixtures", "needs-you-suggested.json"),
                os.path.join(REPO, "Tests", "AgentBarTests", "Fixtures", "needs-you-suggested.json")]
row = agent(paneId="oracle:w2:pN", label="suggest-probe", agentSession="0f0e0d0c-suggest-probe",
            cwd="/tmp/suggest-probe", machine="oracle",
            screenSuggestion=dict(classify_pane.parse_composer_suggestion(CASES["suggestion-after-turn"]["ansi"]),
                                  turnRunning=False))
built = rows_for(row)
counts = nys.annotate([row], built, [], set(), 1_800_000_000)["counts"]
payload = {"agents": [row], "needsYou": built, "sectionCounts": counts,
           "action": {"path": "/api/session/draft",
                      "submit": {"rowId": row["rowId"], "actor": "po", "mode": "submit", "suggested": True,
                                 "draft": "run the test"},
                      "replace": {"rowId": row["rowId"], "actor": "po", "mode": "replace", "suggested": True,
                                  "draft": "run the test", "text": "run the test with -v"},
                      "refusalCodes": ["suggestion-changed", "working", "prompt-open", "login",
                                       "not-landed", "stuck", "bad-text"]}}
text = json.dumps(payload, ensure_ascii=False, indent=1, sort_keys=True) + "\n"
if os.environ.get("UPDATE_FIXTURE"):
    for path in [ENTRY_FIXTURE] + ENTRY_COPIES:
        open(path, "w", encoding="utf-8").write(text)
check("needs-you-suggested.json matches the server", open(ENTRY_FIXTURE, encoding="utf-8").read()
      if os.path.exists(ENTRY_FIXTURE) else None, text)
for path in ENTRY_COPIES:
    check(f"copy byte-identical: {os.path.relpath(path, REPO)}",
          os.path.exists(path) and open(path, "rb").read() == open(ENTRY_FIXTURE, "rb").read(), True)

print(f"\n{len(fails)} failure(s)" if fails else "\nall passed")
sys.exit(1 if fails else 0)
