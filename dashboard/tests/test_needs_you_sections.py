#!/usr/bin/env python3
"""The one needs-you rule (server/lib/needs_you_sections.py), the park store
(server/lib/session_parks.py) and the shared contract fixture.

The fixture (tests/fixtures/needs-you-contract.json) is asserted here AND in the
Swift (AgentBarTests NeedsYouContractTests) and web (needs-you-contract.test.ts)
tests; this file fails when their copies drift. Regenerate the payload and the
copies after editing the fixture's input/sections:
    UPDATE_FIXTURE=1 python3 dashboard/tests/test_needs_you_sections.py
"""
import copy
import json
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
os.environ["CHIEF_DASHBOARD_CONFIG_HOME"] = tempfile.mkdtemp(prefix="needs-you-test-")
os.environ["CHIEF_DASHBOARD_STATE_HOME"] = tempfile.mkdtemp(prefix="needs-you-state-")
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "server", "lib"))
import needs_you_sections as nys  # noqa: E402
import session_parks as parks  # noqa: E402
import session_pins  # noqa: E402

FIXTURE = os.path.join(HERE, "fixtures", "needs-you-contract.json")
COPIES = [os.path.join(REPO, "dashboard", "ui", "src", "__tests__", "fixtures", "needs-you-contract.json"),
          os.path.join(REPO, "Tests", "AgentBarTests", "Fixtures", "needs-you-contract.json")]
SECTION_ORDERED_BY_ENTRY = ("needsYou", "olderQuestions")

fails = []


def check(label, got, want):
    print(("PASS " if got == want else "FAIL ") + label + ("" if got == want else f": got {got!r} want {want!r}"))
    if got != want:
        fails.append(label)


def run_rule(fx):
    inp = copy.deepcopy(fx["input"])
    agents, needs, sleeping = inp["agents"], inp["needsYou"], inp["sleepingSessions"]
    out = nys.annotate(agents, needs, sleeping, inp["parkedKeys"], fx["now"], inp["staleMachines"])
    payload = {
        "serverTimeTs": fx["now"],
        "feeds": {name: {"broken": False, "warming": False, "ageSec": 1.0, "refreshIntervalSec": 5.0,
                         "lastSuccessTs": fx["now"] - 1}
                  for name in ("hookCache", "herdr", "paneScreen", "board")},
        "computed": {"agents": agents, "needsYou": needs, "sleepingSessions": sleeping,
                     "sectionCounts": out["counts"], "staleMachines": inp["staleMachines"],
                     "olderAfterSec": nys.OLDER_AFTER_SEC},
    }
    # Pins ride every state push (session_pins.load(): newest first, capped), like get_state_with_board.
    with open(session_pins._file(), "w") as f:
        json.dump(inp.get("pins", []), f)
    payload["pins"] = session_pins.load()
    return payload, out


def sections_of(payload):
    """What any client must render: entry order for the waiting sections,
    row order for the rest (labels)."""
    c = payload["computed"]
    out = {s: [] for s in nys.SECTIONS}
    for e in c["needsYou"]:
        if e["section"] in SECTION_ORDERED_BY_ENTRY:
            out[e["section"]].append(e["label"])
    for r in c["agents"] + c["sleepingSessions"]:
        if r["section"] not in SECTION_ORDERED_BY_ENTRY:
            out[r["section"]].append(r["label"])
    return out


# ── the shared fixture ──
with open(FIXTURE) as f:
    fx = json.load(f)
payload, out = run_rule(fx)
check("fixture: sections", sections_of(payload), fx["sections"])
check("fixture: working parked row is unparked", out["unpark"], fx["unpark"])
check("fixture: counts", payload["computed"]["sectionCounts"],
      {"needsYou": 5, "olderQuestions": 2, "working": 3, "parked": 2, "finished": 2, "sleeping": 1,
       "suggested": 1})
if os.environ.get("UPDATE_FIXTURE") == "1":
    fx["statePayload"] = payload
    text = json.dumps(fx, indent=1, sort_keys=True) + "\n"
    for path in [FIXTURE] + COPIES:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            f.write(text)
    print("UPDATED fixture + client copies")
else:
    check("fixture: statePayload is what the rule emits (UPDATE_FIXTURE=1 to regenerate)",
          fx["statePayload"], payload)
    raw = open(FIXTURE, "rb").read()
    for path in COPIES:
        same = os.path.exists(path) and open(path, "rb").read() == raw
        check(f"fixture copy identical: {os.path.relpath(path, REPO)}", same, True)

# ── pinned (clients match pins to rows by the pinKey the server stamps) ──
row_keys = {r["label"]: r.get("pinKey") for r in payload["computed"]["agents"] + payload["computed"]["sleepingSessions"]}
check("pins: newest first, as the server sends them", [p["key"] for p in payload["pins"]], [p["key"] for p in fx["pinned"]])
for want in fx["pinned"]:
    if want["label"] is None:
        check(f"pinned {want['key']}: no row has its key (Not running)", want["key"] in row_keys.values(), False)
    else:
        check(f"pinned {want['key']}: its row carries the key", row_keys.get(want["label"]), want["key"])

# ── per-row details ──
c = payload["computed"]
by_label = {r["label"]: r for r in c["agents"] + c["sleepingSessions"]}
entry = {e["label"]: e for e in c["needsYou"]}
check("permission pane: reason + answered in the pane",
      (by_label["perm-pane"]["reason"], by_label["perm-pane"]["answerMode"]), ("permission", "pane"))
check("held hook question: hook card", (entry["hook-question"]["reason"], entry["hook-question"]["answerMode"]),
      ("question", "hook-card"))
check("asleep question: entry added, wakes by message",
      (entry["asleep-question"]["asleep"], entry["asleep-question"]["reason"], entry["asleep-question"]["answerMode"],
       entry["asleep-question"]["rowId"]), (True, "turn-end-question", "send-message", "s-asleepq"))
check("asleep question: sleeping row says needsYou", by_label["asleep-question"]["section"], "needsYou")
check("login: only the terminal", entry["login-pane"]["answerMode"], "terminal")
check("feed-broken: no row, first", (c["needsYou"][0]["label"], c["needsYou"][0]["rowId"], c["needsYou"][0]["order"]),
      ("paneScreen:air-m1 feed", None, 0))
check("stale machine rows flagged", (by_label["air-stale"]["feedStale"], by_label["idle-done"]["feedStale"]), (True, False))
check("entries carry their row's pinKey", entry["perm-pane"]["pinKey"], "local|demo|perm-pane")
check("parked question entry: section parked", entry["parked-question"]["section"], "parked")

# ── edges ──
agents = [{"paneId": "p", "label": "x", "cwd": "/a/demo", "hookState": "idle", "screenState": "WAITING",
           "agentSession": "s1", "machine": "local", "source": "herdr"}]
sleeping = [{"desktopSessionId": "local_s1", "cliSessionId": "s1", "label": "x", "cwd": "/a/demo",
             "lastActiveTs": 0, "wrapUpQuestion": {"ask": "?", "actions": []}}]
import desktop_sessions  # noqa: E402
check("woke mid-question: the live row wins, no asleep twin (no duplicate entry)",
      desktop_sessions.build_sleeping_sessions(sleeping, [], agents), [])
residue = [{"paneId": None, "label": "r", "residue": True, "hookState": "idle"}]
out = nys.annotate(residue, [], [], set(), 1.0)
check("residue: no section, not counted", ("section" in residue[0], sum(out["counts"].values())), (False, 0))
check("stale machines from feeds", nys.stale_machines(
    {"herdr": {"broken": False}, "paneScreen": {"broken": True, "warming": False},
     "herdr:air": {"broken": False}, "paneScreen:air": {"broken": True, "warming": True}}, "local", ["air"]), ["local"])

# ── pin key ──
check("pin key ignores the focused bullet", session_pins.pin_key("local", "/a/demo", "Worker •"),
      session_pins.pin_key("local", "/a/demo", "worker"))

# ── park store ──


def post(body):
    return parks.handle_post(parks.PATH, lambda: body)


r, code = post({"action": "park", "keys": ["local|demo|a", "local|demo|b", "local|demo|a"]})
check("park batch: 200, deduped", (code, sorted(p["key"] for p in r["parked"])), (200, ["local|demo|a", "local|demo|b"]))
r, code = post({"action": "park", "key": "local|demo|a"})
check("park again: idempotent", (code, len(r["parked"])), (200, 2))
r, code = post({"action": "unpark", "keys": ["local|demo|a", "local|demo|zzz"]})
check("unpark: missing key is a no-op", (code, [p["key"] for p in r["parked"]]), (200, ["local|demo|b"]))
check("keys()", parks.keys(), {"local|demo|b"})
check("bad action -> 400", post({"action": "nope", "key": "local|demo|a"})[1], 400)
check("bad key -> 400", post({"action": "park", "key": "no-pipes"})[1], 400)
check("empty batch -> 400", post({"action": "park", "keys": []})[1], 400)
check("GET", parks.handle_get(parks.PATH)[1], 200)
check("other path ignored", parks.handle_post("/api/pins", lambda: {}), None)
with open(parks._file(), "w") as f:
    f.write("{broken")
check("unreadable store reads empty", parks.load(), [])
parks.park_many([f"local|demo|k{i}" for i in range(parks.MAX_PARKED + 5)])
check("store capped", len(parks.load()), parks.MAX_PARKED)

# ── get_full_state glue: park store read + auto-unpark write ──
import chief_dashboard_views as views  # noqa: E402
parks.unpark_many(list(parks.keys()))
parks.park_many(["local|demo|busy", "local|demo|idle"])
glue_agents = [{"paneId": "p1", "label": "busy", "cwd": "/a/demo", "hookState": "working", "agentSession": "g1",
                "machine": "local", "source": "herdr"},
               {"paneId": "p2", "label": "idle", "cwd": "/a/demo", "hookState": "idle", "agentSession": "g2",
                "machine": "local", "source": "herdr"}]
glue = views.apply_sections({"herdr": {"broken": False}, "paneScreen": {"broken": False}}, glue_agents, [], [], now=10.0)
check("glue: sections", [a["section"] for a in glue_agents], ["working", "parked"])
check("glue: working parked row unparked in the store", parks.keys(), {"local|demo|idle"})
check("glue: counts + staleMachines", (glue["counts"]["parked"], glue["staleMachines"]), (1, []))

if fails:
    print(f"\n{len(fails)} FAILED")
    sys.exit(1)
print("\nall passed")
