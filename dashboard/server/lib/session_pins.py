"""Pinned agents: sessions the owner keeps at the top of the web home screen.

One store, owned by this server (one JSON file in the config folder), so the phone
and every desktop browser show the same pins. AgentBar (Swift) has no session pin;
its pin badge marks a routed Parklet note, a different thing.

A pin names a session by a key that survives restarts, not by its row id (a new
Claude session gets a new id): `machine|project|name`, where project is the
checkout folder name (`parklet_chief.project_key`, worktrees count as their
checkout) and name is the row label, lowercased. The server stamps `pinKey` on
board rows and sleeping sessions (`annotate`); clients only echo keys back.

  GET  /api/pins  -> {ok, pins: [{key, name, machine, project, pinnedAt}], max}
  POST /api/pins  {action: "pin", key, name} | {action: "unpin", key}
                  -> {ok, pins, max} | 400 bad input | 409 limit reached

Newest pin first. Both actions are idempotent (pinning a pinned key keeps its
place, unpinning a missing key is a no-op), so two devices acting at once both
land. A pin outlives its session: the client shows it as "not running" until
the owner unpins it.
"""
import json
import os
import threading
import time

import dashboard_config
import parklet_chief

PATH = "/api/pins"
FILE_NAME = "pins.json"
MAX_PINS = 8
KEY_MAX = 400
NAME_MAX = 120
_lock = threading.Lock()


def _file():
    return os.path.join(dashboard_config.CONFIG_HOME, FILE_NAME)


def pin_key(machine, cwd, name):
    """The stable identity of a session; None when it has no name to follow."""
    # The board's label marks the focused row with a trailing " •": not part
    # of the name (else a pin/park made while focused never matches again).
    name = str(name or "").strip().removesuffix(" •").strip().lower()
    if not name:
        return None
    project = parklet_chief.project_key(cwd) if cwd else ""
    return f"{str(machine or 'local').strip().lower()}|{project}|{name}"


def _row_name(row):
    values = row.get("values") or {}
    label = values.get("derived:label")
    if isinstance(label, str) and label:
        return label
    return (row.get("derived") or {}).get("label")


def annotate(board_rows, sleeping):
    """Stamp `pinKey` on board rows and sleeping Desktop sessions (in place)."""
    for r in board_rows or []:
        d = r.get("derived") or {}
        key = pin_key(d.get("machine"), d.get("cwd"), _row_name(r))
        if key:
            r["pinKey"] = key
    for s in sleeping or []:
        key = pin_key("local", s.get("cwd"), s.get("label"))
        if key:
            s["pinKey"] = key


def _valid(p):
    return (isinstance(p, dict) and isinstance(p.get("key"), str) and isinstance(p.get("name"), str)
            and isinstance(p.get("pinnedAt"), (int, float)) and not isinstance(p.get("pinnedAt"), bool))


def load():
    try:
        with open(_file()) as f:
            data = json.load(f)
    except (OSError, ValueError):
        return []
    pins = [p for p in data if _valid(p)] if isinstance(data, list) else []
    return sorted(pins, key=lambda p: -p["pinnedAt"])[:MAX_PINS]


def _save(pins):
    os.makedirs(os.path.dirname(_file()), exist_ok=True)
    tmp = f"{_file()}.{os.getpid()}.tmp"
    with open(tmp, "w") as f:
        json.dump(pins, f, indent=1)
    os.replace(tmp, _file())


class LimitError(ValueError):
    pass


def _parts(key):
    if not isinstance(key, str) or not key or len(key) > KEY_MAX or "\n" in key or key.count("|") < 2:
        raise ValueError("key must be a pinKey from the board")
    machine, project, name = key.split("|", 2)
    if not machine or not name.strip():
        raise ValueError("key must be a pinKey from the board")
    return machine, project, name


def pin(key, name):
    machine, project, _ = _parts(key)
    name = name.strip() if isinstance(name, str) else ""
    if not name or len(name) > NAME_MAX:
        raise ValueError("name must be the row label")
    with _lock:
        pins = load()
        if any(p["key"] == key for p in pins):
            return pins
        if len(pins) >= MAX_PINS:
            raise LimitError(f"at most {MAX_PINS} pinned agents; unpin one first")
        pins.insert(0, {"key": key, "name": name, "machine": machine, "project": project,
                        "pinnedAt": time.time()})
        _save(pins)
        return pins


def unpin(key):
    _parts(key)
    with _lock:
        pins = load()
        kept = [p for p in pins if p["key"] != key]
        if len(kept) != len(pins):
            _save(kept)
        return kept


def _reply(pins):
    return {"ok": True, "pins": pins, "max": MAX_PINS}


def handle_get(path):
    return (_reply(load()), 200) if path == PATH else None


def handle_post(path, read_body):
    if path != PATH:
        return None
    try:
        body = read_body()
        if not isinstance(body, dict):
            raise ValueError("body must be an object")
        action = body.get("action")
        if action == "pin":
            return _reply(pin(body.get("key"), body.get("name"))), 200
        if action == "unpin":
            return _reply(unpin(body.get("key"))), 200
        raise ValueError("action must be pin or unpin")
    except LimitError as e:
        return {"ok": False, "error": str(e), "code": "pin-limit", "pins": load(), "max": MAX_PINS}, 409
    except ValueError as e:
        return {"ok": False, "error": str(e)}, 400
