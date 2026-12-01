#!/usr/bin/env python3
"""Direct-run tests: one session id with two live claude processes (a resume
in a second pane). session_prompt_state.pick_session_entry + the pending
store's sweep, which used to let the last listed (stale) file win."""
import os
import sys

DASHBOARD = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, os.path.join(DASHBOARD, "server", "lib"))

import hook_permissions  # noqa: E402
import session_prompt_state as ps  # noqa: E402

fails = []


def check(label, got, want):
    ok = got == want
    if not ok:
        fails.append(f"{label}: got {got!r} want {want!r}")
    print(f"  {'PASS' if ok else 'FAIL'}  {label}")


class Present:
    def is_connected(self):
        return True

    def is_gone(self):
        return False


SID = "1becd00c-dup"
PROMPT_AT = 1000.0
DEAD = 11111
BUSY = {"sessionId": SID, "pid": 44715, "status": "busy", "statusUpdatedAt": 2_000_000, "entrypoint": "cli"}
STALE = {"sessionId": SID, "pid": 98526, "status": "idle", "statusUpdatedAt": 500_000, "entrypoint": "cli"}


def alive(pid):
    return pid != DEAD


def swept_state(sessions, claude_pid=None):
    store = hook_permissions.HookPermissionStore(clock=lambda: PROMPT_AT, ticks=lambda: 5.0,
                                                 pid_alive=alive, presence=Present())
    payload = {"session_id": SID, "tool_name": "AskUserQuestion", "tool_input": {},
               "claudePid": claude_pid, "hookPid": 68891}
    request = hook_permissions.HookRequest("hp1", payload, PROMPT_AT, 5.0)
    request.has_waited = True
    store._requests["hp1"] = request
    store.sweep(sessions)
    return request.state, request.state_reason


print("pick_session_entry")
check("newest wins when stale is listed last", ps.pick_session_entry([BUSY, STALE], SID), BUSY)
check("pid match beats newest", ps.pick_session_entry([BUSY, STALE], SID, claude_pid=98526), STALE)
check("dead pid ignored", ps.pick_session_entry([dict(BUSY, pid=DEAD), STALE], SID, pid_alive=alive), STALE)
check("single file unchanged", ps.pick_session_entry([STALE], SID), STALE)
check("no match -> None", ps.pick_session_entry([BUSY], "other"), None)

print("sweep")
check("dup files, stale last -> answered elsewhere", swept_state([BUSY, STALE]),
      (hook_permissions.STATE_RESOLVED, "answered elsewhere"))
check("dup files, claude_pid = busy copy -> answered elsewhere", swept_state([STALE, BUSY], 44715),
      (hook_permissions.STATE_RESOLVED, "answered elsewhere"))
check("dup files, newest copy dead -> stays pending",
      swept_state([dict(BUSY, pid=DEAD), STALE]), (hook_permissions.STATE_PENDING, None))
check("single stale file -> stays pending", swept_state([STALE]), (hook_permissions.STATE_PENDING, None))

if fails:
    print("FAIL")
    for f in fails:
        print(" ", f)
    sys.exit(1)
print("PASS")
