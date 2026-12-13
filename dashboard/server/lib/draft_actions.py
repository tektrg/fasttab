"""Submit / Replace & send an unsent draft in a Claude Code pane's input box.

Needs you "Typing" rows (chief_dashboard_views.build_needs_you, reason
`typing`, answerMode `draft`) offer two actions, POST /api/session/draft:

  submit   press Enter on the draft exactly as it is — only when the box
           still holds the draft the owner saw (whitespace-insensitive).
  replace  clear the box, type the owner's edited text, press Enter — also
           only when the box still holds the draft the owner saw, so text
           typed in the terminal meanwhile is never thrown away unseen.

Keys, verified 2026-12-12 on a throwaway Claude Code pane:
  * ctrl+c clears the WHOLE box, multi-line included, in one press, and shows
    "ctrl+c again to exit" for ~2 s — a second ctrl+c in that window quits
    Claude, so it is sent ONCE and never repeated. While a turn runs ctrl+c
    interrupts it: refused unless the fresh screen is idle.
  * ctrl+u only deletes to the start of the current row (leaves the rows
    above): not usable for a multi-line draft.
  * ctrl+j inserts a newline in the box (Enter submits).
  * long text (~1.7k chars) sent at once is collapsed to `[Pasted text #1]`.

Never auto-submits: every key here follows an explicit owner action. Pure over
an injected `io` (read_plain, read_ansi, send_keys, send_text, sleep) so the
whole sequence is tested without a pane.
"""
import classify_pane

#: How long to wait for the box to read empty after ctrl+c / Enter.
SETTLE_SEC = 4.0
POLL_SEC = 0.4
REPLACE_MAX_CHARS = 8000
_EXIT_HINT = "again to exit"


def refused(error, code="refused"):
    """Nothing was typed into the pane."""
    return {"ok": False, "error": error, "code": code, "typed": False}


#: Two reads this far apart: a running turn redraws (spinner clock, streamed
#: text); an idle screen does not.
MOTION_GAP_SEC = 0.7




def turn_running(io, plain):
    """Is a turn running RIGHT NOW? Any one sign is enough (a false "running"
    only costs a refusal; a false "idle" lets ctrl+c interrupt real work)."""
    state, _signal = classify_pane.classify("\n".join(plain[-40:]))
    if state == "ACTIVE":
        return True
    if classify_pane.spinner_above_box(plain):
        return True
    above = classify_pane.screen_above_box(plain)
    if any("esc to interrupt" in l for l in plain[-10:]):
        return True
    io["sleep"](MOTION_GAP_SEC)
    return classify_pane.screen_above_box(io["read_plain"]()) != above


def _fresh(io):
    """(state, draft, plain_lines, ansi_lines) from fresh reads, or a refusal dict."""
    plain = io["read_plain"]()
    if classify_pane.parse_question_block(plain[-100:]) is not None:
        return refused("refused: a question picker is open on that pane — answer it first", "prompt-open")
    state, _signal = classify_pane.classify("\n".join(plain[-40:]))
    if state == "NEEDS_HUMAN":
        return refused("refused: a prompt is open on that pane — answer it first", "prompt-open")
    if state == "NEEDS_LOGIN":
        return refused("refused: that session is logged out — run /login in its pane", "login")
    if state == "ACTIVE" or turn_running(io, plain):
        return refused("refused: the agent is working — your draft stays in the box; "
                       "send it when the turn ends", "working")
    ansi = io["read_ansi"]()
    return state, classify_pane.parse_composer_draft(ansi), plain, ansi


def _check_seen(draft, seen):
    if draft is None:
        return refused("the input box is empty now — the draft was already sent or cleared", "no-draft")
    if classify_pane.draft_key(draft["text"]) != classify_pane.draft_key(seen):
        return refused("draft changed in the terminal — reopen it to see the current text", "draft-changed")
    return None


def _wait_until(io, predicate):
    """Poll fresh ANSI reads until predicate(lines) or SETTLE_SEC passes."""
    waited = 0.0
    lines = io["read_ansi"]()
    while not predicate(lines) and waited < SETTLE_SEC:
        io["sleep"](POLL_SEC)
        waited += POLL_SEC
        lines = io["read_ansi"]()
    return lines, predicate(lines)


def _box_empty(lines):
    """The live box is drawn, holds no typed text, and the "ctrl+c again to
    exit" window has closed (typing into it is then plain typing again)."""
    plain = [classify_pane._plain(l) for l in lines]
    if classify_pane._input_box_rows(plain) is None:
        return False
    if classify_pane.parse_composer_draft(lines) is not None:
        return False
    return not any(_EXIT_HINT in l for l in plain[-8:])


def _draft_gone(lines, key):
    d = classify_pane.parse_composer_draft(lines)
    return d is None or classify_pane.draft_key(d["text"]) != key


def submit(io, seen):
    got = _fresh(io)
    if isinstance(got, dict):
        return got
    _state, draft, _plain, _ansi = got
    bad = _check_seen(draft, seen)
    if bad:
        return bad
    io["send_keys"]("enter")
    _lines, gone = _wait_until(io, lambda l: _draft_gone(l, classify_pane.draft_key(draft["text"])))
    if not gone:
        return {"ok": False, "error": "NOT SUBMITTED — the draft is still in the input box", "code": "stuck"}
    return {"ok": True, "state": "sent", "reason": "verified — the draft left the input box", "text": draft["text"]}


def validate_replacement(text):
    """(ok, cleaned_or_reason). Newlines are allowed (typed as ctrl+j);
    terminal control characters and slash commands are not."""
    import chief_dashboard_actions as actions
    cleaned = (text or "").replace("\t", " ").replace("\r\n", "\n").replace("\r", "\n").strip()
    if not cleaned:
        return False, "refused: empty message — nothing to send"
    for line in cleaned.split("\n"):
        bad = actions.find_terminal_control_char(line)
        if bad is not None:
            return False, (f"refused: control character {bad!r} — it would act as a "
                           "keystroke in the pane, not as text")
    if cleaned.startswith("/") and not actions.is_allowed_slash_command(cleaned):
        return False, "refused: slash commands need the two-enter dance — they stay in the terminal"
    if len(cleaned) > REPLACE_MAX_CHARS:
        return False, f"refused: {len(cleaned)} chars is too long (limit {REPLACE_MAX_CHARS})"
    return True, cleaned


def replace_and_send(io, seen, text):
    ok, cleaned = validate_replacement(text)
    if not ok:
        return refused(cleaned, "bad-text")
    got = _fresh(io)
    if isinstance(got, dict):
        return got
    _state, draft, _plain, _ansi = got
    bad = _check_seen(draft, seen)
    if bad:
        return bad
    # One ctrl+c, right after the idle check: clears the whole box. Never a
    # second one (it would quit Claude).
    io["send_keys"]("ctrl+c")
    _lines, cleared = _wait_until(io, _box_empty)
    if not cleared:
        return {"ok": False, "code": "not-cleared", "typed": False,
                "error": "could not clear the input box — nothing was typed; check the pane"}
    rows = cleaned.split("\n")
    for i, row in enumerate(rows):
        if row:
            io["send_text"](row)
        if i < len(rows) - 1:
            io["send_keys"]("ctrl+j")
    want = classify_pane.draft_key(cleaned)

    def landed(lines):
        d = classify_pane.parse_composer_draft(lines)
        return d is not None and (classify_pane.draft_key(d["text"]) == want or d["collapsed"])
    _lines, ok_typed = _wait_until(io, landed)
    if not ok_typed:
        return {"ok": False, "code": "not-landed",
                "error": "NOT SUBMITTED — the new text did not land in the input box as typed; check the pane"}
    io["send_keys"]("enter")
    _lines, gone = _wait_until(io, lambda l: classify_pane.parse_composer_draft(l) is None)
    if not gone:
        return {"ok": False, "code": "stuck", "error": "NOT SUBMITTED — the text is stuck in the input box"}
    return {"ok": True, "state": "sent", "reason": "verified — replaced the draft and the box drained",
            "text": cleaned}


# ── Claude's suggested next message (Needs you "Suggested") ─────────────────
#
# Keys verified 2026-12-13 on a throwaway Claude Code pane: Enter on the empty
# box does NOT send the dim suggestion (nothing happens); Tab (or →) fills it
# in as plain text, then Enter sends it. Typing replaces the suggestion, so
# Edit & send needs no clearing — and never a ctrl+c (a 2nd one quits Claude).


def _check_suggestion(ansi, seen):
    """None when the box still shows exactly the suggestion the owner saw and
    nothing typed (typed text would be sent or joined), else a refusal."""
    if classify_pane.parse_composer_draft(ansi) is not None:
        return refused("suggestion changed — there is typed text in the input box now; "
                       "reopen it to see the current state", "suggestion-changed")
    shown = classify_pane.parse_composer_suggestion(ansi)
    if shown is None:
        return refused("suggestion changed — Claude no longer shows a suggestion in that pane",
                       "suggestion-changed")
    if classify_pane.draft_key(shown["text"]) != classify_pane.draft_key(seen):
        return refused("suggestion changed — Claude shows a different one now; reopen it to see it",
                       "suggestion-changed")
    return None


def submit_suggestion(io, seen):
    """Send suggestion: Tab fills it in as typed text, Enter sends it."""
    got = _fresh(io)
    if isinstance(got, dict):
        return got
    _state, _draft, _plain, ansi = got
    bad = _check_suggestion(ansi, seen)
    if bad:
        return bad
    want = classify_pane.draft_key(seen)
    io["send_keys"]("tab")

    def filled(lines):
        d = classify_pane.parse_composer_draft(lines)
        return d is not None and classify_pane.draft_key(d["text"]) == want
    _lines, ok_filled = _wait_until(io, filled)
    if not ok_filled:
        return {"ok": False, "code": "not-landed",
                "error": "NOT SUBMITTED — Tab did not fill the suggestion into the input box; check the pane"}
    io["send_keys"]("enter")
    _lines, gone = _wait_until(io, lambda l: _draft_gone(l, want))
    if not gone:
        return {"ok": False, "code": "stuck", "error": "NOT SUBMITTED — the suggestion is stuck in the input box"}
    return {"ok": True, "state": "sent", "reason": "verified — the suggestion was sent and the box drained",
            "text": seen}


def edit_and_send(io, seen, text):
    """Edit & send: type the owner's text over the suggestion (typing replaces
    it), Enter. Only while the box still shows the suggestion they saw."""
    ok, cleaned = validate_replacement(text)
    if not ok:
        return refused(cleaned, "bad-text")
    got = _fresh(io)
    if isinstance(got, dict):
        return got
    _state, _draft, _plain, ansi = got
    bad = _check_suggestion(ansi, seen)
    if bad:
        return bad
    rows = cleaned.split("\n")
    for i, row in enumerate(rows):
        if row:
            io["send_text"](row)
        if i < len(rows) - 1:
            io["send_keys"]("ctrl+j")
    want = classify_pane.draft_key(cleaned)

    def landed(lines):
        d = classify_pane.parse_composer_draft(lines)
        return d is not None and (classify_pane.draft_key(d["text"]) == want or d["collapsed"])
    _lines, ok_typed = _wait_until(io, landed)
    if not ok_typed:
        return {"ok": False, "code": "not-landed",
                "error": "NOT SUBMITTED — the text did not land in the input box as typed; check the pane"}
    io["send_keys"]("enter")
    _lines, gone = _wait_until(io, lambda l: _draft_gone(l, want))
    if not gone:
        return {"ok": False, "code": "stuck", "error": "NOT SUBMITTED — the text is stuck in the input box"}
    return {"ok": True, "state": "sent", "reason": "verified — typed over the suggestion and the box drained",
            "text": cleaned}
