#!/usr/bin/env python3
"""Direct-run tests for the PermissionRequest hook bridge:
hook_permission_summary.py (views + decisions), hook_permissions.py (the
pending store), hook_permission_routes.py, the status-only row / needsYou
wiring, and hooks/agentbar-permission-hook.py against a real local server."""
import json
import os
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

DASHBOARD = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(DASHBOARD, "server", "lib"))
HOOK = os.path.join(DASHBOARD, "hooks", "agentbar-permission-hook.py")

import hook_permission_summary as summary  # noqa: E402
import hook_permissions  # noqa: E402
import hook_permission_routes as routes  # noqa: E402
import chief_dashboard_views as views  # noqa: E402

fails = []


def check(label, got, want):
    ok = got == want
    if not ok:
        fails.append(f"{label}: got {got!r} want {want!r}")
    print(f"  {'PASS' if ok else 'FAIL'}  {label}")


class AgentBarAlwaysConnected:
    """These checks are about the store itself; the AgentBar-connected guard
    has its own file (test_agentbar_presence.py)."""
    def is_connected(self):
        return True

    def is_gone(self):
        return False


CONNECTED = AgentBarAlwaysConnected()


class FakeClock:
    def __init__(self, now=1_790_000_000.0):
        self.now = now

    def __call__(self):
        return self.now


QUESTIONS_INPUT = {"questions": [
    {"question": "Which color?", "header": "Color", "multiSelect": False,
     "options": [{"label": "Red", "description": "warm"}, {"label": "Blue", "description": "cool"}]},
    {"question": "Which sizes?", "header": "Size", "multiSelect": True,
     "options": [{"label": "S", "description": ""}, {"label": "M", "description": ""}]},
]}
RULE_SUGGESTION = {"type": "addRules", "rules": [{"toolName": "Bash", "ruleContent": "python3 -c:*"}],
                   "behavior": "allow", "destination": "localSettings"}


def payload(session_id="sess-1", tool_name="Bash", tool_input=None, **extra):
    body = {"session_id": session_id, "tool_name": tool_name,
            "tool_input": tool_input if tool_input is not None else {"command": "python3 -c \"print(1)\""},
            "hook_event_name": "PermissionRequest", "claudePid": 4242, "hookPid": 4343}
    body.update(extra)
    return body


def cli_entry(body, entrypoint="cli"):
    """The session file a live interactive CLI session would have."""
    return {"sessionId": body.get("session_id"), "entrypoint": entrypoint} if isinstance(body, dict) else None


def register(store, body, entrypoint="cli"):
    return store.register(body, cli_entry(body, entrypoint))


print("== summary: hookRequest views ==")
view = summary.build_hook_request_view("r1", "AskUserQuestion", QUESTIONS_INPUT, [], 100.0, 130.0)
check("question kind", view["kind"], "question")
check("sinceSec", view["sinceSec"], 30.0)
check("questions normalized", [q["question"] for q in view["questions"]], ["Which color?", "Which sizes?"])
check("multiSelect carried", view["questions"][1]["multiSelect"], True)
check("options carried", view["questions"][0]["options"][1], {"label": "Blue", "description": "cool"})
check("question view has no permission", "permission" in view, False)
view = summary.build_hook_request_view(
    "r2", "Bash", {"command": "ls", "description": "List files"}, [RULE_SUGGESTION], 100.0, 100.0)
check("permission kind", view["kind"], "permission")
check("bash title", view["permission"]["title"], "Run a shell command")
check("bash detail = command + description", view["permission"]["detail"], "ls\n\nList files")
check("suggestion label names the exact rule", view["permission"]["suggestions"],
      [{"index": 0, "label": "Always allow `Bash(python3 -c:*)` in this project"}])
check("plan detail", summary.build_hook_request_view(
    "r3", "ExitPlanMode", {"plan": "1. do x"}, [], 0, 0)["permission"]["detail"], "1. do x")
check("read detail = the path", summary.build_hook_request_view(
    "r4", "Read", {"file_path": "/a/b.txt"}, [], 0, 0)["permission"]["detail"], "/a/b.txt")
# A file prompt must never be approved on its path alone.
check("write detail = path, then the new content", summary.build_hook_request_view(
    "r4", "Write", {"file_path": "/a/b.txt", "content": "x\ny"}, [], 0, 0)["permission"]["detail"],
    "/a/b.txt\n\n+ x\n+ y")
check("edit detail = path, then - old / + new", summary.build_hook_request_view(
    "r4", "Edit", {"file_path": "/a.py", "old_string": "a = 1", "new_string": "a = 2"}, [], 0, 0
)["permission"]["detail"], "/a.py\n\n- a = 1\n+ a = 2")
check("multi-edit detail lists every edit", summary.build_hook_request_view(
    "r4", "MultiEdit", {"file_path": "/m", "edits": [{"old_string": "a", "new_string": "b"},
                                                    {"old_string": "c", "new_string": "d"}]}, [], 0, 0
)["permission"]["detail"], "/m\n\n- a\n+ b\n\n- c\n+ d")
check("huge edit capped", len(summary.build_hook_request_view(
    "r4", "Edit", {"file_path": "/a", "old_string": "", "new_string": "z" * 9000}, [], 0, 0
)["permission"]["detail"]), summary.DETAIL_MAX_CHARS)
check("detail capped", len(summary.build_hook_request_view(
    "r5", "Bash", {"command": "x" * 5000}, [], 0, 0)["permission"]["detail"]), summary.DETAIL_MAX_CHARS)
check("setMode label", summary.suggestion_label(
    {"type": "setMode", "mode": "acceptEdits", "destination": "session"}),
    "Switch to auto-accept edits mode for this session")
check("addDirectories label", summary.suggestion_label(
    {"type": "addDirectories", "directories": ["/tmp/x"], "destination": "session"}),
    "Always allow access to `/tmp/x` for this session")
check("needsYou detail question", summary.needs_you_detail({"kind": "question", "toolName": "AskUserQuestion"}), "Question")
check("needsYou detail permission", summary.needs_you_detail({"kind": "permission", "toolName": "Bash"}), "Permission: Bash")

DENY_SUGGESTION = {"type": "addRules", "rules": [{"toolName": "Bash", "ruleContent": "rm:*"}],
                   "behavior": "deny", "destination": "localSettings"}
check("deny suggestion not offered (index kept)", summary.build_hook_request_view(
    "r6", "Bash", {"command": "ls"}, [DENY_SUGGESTION, RULE_SUGGESTION], 0, 0)["permission"]["suggestions"],
    [{"index": 1, "label": "Always allow `Bash(python3 -c:*)` in this project"}])
long_plan = "step\n" * 3000
check("a 15k-char plan is shown whole", summary.build_hook_request_view(
    "r7", "ExitPlanMode", {"plan": long_plan}, [], 0, 0)["permission"]["detail"] == long_plan, True)

print("== summary: decisions + validation ==")
answers = {"Which color?": "Red", "Which sizes?": "S, M"}
decision = summary.build_decision("AskUserQuestion", QUESTIONS_INPUT, [], {"behavior": "allow", "answers": answers})
check("question allow keeps tool_input + answers", decision,
      {"behavior": "allow", "updatedInput": {**QUESTIONS_INPUT, "answers": answers}})
check("answer text cleaned (control chars, newlines)", summary.build_decision(
    "AskUserQuestion", QUESTIONS_INPUT, [],
    {"behavior": "allow", "answers": {"Which color?": " a\nb\x07c ", "Which sizes?": "S"}}
)["updatedInput"]["answers"]["Which color?"], "a b c")
check("answer capped at 500", len(summary.clean_answer_text("y" * 900)), 500)
check("permission allow once", summary.build_decision("Bash", {}, [RULE_SUGGESTION], {"behavior": "allow"}),
      {"behavior": "allow"})
check("permission allow always", summary.build_decision(
    "Bash", {}, [RULE_SUGGESTION], {"behavior": "allow", "suggestionIndex": 0}),
    {"behavior": "allow", "updatedPermissions": [RULE_SUGGESTION]})
check("deny with message", summary.build_decision("Bash", {}, [], {"behavior": "deny", "message": "no\nthanks"}),
      {"behavior": "deny", "message": "no thanks"})
check("deny default message", summary.build_decision("Bash", {}, [], {"behavior": "deny"})["message"],
      summary.DEFAULT_DENY_MESSAGE)
for label, tool, body in [
        ("bad behavior", "Bash", {"behavior": "maybe"}),
        ("suggestion index out of range", "Bash", {"behavior": "allow", "suggestionIndex": 3}),
        ("suggestion index bool", "Bash", {"behavior": "allow", "suggestionIndex": True}),
        ("deny suggestion as allow", "Bash-deny", {"behavior": "allow", "suggestionIndex": 1}),
        ("answers missing a question", "AskUserQuestion", {"behavior": "allow", "answers": {"Which color?": "Red"}}),
        ("answers extra key", "AskUserQuestion", {"behavior": "allow", "answers": {**answers, "x": "y"}}),
        ("answers empty text", "AskUserQuestion", {"behavior": "allow", "answers": {**answers, "Which color?": "  "}}),
        ("answers not strings", "AskUserQuestion", {"behavior": "allow", "answers": {**answers, "Which color?": 3}}),
        ("body not object", "Bash", ["allow"])]:
    try:
        summary.build_decision(tool, QUESTIONS_INPUT, [RULE_SUGGESTION, DENY_SUGGESTION], body)
        check(f"rejects {label}", "accepted", "AnswerRejected")
    except summary.AnswerRejected:
        check(f"rejects {label}", "AnswerRejected", "AnswerRejected")

print("== store: register / answer / first decision wins ==")
clock = FakeClock()
store = hook_permissions.HookPermissionStore(clock=clock, ticks=clock, pid_alive=lambda pid: True, presence=CONNECTED)
check("invalid payload ignored", register(store, {"tool_name": "Bash"})["state"], "ignored")
# A herdr pane's Claude writes a `cli` session file: held like any CLI, so a
# pane scrolled away from its picker still reaches AgentBar.
check("herdr pane session held", "requestId" in register(store, payload("herdr-sess")), True)
# Measured: Claude shows these prompts only after every hook returned, so
# holding them would leave the agent waiting on AgentBar alone.
check("background subagent prompt ignored (terminal CLI)",
      register(store, payload(agent_id="a97"))["state"], "ignored")
# Claude Desktop (--permission-prompt-tool=stdio) sends a subagent's prompt to the app
# ("From a subagent") at the same moment it starts the hooks and races them (Claude Code
# 2.1.335 source), so holding it never hides it: held like a main-thread prompt.
desktop_sub = register(store, payload("s-desk-sub", agent_id="a98", agent_type="general-purpose"),
                       entrypoint="claude-desktop")
check("claude desktop subagent prompt held", "requestId" in desktop_sub, True)
sub_view = store.exposed_by_session([])["s-desk-sub"]
check("subagent prompt's card says it comes from a subagent",
      sub_view["permission"]["title"], "Run a shell command · from a subagent (general-purpose)")
check("subagent card without agent_type still says so", summary.build_hook_request_view(
    "r9", "Bash", {"command": "ls"}, [], 0, 0, subagent=True)["permission"]["title"],
    "Run a shell command · from a subagent")
store.answer(desktop_sub["requestId"], {"behavior": "deny"})
check("hook lifetime = one week, shared by store and hook",
      (hook_permissions.MAX_AGE_SEC, hook_permissions.prompt_state.HOOK_LIFETIME_SEC), (7 * 86400, 7 * 86400))
with open(HOOK) as _f:
    _hook_src = _f.read()
check("hook doc names the settings timeout = the lifetime",
      f"timeout {7 * 86400}" in _hook_src, True)
check("claude -p / SDK run ignored", register(store, payload(), entrypoint="sdk-cli")["state"], "ignored")
check("no session file ignored", store.register(payload(), None)["state"], "ignored")
check("session file of another session ignored",
      store.register(payload(), {"sessionId": "other", "entrypoint": "cli"})["state"], "ignored")
check("tool_input of the wrong shape ignored (would break /api/state)",
      [register(store, payload(tool_name="AskUserQuestion", tool_input=bad))["state"]
       for bad in ({"questions": 5}, {"questions": [{"question": "q", "options": 5}]})],
      ["ignored", "ignored"])
check("claude desktop registered", "requestId" in register(store, payload(), entrypoint="claude-desktop"), True)
rid = register(store, payload())["requestId"]
check("request id issued", rid.startswith("hp"), True)
check("unknown request answer -> 404", store.answer("nope", {"behavior": "allow"})[1], 404)
check("bad answer -> 400, still pending", store.answer(rid, {"behavior": "x"})[1], 400)
check("wait(0) on pending", store.wait(rid, 0), ({"state": "pending"}, 200))
check("answer ok", store.answer(rid, {"behavior": "allow"}), ({"ok": True, "state": "answered"}, 200))
check("second answer -> 409", store.answer(rid, {"behavior": "deny"}),
      ({"ok": False, "error": "This prompt was already answered from AgentBar or the web remote."}, 409))
check("wait returns the decision", store.wait(rid, 5),
      ({"state": "answered", "decision": {"behavior": "allow"}}, 200))
check("unknown wait -> 404", store.wait("nope", 0)[1], 404)

print("== store: an answer needs a hook still listening ==")
rid_gone = register(store, payload("s-gone"))["requestId"]
store.wait(rid_gone, 0)
clock.now += hook_permissions.HOOK_LISTENING_GAP_SEC + 1
check("hook silent 6s -> answer refused (it would reach nobody)", store.answer(rid_gone, {"behavior": "allow"}),
      ({"ok": False, "error": "Claude stopped waiting for this answer; answer it in Claude."}, 409))
check("and the request is released", store._requests[rid_gone].state_reason, "hook stopped polling")
hook_dead = {"alive": True}
killed_store = hook_permissions.HookPermissionStore(
    clock=clock, ticks=clock, presence=CONNECTED,
    pid_alive=lambda pid: hook_dead["alive"] if pid == 4343 else True)
rid_killed = register(killed_store, payload("s-killed"))["requestId"]
killed_store.wait(rid_killed, 0)
hook_dead["alive"] = False  # hook killed mid-/wait: its server-side loop still runs
check("hook process dead -> answer refused at once", killed_store.answer(rid_killed, {"behavior": "allow"})[1], 409)
rid_killed2 = register(killed_store, payload("s-killed2"))["requestId"]
killed_store.sweep([])
check("hook process dead -> released by the sweep", killed_store._requests[rid_killed2].state_reason,
      "hook stopped polling")

print("== store: wall-clock steps don't stretch a /wait ==")
wall, ticks = FakeClock(), FakeClock(0.0)
stepped = hook_permissions.HookPermissionStore(clock=wall, ticks=ticks, pid_alive=lambda pid: True,
                                               presence=CONNECTED)
rid_step = register(stepped, payload("s-step"))["requestId"]
stepped.wait(rid_step, 0)
wall.now -= 3600  # clock set back an hour
ticks.now += hook_permissions.HOOK_SILENT_RESOLVE_SEC + 1
stepped.sweep([])
check("silent hook still resolved after a backward wall step",
      stepped._requests[rid_step].state_reason, "hook stopped polling")

print("== store: long-poll wakes on answer (real clock) ==")
live_store = hook_permissions.HookPermissionStore(pid_alive=lambda pid: True, presence=CONNECTED)
rid = register(live_store, payload())["requestId"]
threading.Timer(0.3, lambda: live_store.answer(rid, {"behavior": "deny"})).start()
t0 = time.time()
result, status = live_store.wait(rid, 10)
check("woken by answer, not by timeout", (result["state"], time.time() - t0 < 2), ("answered", True))

print("== store: resolution elsewhere ==")
clock = FakeClock()
store = hook_permissions.HookPermissionStore(clock=clock, ticks=clock, pid_alive=lambda pid: pid != 999, presence=CONNECTED)
rid_tui = register(store, payload("s-tui"))["requestId"]
rid_dead = register(store, payload("s-dead", claudePid=999))["requestId"]
rid_silent = register(store, payload("s-silent"))["requestId"]
created_ms = int(clock.now * 1000)
sessions = [{"sessionId": "s-tui", "status": "waiting", "statusUpdatedAt": created_ms + 500}]
store.sweep(sessions)
check("session still waiting -> pending", store.wait(rid_tui, 0)[0]["state"], "pending")
check("claude pid dead -> resolved", store.wait(rid_dead, 0)[0],
      {"state": "resolved", "reason": "claude exited"})
store.sweep([{"sessionId": "s-tui", "status": "busy", "statusUpdatedAt": created_ms - 5000}])
check("older status update does not resolve", store.wait(rid_tui, 0)[0]["state"], "pending")
store.sweep([{"sessionId": "s-tui", "status": "busy", "statusUpdatedAt": created_ms + 2000}])
check("session moved on -> resolved", store.wait(rid_tui, 0)[0],
      {"state": "resolved", "reason": "answered elsewhere"})
check("answer after resolve -> 409 in plain words", store.answer(rid_tui, {"behavior": "allow"}),
      ({"ok": False, "error": "This prompt was already answered in Claude."}, 409))
rid_next = register(store, payload("s-next"))["requestId"]
store.wait(rid_next, 0)
next_ms = int(clock.now * 1000)
store.sweep([{"sessionId": "s-next", "status": "waiting", "statusUpdatedAt": next_ms + 300}])
check("late `waiting` write of the same prompt -> pending", store.wait(rid_next, 0)[0]["state"], "pending")
# Answered in the TUI, and the NEXT prompt is already up before the feed's
# next 3s sample: the session reads `waiting` again, but from a newer write.
store.sweep([{"sessionId": "s-next", "status": "waiting", "statusUpdatedAt": next_ms + 2500}])
check("newer `waiting` = the next prompt -> resolved", store.wait(rid_next, 0)[0],
      {"state": "resolved", "reason": "answered elsewhere"})
rid_nowait = register(store, payload("s-nowait"))["requestId"]
clock.now += hook_permissions.HOOK_FIRST_WAIT_SEC + 1
store.sweep([])
check("hook never polled (gave up on register) -> resolved in 10s",
      store._requests[rid_nowait].state_reason, "hook stopped polling")
clock.now -= hook_permissions.HOOK_FIRST_WAIT_SEC + 1
clock.now += hook_permissions.HOOK_SILENT_RESOLVE_SEC + 1
store.sweep([])
check("hook silent 90s -> resolved", store._requests[rid_silent].state, "resolved")
rid_old = register(store, payload("s-old"))["requestId"]
store._requests[rid_old].created_tick -= hook_permissions.MAX_AGE_SEC + 1
store.sweep([])
check("older than the hook lifetime -> expired", store._requests[rid_old].state, "expired")
clock.now += hook_permissions.FINISHED_KEEP_SEC + 1
store.sweep([])
check("finished requests pruned later", rid_tui in store._requests, False)

print("== store: exposure (oldest pending per session) ==")
clock = FakeClock()
store = hook_permissions.HookPermissionStore(clock=clock, ticks=clock, pid_alive=lambda pid: True, presence=CONNECTED)
first = register(store, payload("s-a"))["requestId"]
clock.now += 1
register(store, payload("s-a", tool_name="AskUserQuestion", tool_input=QUESTIONS_INPUT))
register(store, payload("s-b", tool_name="AskUserQuestion", tool_input=QUESTIONS_INPUT))
exposed = store.exposed_by_session([])
check("one per session", sorted(exposed), ["s-a", "s-b"])
check("oldest one exposed", exposed["s-a"]["requestId"], first)
store.answer(first, {"behavior": "allow"})
check("next one exposed after answer", store.exposed_by_session([])["s-a"]["kind"], "question")

print("== routes ==")
store = hook_permissions.HookPermissionStore(pid_alive=lambda pid: True, presence=CONNECTED)
check("is_hook_path", [routes.is_hook_path(p) for p in
      ("/api/hook/permission", "/api/hook/permission/x/wait", "/api/hook/permissionx")], [True, True, False])
check("remote listener GET -> 404", routes.handle_get("/api/hook/permission/x/wait", {}, True, store)[1], 404)
check("remote listener POST -> 404", routes.handle_post(
    "/api/hook/permission", lambda: payload(), True, store)[1], 404)
reg, status = routes.handle_post("/api/hook/permission", lambda: payload(), False, store, cli_entry)
check("register route", (status, "requestId" in reg), (200, True))
check("bad JSON -> 400", routes.handle_post(
    "/api/hook/permission", lambda: json.loads("{"), False, store, cli_entry)[1], 400)
check("unknown action -> 404", routes.handle_post(
    f"/api/hook/permission/{reg['requestId']}/zap", dict, False, store)[1], 404)
check("answer route", routes.handle_post(
    f"/api/hook/permission/{reg['requestId']}/answer", lambda: {"behavior": "allow"}, False, store)[1], 200)
check("wait route (timeout clamped, answered)", routes.handle_get(
    f"/api/hook/permission/{reg['requestId']}/wait", {"timeout": ["999"]}, False, store)[0]["state"], "answered")

print("== routes: the hook session's file, read straight from its pid ==")
import tempfile  # noqa: E402
import claude_sessions  # noqa: E402
with tempfile.TemporaryDirectory() as tmp:
    me = os.getpid()
    with open(os.path.join(tmp, f"{me}.json"), "w") as f:
        json.dump({"pid": me, "sessionId": "fresh", "kind": "interactive", "entrypoint": "cli"}, f)
    check("live pid -> its session file", claude_sessions.read_session_for_pid(me, tmp)["sessionId"], "fresh")
    check("dead pid -> None", claude_sessions.read_session_for_pid(me, tmp, pid_alive=lambda p: False), None)
    check("no file -> None", claude_sessions.read_session_for_pid(me + 1, tmp, pid_alive=lambda p: True), None)
    check("bogus pid -> None", [claude_sessions.read_session_for_pid(p, tmp) for p in (None, True, 1, "12")],
          [None] * 4)

print("== views: status-only row + needsYou carry hookRequest ==")


def feed(data):
    return {"broken": False, "warming": False, "error": None,
            "lastSuccessTs": 1.0, "ageSec": 0, "lastDurationSec": 0, "data": data}


shared = hook_permissions.STORE
shared._requests.clear()
shared._presence = CONNECTED
now_ms = int(time.time() * 1000)
session_entries = [
    {"pid": os.getpid(), "sessionId": "cli-hook", "cwd": "/x/demo", "kind": "interactive",
     "entrypoint": "cli", "name": "demo", "status": "busy", "statusUpdatedAt": now_ms - 10_000},
    {"pid": os.getpid(), "sessionId": "cli-plain", "cwd": "/x/plain", "kind": "interactive",
     "entrypoint": "cli", "name": "plain", "status": "busy", "statusUpdatedAt": now_ms - 10_000},
]
hook_rid = register(shared, payload("cli-hook", claudePid=os.getpid(), hookPid=os.getpid()))["requestId"]
snap = {n: feed(None) for n in ("hookCache", "paneTick", "board")}
snap["hookCache"]["data"] = {}
snap["herdr"] = feed({"agents": [], "tabs": []})
snap["paneScreen"] = feed({})
snap["claudeSessions"] = feed(session_entries)
agents = {a["agentSession"]: a for a in views.build_agents_view(snap)}
check("row carries hookRequest", agents["cli-hook"]["hookRequest"]["requestId"], hook_rid)
check("row reads blocked while hook pending", agents["cli-hook"]["hookState"], "blocked")
check("row reason names the tool", agents["cli-hook"]["hookReason"], "Permission: Bash")
check("row timer = since the prompt, not the file's last status",
      agents["cli-hook"]["secondsInStatus"] < 5 and agents["cli-hook"]["hookSinceSec"] < 5, True)
check("other row unchanged", (agents["cli-plain"]["hookRequest"], agents["cli-plain"]["hookState"]),
      (None, "working"))
needs = [r for r in views.build_needs_you(snap, list(agents.values())) if r.get("agentSession") == "cli-hook"]
check("needsYou entry with hookRequest", (len(needs), needs[0]["hookRequest"]["requestId"]), (1, hook_rid))
check("needsYou detail", needs[0]["detail"], "Permission: Bash")
check("needsYou age = since the prompt", needs[0]["sinceSec"] < 5, True)
shared._requests.clear()

print("== hook script against a real local server ==")


class HookRouteHandler(BaseHTTPRequestHandler):
    store = None

    def log_message(self, *args):
        pass

    def _send(self, body, status):
        data = json.dumps(body).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        parsed = urlparse(self.path)
        self._send(*routes.handle_get(parsed.path, parse_qs(parsed.query), False, self.store))

    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        self._send(*routes.handle_post(
            urlparse(self.path).path, lambda: json.loads(self.rfile.read(length) or b"{}"),
            False, self.store, session_entry=cli_entry))


HookRouteHandler.store = hook_permissions.HookPermissionStore(presence=CONNECTED)
server = ThreadingHTTPServer(("127.0.0.1", 0), HookRouteHandler)
threading.Thread(target=server.serve_forever, daemon=True).start()
url = f"http://127.0.0.1:{server.server_address[1]}"


#: A proxy that doesn't exist: the hook must never route the prompt through it.
DEAD_PROXY = "http://127.0.0.1:9"


def run_hook(stdin_payload, dashboard_url, answer_body=None, timeout=15):
    proc = subprocess.Popen([sys.executable, HOOK], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, text=True,
                            env=dict(os.environ, AGENTBAR_DASHBOARD_URL=dashboard_url,
                                     HTTP_PROXY=DEAD_PROXY, http_proxy=DEAD_PROXY, NO_PROXY=""))
    proc.stdin.write(json.dumps(stdin_payload))
    proc.stdin.close()
    if answer_body is not None:
        deadline = time.time() + 5
        while time.time() < deadline:
            pending = HookRouteHandler.store.exposed_by_session([])
            if stdin_payload["session_id"] in pending:
                HookRouteHandler.store.answer(pending[stdin_payload["session_id"]]["requestId"], answer_body)
                break
            time.sleep(0.05)
    out = proc.stdout.read()
    proc.wait(timeout=timeout)
    return proc.returncode, out


hook_stdin = {"session_id": "hook-s1", "tool_name": "AskUserQuestion", "tool_input": QUESTIONS_INPUT,
              "hook_event_name": "PermissionRequest"}
code, out = run_hook(hook_stdin, url, {"behavior": "allow", "answers": answers})
check("hook exit 0 (HTTP_PROXY set, ignored)", code, 0)
check("hook prints the decision", json.loads(out), {"hookSpecificOutput": {
    "hookEventName": "PermissionRequest",
    "decision": {"behavior": "allow", "updatedInput": {**QUESTIONS_INPUT, "answers": answers}}}})
code, out = run_hook({**hook_stdin, "session_id": "hook-s2", "tool_name": "Bash",
                      "tool_input": {"command": "true"}}, url, {"behavior": "deny", "message": "nope"})
check("hook deny", json.loads(out)["hookSpecificOutput"]["decision"], {"behavior": "deny", "message": "nope"})
registered = {r.claude_pid for r in HookRouteHandler.store._requests.values()}
check("hook reports its Claude (parent) pid", registered, {os.getpid()})
t0 = time.time()
code, out = run_hook({"tool_name": "Bash"}, url)
check("ignored payload -> silent exit 0", (code, out), (0, ""))
code, out = run_hook(hook_stdin, "http://127.0.0.1:9")
check("dashboard down -> silent exit 0", (code, out), (0, ""))
check("fails open fast (<2s each)", time.time() - t0 < 4, True)
proc = subprocess.run([sys.executable, HOOK], input="not json", capture_output=True, text=True,
                      env=dict(os.environ, AGENTBAR_DASHBOARD_URL=url))
check("garbage stdin -> silent exit 0", (proc.returncode, proc.stdout, proc.stderr), (0, "", ""))
server.shutdown()

print()
if fails:
    print(f"FAIL: {len(fails)} failure(s)")
    for f in fails:
        print("  - " + f)
    sys.exit(1)
print("PASS: all hook permission checks")
