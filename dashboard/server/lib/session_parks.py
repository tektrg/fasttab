"""Parked agents: rows the owner set aside, shared by Agent Bar (Mac) and web.

One store, owned by this server (`parked.json` in the config folder), keyed by
the same stable identity as pins (`session_pins.pin_key`: machine|project|
label), so parking on the phone clears the row on the Mac within one tick.
Replaces Agent Bar's local `parkedAgentIDs` list (migrated by Agent Bar on
first run with one batch POST).

The section a parked row lands in is decided in `needs_you_sections`; a
parked row seen working is unparked there (`unpark_many`).

  GET  /api/parked -> {ok, parked: [{key, parkedAt}]}
  POST /api/parked {action: "park"|"unpark", keys: [pinKey, ...]} (or `key`)
                   -> {ok, parked} | 400 bad input

Idempotent: parking a parked key keeps it, unparking a missing key is a no-op.
"""
import json
import os
import threading
import time

import dashboard_config

PATH = "/api/parked"
FILE_NAME = "parked.json"
#: Keys outlive their sessions (a later session with the same name stays
#: parked until it works); the oldest go first past this cap.
MAX_PARKED = 300
KEY_MAX = 400
MAX_BATCH = 200
_lock = threading.Lock()


def _file():
    return os.path.join(dashboard_config.CONFIG_HOME, FILE_NAME)


def _valid(p):
    return (isinstance(p, dict) and isinstance(p.get("key"), str) and p["key"]
            and isinstance(p.get("parkedAt"), (int, float)) and not isinstance(p.get("parkedAt"), bool))


def load():
    try:
        with open(_file()) as f:
            data = json.load(f)
    except (OSError, ValueError):
        return []
    return [p for p in data if _valid(p)] if isinstance(data, list) else []


def keys():
    return {p["key"] for p in load()}


def _save(parked):
    os.makedirs(os.path.dirname(_file()), exist_ok=True)
    tmp = f"{_file()}.{os.getpid()}.{threading.get_ident()}.tmp"
    with open(tmp, "w") as f:
        json.dump(parked, f, indent=1)
    os.replace(tmp, _file())


def _check_key(key):
    if (not isinstance(key, str) or not key or len(key) > KEY_MAX or "\n" in key
            or key.count("|") < 2):
        raise ValueError("key must be a pinKey from the dashboard")
    return key


def park_many(new_keys):
    new_keys = [_check_key(k) for k in new_keys]
    with _lock:
        parked = load()
        have = {p["key"] for p in parked}
        now = time.time()
        added = [{"key": k, "parkedAt": now} for k in dict.fromkeys(new_keys) if k not in have]
        if added:
            parked = sorted(parked + added, key=lambda p: -p["parkedAt"])[:MAX_PARKED]
            _save(parked)
        return parked


def unpark_many(old_keys):
    drop = {_check_key(k) for k in old_keys}
    with _lock:
        parked = load()
        kept = [p for p in parked if p["key"] not in drop]
        if len(kept) != len(parked):
            _save(kept)
        return kept


def _reply(parked):
    return {"ok": True, "parked": parked}


def handle_get(path):
    return (_reply(load()), 200) if path == PATH else None


def handle_post(path, read_body):
    if path != PATH:
        return None
    try:
        body = read_body()
        if not isinstance(body, dict):
            raise ValueError("body must be an object")
        batch = body.get("keys") if "keys" in body else [body.get("key")]
        if not isinstance(batch, list) or not batch or len(batch) > MAX_BATCH:
            raise ValueError(f"keys must be a list of 1..{MAX_BATCH} pinKeys")
        action = body.get("action")
        if action == "park":
            return _reply(park_many(batch)), 200
        if action == "unpark":
            return _reply(unpark_many(batch)), 200
        raise ValueError("action must be park or unpark")
    except ValueError as e:
        return {"ok": False, "error": str(e)}, 400
