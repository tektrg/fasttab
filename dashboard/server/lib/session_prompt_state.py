#!/usr/bin/env python3
"""Is a Claude prompt still on screen? Read from the session's own
`~/.claude/sessions/<pid>.json` (status busy|waiting|idle + statusUpdatedAt ms).

Shared by the dashboard's pending store (hook_permissions.py) and the
PermissionRequest hook itself (hooks/agentbar-permission-hook.py, which
imports this file to decide whether re-sending its prompt still makes sense).
Stdlib only, no I/O: both callers pass the session file dict they read.
"""

#: Session-file `entrypoint`s whose prompt Claude shows while the hook runs
#: (so a hook that keeps running never stalls the agent).
PROMPT_SHOWING_ENTRYPOINTS = frozenset({"cli", "claude-desktop"})

#: Of those, the ones that ALSO show a subagent's prompt (hook payload has
#: `agent_id`) while hooks run. Claude Desktop runs Claude Code with
#: `--permission-prompt-tool=stdio`: the `can_use_tool` request to the app
#: (it draws "From a subagent") and the PermissionRequest hooks start at the
#: same moment and race (read from Claude Code 2.1.335's source). The terminal
#: CLI shows a background subagent's prompt only AFTER every hook returned
#: (measured 2.1.283), so holding one there would stall the agent.
SUBAGENT_PROMPT_SHOWING_ENTRYPOINTS = frozenset({"claude-desktop"})

#: How long one prompt can stay answerable through the hook bridge. The hook's
#: settings entry carries this as its timeout (Claude kills the hook after it);
#: the hook stops re-sending an hour before, the dashboard expires it then.
#: A Desktop question is often left open for days (2026-12-07: three were 43h
#: old, past the old 24h, and lost their Answer). Under JS's 24.8-day timer cap.
HOOK_LIFETIME_SEC = 7 * 24 * 3600

#: A fresh `waiting` write this soon after the prompt started is the SAME
#: prompt's status landing late; later than this it is the next prompt (the
#: one we care about got answered in Claude and the session moved on).
WAITING_REWRITE_GRACE_SEC = 1.0


def shows_own_prompt(session_entry, session_id, subagent=False):
    """True when `session_entry` is `session_id`'s file and Claude shows that
    session's prompts itself while hooks run (interactive CLI / Desktop) —
    for a `subagent` prompt, only where that holds for subagents too."""
    allowed = SUBAGENT_PROMPT_SHOWING_ENTRYPOINTS if subagent else PROMPT_SHOWING_ENTRYPOINTS
    return (isinstance(session_entry, dict)
            and session_entry.get("sessionId") == session_id
            and session_entry.get("entrypoint") in allowed)


def pick_session_entry(entries, session_id, claude_pid=None, pid_alive=None):
    """The ONE session file for `session_id` among `entries`. A session id can
    have 2 live claude processes (a resume/fork in a second pane), each with
    its own <pid>.json; "last one wins" can land on the stale idle copy and
    keep an answered prompt pending. Rule: drop entries whose pid is dead
    (`pid_alive(pid)` -> bool), prefer the pid that raised the prompt
    (`claude_pid`), else the newest statusUpdatedAt."""
    matches = [e for e in entries or [] if isinstance(e, dict) and e.get("sessionId") == session_id]
    if pid_alive is not None:
        matches = [e for e in matches if pid_alive(e.get("pid"))]
    if not matches:
        return None
    for entry in matches:
        if claude_pid is not None and entry.get("pid") == claude_pid:
            return entry
    def newest(e):
        ms = e.get("statusUpdatedAt")
        return ms if isinstance(ms, (int, float)) and not isinstance(ms, bool) else float("-inf")
    return max(matches, key=newest)


def session_moved_on(session_entry, prompt_started_at):
    """The session's status changed after the prompt started (wall-clock
    seconds): that prompt is gone. `waiting` again counts too once past the
    rewrite grace — that is the NEXT prompt. No file / no timestamp -> False."""
    if not isinstance(session_entry, dict):
        return False
    status_ms = session_entry.get("statusUpdatedAt")
    if not isinstance(status_ms, (int, float)) or status_ms / 1000.0 <= prompt_started_at:
        return False
    if session_entry.get("status") != "waiting":
        return True
    return status_ms / 1000.0 - prompt_started_at > WAITING_REWRITE_GRACE_SEC


def prompt_may_still_be_up(session_entry, prompt_started_at):
    """Hook side: re-sending this prompt can still help. A file with no
    statusUpdatedAt can't date a status change, so there only `waiting`
    counts — else a hook would re-send for up to its whole retry window
    after the prompt was answered while the dashboard stayed down."""
    if not isinstance(session_entry, dict):
        return False
    if not isinstance(session_entry.get("statusUpdatedAt"), (int, float)):
        return session_entry.get("status") == "waiting"
    return not session_moved_on(session_entry, prompt_started_at)


def prompt_still_waiting(session_entry, prompt_started_at):
    """The session file says a prompt is up and it is (still) this one."""
    return (isinstance(session_entry, dict) and session_entry.get("status") == "waiting"
            and not session_moved_on(session_entry, prompt_started_at))
