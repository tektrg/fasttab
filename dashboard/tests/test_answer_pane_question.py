#!/usr/bin/env python3
"""Direct-run tests for `answer_pane_question()` (POST /api/answer) —
dashboard-answer-stray-enter brief: a typed "Other" answer on a
single-select question could send a STRAY follow-up Enter onto a
DIFFERENT question that had already auto-advanced underneath it (QA-caught
on a real run, pane wB:p6, session c7db27d6, 2026-09-20).

Same pure herdr-free technique as test_answer_pane_permission.py: import
chief-dashboard-server.py via importlib.util, fake `_pane_run_raw`/
`run_json`/`herdr_transport.herdr_cmd_json`, never a real pane/port/the
live :4711 dashboard.
"""
import importlib.util
import os
import sys

sys.path.insert(0, os.path.join(
    os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "server", "lib"))

import classify_pane as cp  # noqa: E402

_spec = importlib.util.spec_from_file_location(
    "chief_dashboard_server",
    os.path.join(os.path.dirname(__file__), "..", "server", "chief-dashboard-server.py"))
_srv = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_srv)

fails = []
PANE_ID = "w1:p1"


def check(label, got, want):
    ok = got == want
    if not ok:
        fails.append(f"{label}: got {got!r} want {want!r}")
    print(f"  {'PASS' if ok else 'FAIL'}  {label}")


def check_raises(label, fn, want_substr):
    try:
        got = fn()
    except RuntimeError as e:
        ok = want_substr in str(e)
        if not ok:
            fails.append(f"{label}: raised {e!r}, want substring {want_substr!r}")
        print(f"  {'PASS' if ok else 'FAIL'}  {label}")
    else:
        fails.append(f"{label}: expected RuntimeError, got {got!r}")
        print(f"  FAIL  {label}")


# Minimal single-select shape, 2 options: a real choice + the free-text
# "Other" row (otherIndex=2) — the smallest fixture that exercises the
# text-answer path's `_park_on_row` navigation (one 'down' from option 1).
def _single_select(title, question, opt1_label, cursor_on=1,
                    other_label="Type something."):
    cursor_row_1 = f"❯ 1. {opt1_label}" if cursor_on == 1 else f"  1. {opt1_label}"
    cursor_row_2 = f"❯ 2. {other_label}" if cursor_on == 2 else f"  2. {other_label}"
    return "\n".join([
        "────────────────────────────────────────",
        f" ☐ {title}",
        "",
        question,
        "",
        cursor_row_1,
        cursor_row_2,
        "────────────────────────────────────────",
        "  3. Chat about this",
        "",
        "Enter to select · ↑/↓ to navigate · Esc to cancel",
    ])


Q1_FRESH = _single_select("Delivery", "How should this ship?", "Ship now")
Q2_FRESH = _single_select(
    "Versioning", "How should the version bump?",
    "Let it auto-increment (Recommended)")
# Q1 with the Other row now cursor-parked (after _park_on_row's 'down').
Q1_ON_OTHER = _single_select("Delivery", "How should this ship?", "Ship now",
                              cursor_on=2)
# Q1 with the typed feedback visible in the Other row's label, cursor
# still parked there, still the SAME question (title/question unchanged) —
# the "still open" case: typed text landed but the embedded Enter did NOT
# auto-submit this time.
Q1_TYPED_STILL_OPEN = _single_select(
    "Delivery", "How should this ship?", "Ship now", cursor_on=2,
    other_label="ship it Friday instead")

QUESTION_Q1 = {"title": "Delivery", "question": "How should this ship?"}


# Multi-select shape: same 2-row layout (a real checkbox option + the
# free-text "Other" row at otherIndex=2) so the `_park_on_row` navigation
# is identical to the single-select fixtures above — only the checkbox
# brackets differ, which is what `parse_question_block` reads as `multi`.
def _multi_select(title, question, opt1_label, opt1_checked=False,
                   cursor_on=1, other_checked=False,
                   other_label="Type something."):
    box1 = "[✔]" if opt1_checked else "[ ]"
    box2 = "[✔]" if other_checked else "[ ]"
    row1 = f"❯ 1. {box1} {opt1_label}" if cursor_on == 1 else f"  1. {box1} {opt1_label}"
    row2 = f"❯ 2. {box2} {other_label}" if cursor_on == 2 else f"  2. {box2} {other_label}"
    return "\n".join([
        "────────────────────────────────────────",
        f" ☐ {title}",
        "",
        question,
        "",
        row1,
        row2,
        "     Submit",
        "────────────────────────────────────────",
        "  3. Chat about this",
        "",
        "Enter to select · ↑/↓ to navigate · Esc to cancel",
    ])


QM1_FRESH = _multi_select("Findings", "Which should be recorded?", "8 red tests")
QM2_FRESH = _multi_select("Follow-up", "Anything else to log?", "Nothing else")
# QM1 with the Other row cursor-parked (after _park_on_row's 'down').
QM1_ON_OTHER = _multi_select("Findings", "Which should be recorded?",
                              "8 red tests", cursor_on=2)
# QM1 with the typed feedback visible in the Other row, cursor still
# parked there, still the SAME question, NOT yet checked on (the
# checkbox-confirm Enter hasn't been sent yet in this reading).
QM1_TYPED_STILL_OPEN = _multi_select(
    "Findings", "Which should be recorded?", "8 red tests", cursor_on=2,
    other_label="also log the stale baseline")

QUESTION_QM1 = {"title": "Findings", "question": "Which should be recorded?"}


class FakeHerdr:
    """Scripted screen sequence: each `pane read` pops the next screen (the
    last one repeats once exhausted, simulating a pane that stopped
    changing). `pane run` (used by `_type_text`) and `pane send-keys` are
    both logged, never executed."""

    def __init__(self, screens):
        self.screens = list(screens)
        self.sent_keys = []
        self.typed = []

    def pane_run_raw(self, args, machine="local", timeout=15):
        if args[:2] == ["pane", "read"]:
            if len(self.screens) > 1:
                return self.screens.pop(0)
            return self.screens[0]
        if args[:2] == ["pane", "send-keys"]:
            self.sent_keys.append(args[3])
            return ""
        if args[:2] == ["pane", "run"]:
            self.typed.append(args[3])
            return ""
        raise AssertionError(f"unexpected herdr call in this test: {args}")


def install_fake(fake):
    _srv._pane_run_raw = fake.pane_run_raw
    _srv.run_json = lambda args, cwd=None, timeout=10: (
        {"result": {"panes": [{"pane_id": PANE_ID}]}}
        if args[:3] == ["herdr", "pane", "list"]
        else (_ for _ in ()).throw(AssertionError(f"unexpected run_json: {args}")))
    _srv.herdr_transport.herdr_cmd_json = lambda machine, args, **kw: (
        {"result": {"panes": [{"pane_id": PANE_ID}]}}
        if args[:3] == ["pane", "list"]
        else (_ for _ in ()).throw(
            AssertionError(f"unexpected herdr_cmd_json: {args}")))
    _srv.time.sleep = lambda *a, **k: None


print("== typed-Other auto-advance (the reported bug): `pane run`'s "
      "embedded Enter already submitted Q1 and the pane shows Q2 — must "
      "return next==Q2 and send NO follow-up key at all ==")
fake = FakeHerdr([
    Q1_FRESH,       # answer_pane_question's own fresh-read/race-guard check
    Q1_FRESH,       # _park_on_row(1): already parked, no key needed
    Q1_FRESH,       # _park_on_row(otherIndex=2), 1st read: not parked yet
    Q1_ON_OTHER,    # _park_on_row(otherIndex=2), 2nd read: after one 'down'
    Q2_FRESH,       # read right after _type_text — Q1 already auto-submitted
])
install_fake(fake)
result = _srv.answer_pane_question(
    PANE_ID, {"type": "text", "value": "ship it Friday instead"}, QUESTION_Q1)
check("typed the answer via `pane run` (the embedded-Enter primitive)",
      fake.typed, ["ship it Friday instead"])
check("exactly one navigation key sent (the single 'down' to reach the "
      "Other row) — NO Enter after typing", fake.sent_keys, ["down"])
got_next = result.get("next") or {}
check("next question is Q2, not a mis-answered Q2",
      (got_next.get("title"), got_next.get("question")),
      ("Versioning", "How should the version bump?"))

print("== same question still open after typing (embedded Enter did NOT "
      "submit this time): existing behavior UNCHANGED — one Enter is still "
      "sent, then settle ==")
fake = FakeHerdr([
    Q1_FRESH, Q1_FRESH, Q1_FRESH, Q1_ON_OTHER, Q1_TYPED_STILL_OPEN,
    # after the (correctly sent) Enter, settle sees the form has moved on
    # to Q2 directly — resolves inside _settle_after_submit's own loop,
    # never falls through to the wall-clock-bound _wait_for_next.
    Q2_FRESH,
])
install_fake(fake)
result = _srv.answer_pane_question(
    PANE_ID, {"type": "text", "value": "ship it Friday instead"}, QUESTION_Q1)
check("navigation 'down' + the submit 'enter' both sent, in order",
      fake.sent_keys, ["down", "enter"])
got_next = result.get("next") or {}
check("settle correctly picks up the queued Q2",
      (got_next.get("title"), got_next.get("question")),
      ("Versioning", "How should the version bump?"))

print("== multi-select typed-Other auto-advance (QA1's gap: the SAME "
      "`_type_text`-embedded-Enter risk as the single-select bug above, but "
      "in the multi-select sub-path, missed in the first pass) — must "
      "return next==Q2 and send NO checkbox-confirm Enter at all ==")
fake = FakeHerdr([
    QM1_FRESH,        # answer_pane_question's own fresh-read/race-guard check
    QM1_FRESH,        # _park_on_row(1): already parked, no key needed
    QM1_FRESH,        # _park_on_row(otherIndex=2), 1st read: not parked yet
    QM1_ON_OTHER,     # _park_on_row(otherIndex=2), 2nd read: after one 'down'
    QM2_FRESH,        # read right after _type_text — Q1 already auto-advanced
])
install_fake(fake)
result = _srv.answer_pane_question(
    PANE_ID, {"type": "text", "value": "also log the stale baseline"},
    QUESTION_QM1)
check("typed the answer via `pane run` (the embedded-Enter primitive)",
      fake.typed, ["also log the stale baseline"])
check("exactly one navigation key sent (the single 'down' to reach the "
      "Other row) — NO checkbox-confirm Enter, no _submit_multi",
      fake.sent_keys, ["down"])
got_next = result.get("next") or {}
check("next question is Q2, not a mis-checked Q2",
      (got_next.get("title"), got_next.get("question")),
      ("Follow-up", "Anything else to log?"))

print("== multi-select: SAME question after typing (checkbox-confirm Enter "
      "correctly sent), but the pane advances to a DIFFERENT Q2 once that "
      "Enter lands — must return next==Q2 and never call _submit_multi "
      "against the stale Q1 ==")
fake = FakeHerdr([
    QM1_FRESH, QM1_FRESH, QM1_FRESH, QM1_ON_OTHER, QM1_TYPED_STILL_OPEN,
    # the checkbox-confirm Enter's re-read shows a genuinely different
    # question — must be caught by the SECOND _same_question gate (after
    # q3), never fall through to _submit_multi with the stale QM1.
    QM2_FRESH,
])
install_fake(fake)
result = _srv.answer_pane_question(
    PANE_ID, {"type": "text", "value": "also log the stale baseline"},
    QUESTION_QM1)
check("navigation 'down' + the checkbox-confirm 'enter' both sent, in "
      "order — nothing further (no _submit_multi keys)",
      fake.sent_keys, ["down", "enter"])
got_next = result.get("next") or {}
check("returns the queued Q2 instead of submitting the stale Q1",
      (got_next.get("title"), got_next.get("question")),
      ("Follow-up", "Anything else to log?"))

REVIEW_SCREEN = "\n".join([
    "────────────────────────────────────────",
    "←  ☒ Ship date  ✔ Submit  →",
    "",
    "Review your answers",
    "",
    " ● Which day should it ship?",
    "   → ship it Friday instead",
    "",
    "Ready to submit your answers?",
    "",
    "❯ 1. Submit answers",
    "  2. Cancel",
])
AFTER_SUBMIT = "✻ Working… (esc to interrupt)"

print("== typed-Other on the form's LAST question lands on the REVIEW screen "
      "(2026-09-21 report: 'send answer, it not submit') — must press Enter "
      "on `Submit answers`, not just wait for a next question ==")
fake = FakeHerdr([
    Q1_FRESH, Q1_FRESH, Q1_FRESH, Q1_ON_OTHER,
    REVIEW_SCREEN,   # read right after _type_text: no picker, review is up
    REVIEW_SCREEN,   # _settle_after_submit's own read
    REVIEW_SCREEN,   # _submit_review: cursor confirmed on Submit answers
    AFTER_SUBMIT,    # after the Enter: review gone
])
install_fake(fake)
result = _srv.answer_pane_question(
    PANE_ID, {"type": "text", "value": "ship it Friday instead"}, QUESTION_Q1)
check("navigation 'down', then exactly one 'enter' on the review's Submit row",
      fake.sent_keys, ["down", "enter"])
check("no next question after the form is submitted",
      result.get("next"), None)

print()
print("== cursor-on-exit real capture parses with the new additive flag "
      "(classify_pane.question_cursor_on_exit) — regression guard "
      "for the brief's item 2/3, kept alongside the send-path tests since "
      "it's the same fixture family ==")
CURSOR_ON_SUBMIT = "\n".join([
    "────────────────────────────────────────────────────────────────────────────────────────",
    "←  ☒ How to finish  ☐ Record findings  ✔ Submit  →",
    "",
    "Three findings currently exist only in this conversation. Which "
    "should I write up as durable records before anything else?",
    "",
    "  1. [ ] 8 red tests on the shipping line",
    "       desc one",
    "  2. [✔] Plan-settings silent data loss",
    "       desc two",
    "  3. [✔] Stale lint baseline in CLAUDE.md",
    "       desc three",
    "  4. [✔] Deliver run cost / fragility",
    "       desc four",
    "  5. [ ] Type something",
    "❯    Submit",
    "────────────────────────────────────────────────────────────────────────────────────────",
    "  6. Chat about this",
    "",
    "Enter to select · ↑/↓ to navigate · Esc to cancel",
])
check("parse_question_block reads None (cursor search needs a digit row)",
      cp.parse_question_block(CURSOR_ON_SUBMIT.splitlines()), None)
check("question_cursor_on_exit reads True — picker is still open",
      cp.question_cursor_on_exit(CURSOR_ON_SUBMIT.splitlines()), True)

print()
print("== single-select: NO resend (2026-09-27 air-m1:w2:p2M brief — a "
      "resend was tried and shipped, then the SAME pane through this SAME "
      "code path was answered twice more and still refused identically, "
      "proving a resend does not help this failure; a real keystroke "
      "typed directly into that pane's terminal worked immediately). "
      "Exactly one digit is sent, ordinary case still works ==")
fake = FakeHerdr([Q1_FRESH, Q1_FRESH, Q1_FRESH, Q2_FRESH])
install_fake(fake)
result = _srv.answer_pane_question(
    PANE_ID, {"type": "select", "indices": [1]}, QUESTION_Q1)
check("exactly one digit sent — no resend", fake.sent_keys, ["1"])
got_next = result.get("next") or {}
check("picker advanced", got_next.get("title"), "Versioning")

print()
print("== single-select: digit never lands — refuses immediately, never "
      "resends, and the refusal points the PO at what's actually known to "
      "work (typing directly in the pane) instead of a generic retry "
      "prompt ==")
fake = FakeHerdr([Q1_FRESH] * 20)
install_fake(fake)
_srv.sys.stderr = _log = __import__("io").StringIO()
try:
    check_raises(
        "refuses without ever resending the identical digit",
        lambda: _srv.answer_pane_question(
            PANE_ID, {"type": "select", "indices": [1]}, QUESTION_Q1),
        "try answering directly in the pane's own terminal")
finally:
    _srv.sys.stderr = sys.__stderr__
check("digit sent exactly once, never a blind resend",
      fake.sent_keys, ["1"])
log_text = _log.getvalue()
check("send-keys attempt was logged with the pane id and the key sent",
      f"pane={PANE_ID!r}" in log_text and "keys=('1',)" in log_text, True)
check("the settle refusal was logged too (diagnosable without a repeat "
      "of this investigation)",
      "settle refused" in log_text and f"pane={PANE_ID!r}" in log_text,
      True)

print("== FormCard bug regression (2026-09-27, 'question changed or gone' "
      "while the question was still visibly on screen): the client used to "
      "post the TRANSCRIPT's raw title/question (verbatim AskUserQuestion "
      "tool-input text) instead of the screen-parsed copy. Fixture below is "
      "a sanitised real capture (air-m1:w2:p2M, 'Disk gap' picker) — the "
      "SCREEN render normalizes whitespace/wrapping that the raw transcript "
      "text never goes through, so the two are never byte-identical even "
      "though the same question is genuinely still open. The refusal must "
      "also log posted-vs-fresh so this class of bug is diagnosable ==")
DISK_GAP_SCREEN = "\n".join([
    "────────────────────────────────────────",
    " ☐ Disk gap",
    "",
    "│ mbp-m4 is at 23 GB free, and e2e runs refuse below 30 GB. Building "
    "this branch will use about 5 GB",
    "│ more, leaving ~18 GB during the tests. How do I get it over the "
    "line?",
    "",
    "❯ 1. Delete 2 more items (Recommended)",
    "  2. Lower the limit only",
    "  3. Pause; I'll free space",
    "  4. Type something.",
    "────────────────────────────────────────",
    "  5. Chat about this",
    "",
    "Enter to select · ↑/↓ to navigate · Esc to cancel",
])
# A posted question that is NOT the one on screen (an older question's
# text). Since 2026-12-09 the parser drops the `│ ` bar in front of a wrapped
# question, so the raw transcript text of the SAME question now matches the
# screen; the refusal and its posted-vs-fresh log are proved with a genuinely
# different question instead.
DISK_GAP_TRANSCRIPT_QUESTION = {
    "title": "Disk gap",
    "question": (
        "mbp-m4 is at 23 GB free, and e2e runs refuse below 30 GB. "
        "Which branch should build first?"),
}
fake = FakeHerdr([DISK_GAP_SCREEN])
install_fake(fake)
_srv.sys.stderr = _log = __import__("io").StringIO()
try:
    check_raises(
        "a different question's text refuses while another question is "
        "open on screen",
        lambda: _srv.answer_pane_question(
            PANE_ID, {"type": "select", "indices": [1]},
            DISK_GAP_TRANSCRIPT_QUESTION),
        "question changed or gone")
finally:
    _srv.sys.stderr = sys.__stderr__
check("no key was ever sent — a mismatch refuses before touching the pane",
      fake.sent_keys, [])
log_text = _log.getvalue()
check("mismatch log names the pane", f"pane={PANE_ID!r}" in log_text, True)
check("mismatch log carries the posted title/question",
      "posted_title='Disk gap'" in log_text
      and "posted_question='mbp-m4 is at 23 GB" in log_text, True)
check("mismatch log carries the FRESH screen-parsed title/question too, "
      "read without the wrapped question's `│ ` bars",
      "fresh_title='Disk gap'" in log_text
      and "fresh_question='mbp-m4 is at 23 GB free" in log_text
      and "\\u2502" not in log_text.encode(
          "unicode_escape").decode("ascii"), True)
check("the same question's raw transcript text now matches the screen read",
      cp.parse_question_block(DISK_GAP_SCREEN.splitlines())["question"],
      "mbp-m4 is at 23 GB free, and e2e runs refuse below 30 GB. Building "
      "this branch will use about 5 GB more, leaving ~18 GB during the "
      "tests. How do I get it over the line?")

print()
if fails:
    print(f"{len(fails)} FAILURES")
    for f in fails:
        print(f"  - {f}")
    sys.exit(1)
print("all answer_pane_question stray-enter checks pass")
