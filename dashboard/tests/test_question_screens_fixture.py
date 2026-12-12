#!/usr/bin/env python3
"""`fixtures/question-screens.json`: pane screens + what `parse_question_block` reads.

The same file is `Tests/AgentBarTests/Fixtures/question-screens.json`, which pins
AgentBar's Swift `PaneQuestionReader` to this parser; the two copies must stay
byte-identical. The `v2.1.339 …` cases are real captures of the form Claude Code
2.1.339 draws: a header row `Ask · <header>` (one question) or
`Ask  <h1> ✔   <h2>   Submit` (several, the current tab only in inverse video),
no ☐/☒ glyphs, `│ ` in front of a wrapped question, `Type something else`, and no
bottom border (the key-hint footer sits right under the options). Before this
shape was read, every such question showed in Agent Bar as an unparsed
"permission" (fasttab::ext-plan, 2026-12-09).
"""
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "server", "lib"))

import classify_pane as cp  # noqa: E402

PY = os.path.join(HERE, "fixtures", "question-screens.json")
SWIFT = os.path.join(os.path.dirname(os.path.dirname(HERE)),
                     "Tests", "AgentBarTests", "Fixtures", "question-screens.json")

fails = []


def check(label, got, want):
    ok = got == want
    if not ok:
        fails.append(f"{label}: got {got!r} want {want!r}")
    print(f"  {'PASS' if ok else 'FAIL'}  {label}")


check("python and swift fixture copies are byte-identical",
      open(PY, encoding="utf-8").read() == open(SWIFT, encoding="utf-8").read(), True)
cases = {c["name"]: c for c in json.load(open(PY, encoding="utf-8"))}
for name, case in cases.items():
    check(f"parser matches fixture: {name}", cp.parse_question_block(case["lines"]), case["expected"])


def read(name):
    return cp.parse_question_block(cases[name]["lines"]) or {}


ext = read("v2.1.339 tabbed form, wrapped question with bar (real pane fasttab::ext-plan)")
check("ext-plan: title is the tab headers", ext.get("title"), "Device cap Mac path")
check("ext-plan: question joined without the bar", ext.get("question"),
      "Fast Tab extension, phase 1: each account allows 10 devices, with phones, Macs and "
      "browsers counted together. Every browser profile you pair takes one slot. How should "
      "browsers count?")
check("ext-plan: options", [(o["index"], o["label"], o["other"]) for o in ext.get("options", [])],
      [(1, "Separate browser cap (Recommended)", False), (2, "Raise shared cap", False),
       (3, "Type something else", True)])
check("ext-plan: key-hint footer is not a description",
      [o["desc"] for o in ext.get("options", [])][2:], [""])
check("ext-plan: cursor / other", (ext.get("cursorIndex"), ext.get("otherIndex")), (1, 3))

q1 = read("v2.1.339 tabbed form, first question")
check("tabbed q1: title / question", (q1.get("title"), q1.get("question")), ("Fruit Colors", "Which fruit?"))
check("tabbed q1: descriptions", [o["desc"] for o in q1.get("options", [])], ["Red", "Yellow", ""])

q2 = read("v2.1.339 tabbed form, multi select with Next row")
check("tabbed q2: multi with exit row", (q2.get("title"), q2.get("multi"), q2.get("hasSubmit")),
      ("Fruit Colors", True, True))
check("tabbed q2: other is the last row", (q2.get("otherIndex"), len(q2.get("options", []))), (4, 4))

check("tabbed q2 ticked: first option checked",
      [o["checked"] for o in read("v2.1.339 tabbed form, multi select with a ticked option").get("options", [])],
      [True, False, False, False])

on_next = cases["v2.1.339 tabbed form, cursor on Next"]["lines"]
check("cursor on Next: not an answerable question", cp.parse_question_block(on_next), None)
check("cursor on Next: picker still open on its exit row", cp.question_cursor_on_exit(on_next), True)

review = cases["v2.1.339 tabbed form, review step"]["lines"]
check("review step: not a question", cp.parse_question_block(review), None)
check("review step: review screen open", cp.review_screen_open(review), True)

single = read("v2.1.339 single question, Ask dot header and wrapped question")
check("single: title is the header", single.get("title"), "Plan")
check("single: wrapped question without bars", single.get("question", "").startswith("This is a deliberately")
      and "│" not in single.get("question", "") and single.get("question", "").endswith("title?"), True)

titled = cases["titled rule under the picker (real pane shape, 2026-12-12)"]["lines"]
check("titled rule: not the free-text row's description",
      [o["desc"] for o in read("titled rule under the picker (real pane shape, 2026-12-12)").get("options", [])][2:], [""])
check("titled rule: not the row's detail line", "CHIEF_WORKER" in cp.last_signal_line(titled), False)
check("titled rule: a box drawn around a question is still text",
      bool(cp.BOX_DRAWING_RUN_RE.search("╭── Which release should this land on? ──╮")), False)

if fails:
    print("\n".join(["FAILURES:"] + fails))
    sys.exit(1)
print("ALL PASS")
