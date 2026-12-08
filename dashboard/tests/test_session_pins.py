#!/usr/bin/env python3
"""Pinned agents store (server/lib/session_pins.py). Temp config dir only."""
import json
import os
import sys
import tempfile
import threading

HERE = os.path.dirname(os.path.abspath(__file__))
os.environ["CHIEF_DASHBOARD_CONFIG_HOME"] = tempfile.mkdtemp(prefix="session-pins-test-")
os.environ["CHIEF_DASHBOARD_STATE_HOME"] = tempfile.mkdtemp(prefix="session-pins-state-")
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "server", "lib"))
import session_pins as pins  # noqa: E402

fails = []


def check(label, got, want):
    print(("PASS " if got == want else "FAIL ") + label + ("" if got == want else f": got {got!r} want {want!r}"))
    if got != want:
        fails.append(label)


def post(body):
    return pins.handle_post(pins.PATH, lambda: body)


def keys():
    return [p["key"] for p in pins.load()]


# ── identity ──
check("key: machine|checkout|label lowercased",
      pins.pin_key("local", "/Users/a/01_Project/AptusFit", "Agent Web"), "local|aptusfit|agent web")
check("key: worktree counts as its checkout",
      pins.pin_key("air", "/Users/b/01_Project/AptusFit/.claude/worktrees/x", "w"), "air|aptusfit|w")
check("key: same across machines' homes",
      pins.pin_key("local", "/home/u/01_Project/Parklet/", "n"), pins.pin_key("local", "/Users/t/01_Project/parklet", "N"))
check("key: no name -> none", pins.pin_key("local", "/x", "  "), None)
check("key: no cwd -> empty project", pins.pin_key(None, None, "n"), "local||n")

rows = [
    {"rowId": "s1", "derived": {"machine": "local", "cwd": "/p/Fast", "label": "old"}, "values": {"derived:label": "Fast Web"}},
    {"rowId": "s2", "derived": {"machine": "air", "cwd": "/p/Slow", "label": "slow"}, "values": {}},
    {"rowId": "s3", "derived": {"machine": "local", "cwd": "/p/x", "label": ""}, "values": {}},
]
sleeping = [{"label": "Desk", "cwd": "/p/Desk"}]
pins.annotate(rows, sleeping)
check("annotate: label from values first", rows[0].get("pinKey"), "local|fast|fast web")
check("annotate: falls back to derived label", rows[1].get("pinKey"), "air|slow|slow")
check("annotate: nameless row gets no key", "pinKey" in rows[2], False)
check("annotate: sleeping session", sleeping[0].get("pinKey"), "local|desk|desk")

# ── store ──
check("empty store", pins.handle_get(pins.PATH), ({"ok": True, "pins": [], "max": pins.MAX_PINS}, 200))
check("other path ignored (get)", pins.handle_get("/api/pinsx"), None)
check("other path ignored (post)", pins.handle_post("/api/x", lambda: {}), None)

reply, status = post({"action": "pin", "key": "local|fast|fast web", "name": "Fast Web"})
check("pin ok", (status, [p["key"] for p in reply["pins"]]), (200, ["local|fast|fast web"]))
check("pin keeps display name + parts", {k: reply["pins"][0][k] for k in ("name", "machine", "project")},
      {"name": "Fast Web", "machine": "local", "project": "fast"})
post({"action": "pin", "key": "air|slow|slow", "name": "slow"})
check("newest pin first", keys(), ["air|slow|slow", "local|fast|fast web"])
post({"action": "pin", "key": "local|fast|fast web", "name": "Fast Web"})
check("re-pin is a no-op (keeps place)", keys(), ["air|slow|slow", "local|fast|fast web"])
check("persisted to config dir",
      [p["key"] for p in json.load(open(os.path.join(os.environ["CHIEF_DASHBOARD_CONFIG_HOME"], pins.FILE_NAME)))],
      ["air|slow|slow", "local|fast|fast web"])

reply, status = post({"action": "unpin", "key": "air|slow|slow"})
check("unpin", (status, [p["key"] for p in reply["pins"]]), (200, ["local|fast|fast web"]))
check("unpin missing is a no-op", post({"action": "unpin", "key": "air|slow|slow"})[1], 200)

for label, body in (
    ("no action", {"key": "a|b|c", "name": "c"}),
    ("bad action", {"action": "move", "key": "a|b|c"}),
    ("key not from board", {"action": "pin", "key": "abc", "name": "c"}),
    ("key without name part", {"action": "pin", "key": "a|b| ", "name": "c"}),
    ("key with newline", {"action": "pin", "key": "a|b|c\nd", "name": "c"}),
    ("missing name", {"action": "pin", "key": "a|b|c"}),
    ("huge name", {"action": "pin", "key": "a|b|c", "name": "n" * 500}),
    ("not an object", ["a|b|c"]),
):
    check("refuses " + label, post(body)[1], 400)


def bad_json():
    raise ValueError("bad json")


check("refuses bad json", pins.handle_post(pins.PATH, bad_json)[1], 400)
check("store unchanged after refusals", keys(), ["local|fast|fast web"])

# ── limit ──
for i in range(pins.MAX_PINS - 1):
    post({"action": "pin", "key": f"local|p|a{i}", "name": f"a{i}"})
check("fills to the limit", len(keys()), pins.MAX_PINS)
reply, status = post({"action": "pin", "key": "local|p|over", "name": "over"})
check("limit -> 409 pin-limit with current pins", (status, reply.get("code"), len(reply["pins"])),
      (409, "pin-limit", pins.MAX_PINS))
check("re-pin at limit is still fine", post({"action": "pin", "key": "local|p|a0", "name": "a0"})[1], 200)

# ── concurrency: two devices at once ──
for k in keys():
    pins.unpin(k)
threads = [threading.Thread(target=post, args=({"action": "pin", "key": f"m|p|t{i}", "name": f"t{i}"},))
           for i in range(6)]
for t in threads:
    t.start()
for t in threads:
    t.join()
check("concurrent pins all land", sorted(keys()), sorted(f"m|p|t{i}" for i in range(6)))

# ── damaged file ──
with open(os.path.join(os.environ["CHIEF_DASHBOARD_CONFIG_HOME"], pins.FILE_NAME), "w") as f:
    f.write("{not json")
check("damaged file reads as no pins", pins.load(), [])
with open(os.path.join(os.environ["CHIEF_DASHBOARD_CONFIG_HOME"], pins.FILE_NAME), "w") as f:
    json.dump([{"key": "a|b|c", "name": "c", "pinnedAt": 1}, {"key": 5}, "x"], f)
check("bad entries dropped", keys(), ["a|b|c"])

sys.exit(1 if fails else 0)
