"""POST /api/mdly/webhook — mdly (the Markdown editor) tells the agent that
owns a doc that the human acted on it, so the agent wakes up on its own.

mdly POSTs a pointer-only payload (contract: mdly repo
`packages/cli/README.md`, "Send to agent" and "Review flow"):
  - `agent.send`             — human pressed "Send to agent" (N edits, M comments)
  - `agent.property_changed` — human changed front matter (e.g. review:
                               needs-review -> changes-requested)

We type ONE short plain-text line into that agent's session through the
normal Send-message path (`_send_message_unless_compacting` in the server):
same message_gate (Claude panes only), compact lock, picker/permission
refusals and verify. Busy panes get the line queued (confirm=True).

TARGET: `agent.meta.herdrPaneId` (captured by `mdly watch` from
HERDR_PANE_ID). Matched against live agent rows' `paneId`: the bare id
(local pane) or `<machine>:<id>` for `agent.machine` / `meta.sshHost` when
that machine is in the dashboard's machines config. Exactly one live row
must match; none / several / unknown -> 202 `delivered:false` with a
reason, logged to stderr (no notification feed yet).

UNTRUSTED: every payload field is data. Interpolated values lose control
chars/newlines and are length-capped; the message never goes through a
shell (herdr types it as literal text).

AUTH: loopback listener only. Optional shared token: if
`<CONFIG_HOME>/mdly-webhook-token` exists (regular file), requests must
carry `Authorization: Bearer <token>`; mdly sends it from webhook.json.
"""
import hmac
import json
import os
import re
import sys
import time

import dashboard_config

PATH = "/api/mdly/webhook"
TOKEN_FILE_ENV = "AGENT_DASHBOARD_MDLY_TOKEN_FILE"
MAX_BODY_BYTES = 64 * 1024
TYPES = ("agent.send", "agent.property_changed")
_CTRL_RE = re.compile(r"[\x00-\x1f\x7f-\x9f  ]+")
CAP_PATH = 200
CAP_WORD = 40


def token_path():
    return os.environ.get(TOKEN_FILE_ENV) or os.path.join(
        dashboard_config.CONFIG_HOME, "mdly-webhook-token")


def load_token():
    """Configured token or None (no file = no token required)."""
    p = token_path()
    try:
        if os.path.islink(p) or not os.path.isfile(p):
            return None
        with open(p) as f:
            tok = f.read().strip()
        return tok or None
    except OSError:
        return None


def clean(value, cap):
    """Untrusted value -> one safe line: control chars/newlines become a
    space, collapsed, capped. Non-strings -> ''."""
    if not isinstance(value, str):
        return ""
    s = " ".join(_CTRL_RE.sub(" ", value).split())
    return s if len(s) <= cap else s[: cap - 1] + "…"


def _count(value):
    return value if isinstance(value, int) and not isinstance(value, bool) and 0 <= value < 10**6 else 0


def validate(obj):
    """Payload dict or raises ValueError (safe-to-echo message)."""
    if not isinstance(obj, dict):
        raise ValueError("body must be a JSON object")
    if obj.get("type") not in TYPES:
        raise ValueError(f"type must be one of {', '.join(TYPES)}")
    if not clean(obj.get("path"), CAP_PATH):
        raise ValueError("missing path")
    agent = obj.get("agent")
    if agent is not None and not isinstance(agent, dict):
        raise ValueError("agent must be an object or null")
    return obj


def compose(p):
    """The one line typed to the agent."""
    path = clean(p.get("path"), CAP_PATH)
    events = clean(p.get("eventsFile"), CAP_PATH) or "(none)"
    if p["type"] == "agent.send":
        return (f"[mdly] human sent {_count(p.get('changes'))} edits / "
                f"{_count(p.get('comments'))} comments on {path}; events: {events}")
    field = clean(p.get("field"), CAP_WORD) or "property"
    frm = clean(p.get("from"), CAP_WORD) or "(empty)"
    to = clean(p.get("to"), CAP_WORD) or "(empty)"
    return (f"[mdly] {field} of {path} changed {frm} -> {to}. Read comments via "
            f"mdly MCP (list_threads path={path}); events: {events}")


def pane_keys(payload, machines):
    """Candidate dashboard pane keys for the payload's agent, or []."""
    agent = payload.get("agent") or {}
    meta = agent.get("meta") if isinstance(agent.get("meta"), dict) else {}
    pane = meta.get("herdrPaneId")
    if not isinstance(pane, str) or not pane or _CTRL_RE.search(pane) or len(pane) > 64:
        return []
    keys = [pane]
    for m in (agent.get("machine"), meta.get("sshHost")):
        if isinstance(m, str) and m in (machines or {}):
            keys.append(f"{m}:{pane}")
    return keys


def match_row(agents, keys, row_id_of):
    """(row_id, None) for exactly one live row whose paneId is in keys,
    else (None, reason)."""
    if not keys:
        return None, "no herdr pane in agent.meta (start `mdly watch` inside herdr)"
    hits = {row_id_of(a) for a in agents if a.get("paneId") in keys}
    hits.discard(None)
    if not hits:
        return None, "no live agent on that pane"
    if len(hits) > 1:
        return None, "pane matches several rows"
    return hits.pop(), None


def _log(msg):
    print(f"[mdly-webhook {time.strftime('%H:%M:%S')}] {msg}", file=sys.stderr, flush=True)


def handle_post(path, read_raw_body, is_remote_listener, client_host, auth_header,
                resolve_target, send):
    """Route POST /api/mdly/webhook -> (json, status) or None.

    resolve_target(keys) -> (row_id, reason); send(row_id, text) -> result
    dict from the Send-message path. Injected so tests never touch a pane."""
    if path != PATH:
        return None
    if is_remote_listener or client_host not in ("127.0.0.1", "::1", "::ffff:127.0.0.1"):
        return {"ok": False, "error": "loopback only"}, 403
    token = load_token()
    if token:
        given = auth_header or ""
        if not hmac.compare_digest(given.encode(), f"Bearer {token}".encode()):
            return {"ok": False, "error": "bad or missing token"}, 401
    try:
        raw = read_raw_body() or b""
        if len(raw) > MAX_BODY_BYTES:
            raise ValueError("body too large")
        payload = validate(json.loads(raw or b"null"))
    except ValueError as e:
        return {"ok": False, "error": f"invalid payload: {e}"[:200]}, 400
    text = compose(payload)
    row_id, reason = resolve_target(payload)
    if not row_id:
        _log(f"not delivered ({reason}): {text}")
        return {"ok": True, "delivered": False, "reason": reason, "message": text}, 202
    try:
        result = send(row_id, text) or {}
    except Exception as e:  # never 500 back to mdly
        result = {"ok": False, "error": str(e)}
    if not result.get("ok"):
        why = result.get("error") or result.get("reason") or "send refused"
        _log(f"send to {row_id} failed ({why}): {text}")
        return {"ok": True, "delivered": False, "rowId": row_id,
                "reason": str(why)[:200], "message": text}, 202
    return {"ok": True, "delivered": True, "rowId": row_id,
            "state": result.get("state"), "message": text}, 200
