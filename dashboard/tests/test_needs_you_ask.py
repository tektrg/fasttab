#!/usr/bin/env python3
"""Every needs-you entry carries a renderable `ask` (needs_you_sections.entry_ask).

Why: the web row detail re-derived the question from the transcript and the
pane screen instead of the entry the server had already built, so a row in
Needs you could open on a detail with no question (Desktop hook prompts,
asleep wrap-up questions, a pane picker the transcript did not show).
`ask` is the one renderable summary of what the row waits on; clients show
it whenever they have no richer interactive card.

Fixture: tests/fixtures/needs-you-asks.json (real entry shapes from the live
Pro dashboard, 2026-12-12, text scrubbed), copied byte-identical to
ui/src/__tests__/fixtures/needs-you-asks.json (the web detail test renders
every case). Regenerate the expected asks after a deliberate change:
    UPDATE_FIXTURE=1 python3 dashboard/tests/test_needs_you_ask.py
"""
import copy
import json
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
os.environ["CHIEF_DASHBOARD_CONFIG_HOME"] = tempfile.mkdtemp(prefix="needs-you-ask-")
os.environ["CHIEF_DASHBOARD_STATE_HOME"] = tempfile.mkdtemp(prefix="needs-you-ask-state-")
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "server", "lib"))
import needs_you_sections as nys  # noqa: E402

FIXTURE = os.path.join(HERE, "fixtures", "needs-you-asks.json")
WEB_COPY = os.path.join(REPO, "dashboard", "ui", "src", "__tests__", "fixtures", "needs-you-asks.json")

fails = []


def check(label, got, want):
    print(("PASS " if got == want else "FAIL ") + label + ("" if got == want else f": got {got!r} want {want!r}"))
    if got != want:
        fails.append(label)


def ask_of(entry):
    needs_you = [copy.deepcopy(entry)]
    nys.annotate([], needs_you, [], set(), now=1_000_000.0)
    return needs_you[0].get("ask")


cases = json.load(open(FIXTURE, encoding="utf-8"))
by_name = {c["name"]: c for c in cases}

if os.environ.get("UPDATE_FIXTURE") == "1":
    for c in cases:
        c["ask"] = ask_of(c["entry"])
    text = json.dumps(cases, ensure_ascii=False, indent=1) + "\n"
    for p in (FIXTURE, WEB_COPY):
        open(p, "w", encoding="utf-8").write(text)
    print("fixture + web copy rewritten")

# Contract, independent of the stored expectations.
for c in cases:
    a = ask_of(c["entry"]) or {}
    check(f"{c['name']}: has an ask with a kind", a.get("kind") in nys.ASK_KINDS, True)
    check(f"{c['name']}: ask text is never empty", bool((a.get("text") or "").strip()), True)
    check(f"{c['name']}: ask carries the answer path", "answerMode" in a, True)
    check(f"{c['name']}: options are label/description pairs",
          all(set(o) == {"label", "description"} for o in a.get("options", [])), True)

hq = ask_of(by_name["desktop hook-held AskUserQuestion, multi-select (live POG chief shape)"]["entry"])
check("hook question: first question, its header, its options, multi, one more queued",
      (hq["kind"], hq["title"], hq["text"], [o["label"] for o in hq["options"]], hq["multi"], hq["more"], hq["answerMode"]),
      ("hook-question", "Friction", "The review found 5 serious problems. Which should become tickets now?",
       ["Contract check misses breach", "Locked board owner"], True, 1, "hook-card"))
pk = ask_of(by_name["herdr pane picker, tabbed form (live ab-test-infra shape)"]["entry"])
check("pane picker: the question, never the detail line; free-text row left out",
      (pk["kind"], pk["text"], [o["label"] for o in pk["options"]], pk["answerMode"]),
      ("picker", "Should tapping the reminder open the settings directly?",
       ["Open the settings (Recommended)", "Keep: open app"], "pane"))
wu = ask_of(by_name["live desktop turn ended on a question (wrap-up box)"]["entry"])
check("wrap-up: the ask, recap as context, actions as options, answered by message",
      (wu["kind"], wu["text"], wu["context"], [o["label"] for o in wu["options"]], wu["answerMode"]),
      ("wrap-up", "Shut down the simulator to stop the swap growth?", "Swap is now 19 GB. Nothing is deleted or stopped yet.",
       ["Yes, shut it down", "Leave it"], "send-message"))
blind = ask_of(by_name["herdr pane blocked, screen could not be parsed (fail-open)"]["entry"])
check("unparsed pane prompt: falls back to the detail line, answered in the pane",
      (blind["kind"], blind["text"], blind["options"], blind["answerMode"]),
      ("permission", "Claude needs your permission to use Bash (unconfirmed — its screen could not be read)", [], "pane"))
plain = ask_of(by_name["desktop waiting, nothing readable (plain status)"]["entry"])
check("plain desktop wait: no options, open in Claude",
      (plain["kind"], plain["options"], plain["answerMode"]), ("waiting", [], "open-in-claude"))
tq = ask_of(by_name["desktop question read from the transcript only (no hook held)"]["entry"])
check("transcript question: text + two more queued", (tq["kind"], tq["text"], tq["more"]),
      ("transcript-question", "Include the iPad layout too?", 2))

# Asleep Desktop sessions get their entry from annotate itself.
sleeping = [{"cliSessionId": "s-sleep", "label": "Asleep", "cwd": "/a/demo", "lastActiveTs": 999_000.0,
             "wrapUpQuestion": {"ask": "Merge it?", "recap": "", "actions": []}}]
ny = []
nys.annotate([], ny, sleeping, set(), now=1_000_000.0)
check("asleep wrap-up entry carries an ask", (ny[0]["ask"]["kind"], ny[0]["ask"]["text"], ny[0]["ask"]["answerMode"]),
      ("wrap-up", "Merge it?", "send-message"))

# Stored expectations (what the web test renders) and the byte-identical copy.
for c in cases:
    check(f"fixture ask matches: {c['name']}", ask_of(c["entry"]), c["ask"])
check("web fixture copy is byte-identical",
      os.path.exists(WEB_COPY) and open(WEB_COPY, encoding="utf-8").read() == open(FIXTURE, encoding="utf-8").read(), True)

if fails:
    print(f"\n{len(fails)} FAILED")
    sys.exit(1)
print("\nall passed")
