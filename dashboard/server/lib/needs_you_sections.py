"""The ONE needs-you rule: which section every row is in, decided here only.

Agent Bar (Mac) and the web app both render `section` as given; neither
re-decides (contract: `.claude/needs-you-contract.md` in the main checkout,
pinned by the shared fixture `tests/fixtures/needs-you-contract.json`).

Pure: no I/O, no clock. `annotate()` writes fields onto the rows in place
(additive only, so an old client that ignores them keeps working) and returns
what the caller must act on (keys to auto-unpark) plus the counts.

Sections:
  needsYou        a needs-you entry (prompt, question, or a Desktop turn that
                  ended on a question, asleep sessions included), waited <= 3d
  olderQuestions  the same, waited longer: collapsed, still answerable
  working         no entry, hook says working or the screen is ACTIVE
  parked          the owner parked it (park store, keyed by pinKey); never
                  over working: a parked row seen working is unparked
  finished        live, nothing asked, not working: idle / turn done
  sleeping        an asleep Desktop session with no question
  suggested       (2026-12-13) idle pane where Claude drew a suggested next
                  message in the empty box: an offer, not an ask. Its own
                  group under Needs you, so it never pushes a real question
                  off-screen or inflates the needs-you count. Parked wins.
"""
import claude_sessions
import session_pins
from chief_dashboard_store import resolve_agent_row_id

OLDER_AFTER_SEC = 3 * 24 * 3600

NEEDS_YOU, OLDER, WORKING, PARKED, FINISHED, SLEEPING, SUGGESTED = (
    "needsYou", "olderQuestions", "working", "parked", "finished", "sleeping", "suggested")
SECTIONS = (NEEDS_YOU, OLDER, WORKING, PARKED, FINISHED, SLEEPING, SUGGESTED)

#: Lower = shown first inside Needs you.
REASON_RANK = {"feed-broken": 0, "permission": 1, "question": 2,
               "turn-end-question": 3, "login": 4, "waiting": 5, "typing": 6,
               "suggested": 7}

_WAIT_TO_REASON = {"question": "question", "approval": "permission", "login": "login"}


def entry_reason(entry):
    """Why a needs-you entry waits (one word, see REASON_RANK)."""
    if entry.get("kind") == "feed-broken":
        return "feed-broken"
    if entry.get("kind") == "typing":
        return "typing"
    if entry.get("kind") == "suggested":
        return "suggested"
    hook = entry.get("hookRequest")
    if hook:
        return "question" if hook.get("kind") == "question" else "permission"
    if entry.get("wrapUpQuestion"):
        return "turn-end-question"
    if entry.get("kind") == "question":
        return "question"
    return _WAIT_TO_REASON.get(entry.get("waitReason"), "waiting")


def entry_answer_mode(entry, reason):
    """Where the owner answers it."""
    if reason == "feed-broken":
        return None
    if reason in ("typing", "suggested"):
        # The draft card: Submit / Replace & send, or for a suggestion
        # Send suggestion / Edit & send (POST /api/session/draft, suggested).
        return "draft"  # Submit draft / Replace & send (POST /api/session/draft)
    if entry.get("hookRequest"):
        return "hook-card"
    if entry.get("wrapUpQuestion"):
        return "send-message"
    if entry.get("paneId"):
        return "terminal" if reason in ("login", "waiting") else "pane"
    source = entry.get("source") or ""
    if source == "claude-desktop":
        return "open-in-claude"
    if source.startswith("antigravity"):
        return "open-app"
    return "terminal"


#: `ask.kind`: what the entry waits on, so a client can always render it.
ASK_KINDS = ("feed-broken", "hook-question", "hook-permission", "picker", "preview",
             "permission", "plan", "wrap-up", "transcript-question", "login", "waiting", "draft",
             "suggestion")


def _opt(label, description=""):
    return {"label": str(label or ""), "description": str(description or "")}


def entry_ask(entry, answer_mode):
    """The one renderable summary of what an entry waits on:
    {kind, title, text, context, options:[{label, description}], multi, more, answerMode}.
    `text` is never empty (falls back to the entry's detail line); `options` is
    [] when the prompt has none a client can show; `more` = further questions
    queued behind this one. Interactive cards still use the raw fields
    (hookRequest / question / wrapUpQuestion); this is what every client shows
    when it has no richer card, so a waiting row never opens on an empty detail."""
    ask = {"kind": "waiting", "title": "", "text": "", "context": "", "options": [],
           "multi": False, "more": 0, "answerMode": answer_mode}
    hook = entry.get("hookRequest")
    perm = entry.get("permission")
    if entry.get("kind") == "feed-broken":
        ask["kind"] = "feed-broken"
    elif entry.get("kind") == "typing":
        d = entry.get("draft") or {}
        ask.update(kind="draft", title="Unsent draft", text=d.get("text") or "",
                   context=entry.get("lastMessage") or "")
    elif entry.get("kind") == "suggested":
        ask.update(kind="suggestion", title="Suggested by Claude", text=entry.get("suggestion") or "",
                   context=entry.get("lastMessage") or "")
    elif hook and hook.get("kind") == "question":
        qs = hook.get("questions") or []
        first = qs[0] if qs else {}
        ask.update(kind="hook-question", title=first.get("header") or "", text=first.get("question") or "",
                   options=[_opt(o.get("label"), o.get("description")) for o in first.get("options") or []],
                   multi=bool(first.get("multiSelect")), more=max(0, len(qs) - 1))
    elif hook:
        p = hook.get("permission") or {}
        ask.update(kind="hook-permission", title=p.get("title") or "", text=p.get("detail") or "",
                   options=[_opt(o.get("label")) for o in p.get("suggestions") or []])
    elif entry.get("wrapUpQuestion"):
        w = entry["wrapUpQuestion"]
        ask.update(kind="wrap-up", text=w.get("ask") or "", context=w.get("recap") or "",
                   options=[_opt(a.get("label")) for a in w.get("actions") or []])
    elif entry.get("question"):
        q = entry["question"]
        ask.update(kind="picker", title=q.get("title") or "", text=q.get("question") or "",
                   context=q.get("context") or "", multi=bool(q.get("multi")),
                   options=[_opt(o.get("label"), o.get("desc")) for o in q.get("options") or [] if not o.get("other")])
    elif entry.get("questionPreview"):
        q = entry["questionPreview"]
        ask.update(kind="preview", title=q.get("title") or "", text=q.get("question") or "",
                   multi=bool(q.get("multi")),
                   options=[_opt(o.get("label"), o.get("description")) for o in q.get("options") or []])
    elif entry.get("transcriptQuestion"):
        t = entry["transcriptQuestion"]
        ask.update(kind="transcript-question", title=t.get("header") or "", text=t.get("question") or "",
                   more=max(0, int(t.get("questionCount") or 1) - 1))
    elif perm:
        ask.update(kind="plan" if perm.get("kind") == "plan" else "permission",
                   title=perm.get("title") or "", text=perm.get("detail") or perm.get("title") or "",
                   options=[_opt(o.get("label")) for o in perm.get("options") or []])
    elif entry.get("waitReason") == "login":
        ask["kind"] = "login"
    elif entry.get("waitReason") == "approval":
        ask["kind"] = "permission"
    if not ask["text"].strip():
        ask["text"] = entry.get("detail") or entry.get("label") or "waiting for you"
    return ask


def _is_working(agent):
    return agent.get("hookState") == "working" or agent.get("screenState") == "ACTIVE"


def _agent_pin_key(agent):
    return session_pins.pin_key(agent.get("machine"), agent.get("cwd"), agent.get("label"))


def sleeping_row_id(session):
    return session.get("cliSessionId") or session.get("desktopSessionId")


def sleeping_entry(session, now):
    """A needs-you entry for an asleep Desktop session whose last turn ended
    on a question. Same shape as a live status-only wrap-up entry, so every
    client's existing wrap-up card answers it (a message wakes the session)."""
    q = session["wrapUpQuestion"]
    since = max(0.0, now - session["lastActiveTs"]) if session.get("lastActiveTs") else None
    return {
        "kind": "blocked", "urgency": 1, "label": session.get("label") or "",
        "paneId": None, "detail": q.get("ask") or "", "sinceSec": since,
        "identity": session.get("cliSessionId"), "permission": None,
        "source": "claude-desktop", "agentSession": session.get("cliSessionId"),
        "openUrl": session.get("openUrl"), "wrapUpQuestion": q,
        "waitReason": "question", "machine": "local", "asleep": True,
    }


def _entry_index(needs_you):
    by_pane, by_session = {}, {}
    for e in needs_you:
        if e.get("kind") == "feed-broken":
            continue
        if e.get("paneId"):
            by_pane.setdefault(e["paneId"], e)
        else:
            sess = e.get("agentSession") or e.get("identity")
            if sess:
                by_session.setdefault(sess, e)
    return by_pane, by_session


def _waiting_section(since_sec, parked, reason=None):
    if parked:
        return PARKED
    if reason == "suggested":
        return SUGGESTED  # an offer never ages into Older questions
    return OLDER if (since_sec or 0) > OLDER_AFTER_SEC else NEEDS_YOU


def annotate(agents, needs_you, sleeping, parked_keys, now, stale_machines=()):
    """Decide every row's section. Mutates `agents`, `sleeping` and the
    entries of `needs_you` in place; appends entries for asleep questions to
    `needs_you` and sorts it by `order`. Returns {"counts", "unpark"}."""
    parked_keys = set(parked_keys or ())
    stale = set(stale_machines or ())
    counts = {s: 0 for s in SECTIONS}
    unpark = set()

    # Asleep Desktop sessions that ended on a question become entries first,
    # so they are ranked with everything else.
    for s in sleeping:
        if s.get("wrapUpQuestion") and sleeping_row_id(s):
            needs_you.append(sleeping_entry(s, now))

    by_pane, by_session = _entry_index(needs_you)

    for a in agents:
        if a.get("residue"):
            continue
        a["rowId"] = a.get("rowId") or resolve_agent_row_id(a)
        key = _agent_pin_key(a)
        a["pinKey"] = key
        a["feedStale"] = (a.get("machine") or "local") in stale
        status_only = claude_sessions.is_status_only_row(a)
        entry = (by_session.get(a.get("agentSession")) if status_only
                 else by_pane.get(a.get("paneId")))
        is_parked = key in parked_keys
        if entry is not None:
            reason = entry_reason(entry)
            section = _waiting_section(entry.get("sinceSec"), is_parked, reason)
            entry["rowId"], entry["pinKey"] = a["rowId"], key
            a["reason"], a["answerMode"] = reason, entry_answer_mode(entry, reason)
        elif _is_working(a):
            section, a["reason"], a["answerMode"] = WORKING, None, None
            if is_parked:
                unpark.add(key)
        else:
            section = PARKED if is_parked else FINISHED
            a["reason"], a["answerMode"] = None, None
        a["section"] = section
        counts[section] += 1

    asleep_by_session = {e.get("agentSession"): e for e in needs_you if e.get("asleep")}
    for s in sleeping:
        rid = sleeping_row_id(s)
        key = session_pins.pin_key("local", s.get("cwd"), s.get("label"))
        s["rowId"], s["pinKey"], s["feedStale"] = rid, key, False
        entry = asleep_by_session.get(s.get("cliSessionId")) if s.get("wrapUpQuestion") else None
        if entry is not None:
            entry["rowId"], entry["pinKey"] = rid, key
            s["section"] = _waiting_section(entry.get("sinceSec"), key in parked_keys)
            s["reason"], s["answerMode"] = "turn-end-question", "send-message"
        else:
            s["section"], s["reason"], s["answerMode"] = SLEEPING, None, None
        counts[s["section"]] += 1

    section_by_entry = {}
    for a in list(agents) + list(sleeping):
        if a.get("section") in (NEEDS_YOU, OLDER, PARKED, SUGGESTED) and a.get("reason"):
            section_by_entry[a["rowId"]] = a["section"]
    for e in needs_you:
        reason = entry_reason(e)
        e["reason"] = reason
        e["answerMode"] = entry_answer_mode(e, reason)
        e["ask"] = entry_ask(e, e["answerMode"])
        e.setdefault("rowId", None)
        e.setdefault("pinKey", None)
        e.setdefault("asleep", False)
        if reason == "feed-broken":
            e["section"] = NEEDS_YOU
        else:
            e["section"] = section_by_entry.get(e["rowId"]) or _waiting_section(
                e.get("sinceSec"), e.get("pinKey") in parked_keys, reason)
    needs_you.sort(key=lambda e: (REASON_RANK.get(e["reason"], 9), -(e.get("sinceSec") or 0)))
    for i, e in enumerate(needs_you):
        e["order"] = i
    return {"counts": counts, "unpark": sorted(k for k in unpark if k)}


def stale_machines(feeds_snap, local_machine, machines):
    """Machines whose agent list or screen feed is broken: their rows are the
    last known reading (`feedStale`), not a fresh one."""
    out = []
    for m in [local_machine] + list(machines or []):
        names = ("herdr", "paneScreen") if m == local_machine else (f"herdr:{m}", f"paneScreen:{m}")
        if any((feeds_snap.get(n) or {}).get("broken") and not (feeds_snap.get(n) or {}).get("warming")
               for n in names):
            out.append(m)
    return out
