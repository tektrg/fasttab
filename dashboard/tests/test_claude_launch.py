#!/usr/bin/env python3
"""scripts/claude-launch.py: which account a new `claude` starts on.

Pure tests of choose()/launch_env(); nothing is exec'd, no router, no Keychain.
"""
import importlib.util
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
DASHBOARD_DIR = os.path.dirname(HERE)
_tmp = tempfile.mkdtemp(prefix="claude-launch-test-")
os.environ.update({"CHIEF_DASHBOARD_CONFIG_HOME": _tmp, "CHIEF_DASHBOARD_STATE_HOME": _tmp,
                   "HOME": _tmp})  # hermetic: never read the real ~/.config/agent-dashboard/ccproxy-remote.json
_spec = importlib.util.spec_from_file_location(
    "claude_launch", os.path.join(DASHBOARD_DIR, "scripts", "claude-launch.py"))
L = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(L)

fails = []


def check(label, got, want):
    if got != want:
        fails.append(f"{label}: got {got!r} want {want!r}")
    print(f"  {'PASS' if got == want else 'FAIL'}  {label}")


NOW = 1000.0
SUB_A = {"id": "a", "kind": "login", "configDir": "/cfg/a", "label": "Personal"}
SUB_B = {"id": "b", "kind": "login", "configDir": "/cfg/b"}
SIDE = {"id": "side", "kind": "proxy", "baseUrl": "https://p"}
DEEP = {"id": "ds", "kind": "apikey", "baseUrl": "https://d", "needsApproval": True, "label": "DeepSeek"}
yes = lambda d: True  # noqa: E731


def pick(rows, status=None, logged=yes, limited=None):
    kind, row = L.choose(rows, NOW, status, logged, limited)
    return kind, row and row["id"]


check("top login wins", pick([SUB_A, SIDE]), ("login", "a"))
check("proxy on top -> router", pick([SIDE, SUB_A]), ("router", "side"))
check("disabled skipped", pick([dict(SUB_A, enabled=False), SUB_B]), ("login", "b"))
check("limited login skipped", pick([SUB_A, SUB_B], limited={"a": NOW + 60}), ("login", "b"))
check("expired limit ignored", pick([SUB_A], limited={"a": NOW - 1}), ("login", "a"))
check("not logged in skipped", pick([SUB_A, SUB_B], logged=lambda d: d != "/cfg/a"), ("login", "b"))
check("logged-in unknown = usable", pick([SUB_A], logged=lambda d: None), ("login", "a"))
cool = {"accounts": [{"id": "side", "cooldownUntil": NOW + 30}]}
check("cooling proxy skipped", pick([SIDE, SUB_A], status=cool), ("login", "a"))
check("router down = healthy", pick([SIDE, SUB_A], status=None), ("router", "side"))
check("stops at needsApproval", pick([dict(SUB_A, enabled=False), DEEP, SUB_B]), ("router", "ds"))

print("\n== --account pin ==")
check("take --account X", L.take_option(["-p", "--account", "teamb", "hi"], "--account"),
      ("teamb", ["-p", "hi"]))
check("take --account=X", L.take_option(["--account=owner"], "--account"), ("owner", []))
check("absent", L.take_option(["-p"], "--account"), (None, ["-p"]))
env = L.pinned_env("teamb", None, {"ANTHROPIC_MODEL": "x", "CLAUDE_CONFIG_DIR": "/c"}, "4720")
check("pinned model + router", (env["ANTHROPIC_MODEL"], env["ANTHROPIC_BASE_URL"], "CLAUDE_CONFIG_DIR" in env),
      ("teamb/claude-opus-5-5", "http://127.0.0.1:4720", False))
check("pinned small model", env["ANTHROPIC_SMALL_FAST_MODEL"], "teamb/claude-haiku-5-5")
check("--model kept", L.pinned_env("owner", "claude-sonnet-5-5", {}, "1")["ANTHROPIC_MODEL"],
      "owner/claude-sonnet-5-5")

print("\n== remote mode ==")
cfgf = os.path.join(_tmp, "remote.json")
check("no file = local mode", L.remote_config(cfgf), None)
with open(cfgf, "w") as f:
    f.write('{"url": "http://100.1.2.3:4720/", "secret": "S3CRET"}')
cfg = L.remote_config(cfgf)
renv = L.remote_env(cfg, {"ANTHROPIC_MODEL": "x", "CLAUDE_CONFIG_DIR": "/c", "PATH": "/p"})
check("remote url + key, local vars dropped",
      (renv["ANTHROPIC_BASE_URL"], renv["ANTHROPIC_AUTH_TOKEN"], "ANTHROPIC_MODEL" in renv,
       "CLAUDE_CONFIG_DIR" in renv, renv["PATH"]), ("http://100.1.2.3:4720", "S3CRET", False, False, "/p"))
check("remote pin", L.remote_env(cfg, {}, "teamb")["ANTHROPIC_MODEL"], "teamb/claude-opus-5-5")
check("limited login then DeepSeek -> router", pick([SUB_A, DEEP], limited={"a": NOW + 1}), ("router", "ds"))
check("nothing usable -> default", pick([dict(SUB_A, enabled=False)]), ("default", None))
check("empty -> default", pick([]), ("default", None))

base = {"PATH": "/bin", "ANTHROPIC_BASE_URL": "x", "ANTHROPIC_AUTH_TOKEN": "t",
        "ANTHROPIC_MODEL": "m", "CLAUDE_CONFIG_DIR": "/old"}
env = L.launch_env("login", SUB_A, base, "4720")
check("login env", (env["CLAUDE_CONFIG_DIR"], [k for k in L.ANTHROPIC_VARS if k in env], env["PATH"]),
      ("/cfg/a", [], "/bin"))
env = L.launch_env("router", SIDE, base, "4799")
check("router env", (env["ANTHROPIC_BASE_URL"], env["ANTHROPIC_AUTH_TOKEN"], "ANTHROPIC_MODEL" in env,
                     "CLAUDE_CONFIG_DIR" in env), ("http://127.0.0.1:4799", "router", False, False))
env = L.launch_env("default", None, base, "4720")
check("default env drops ANTHROPIC_*", [k for k in L.ANTHROPIC_VARS if k in env], [])
check("labels", (L.label_of("login", SUB_A), L.label_of("router", DEEP), L.label_of("default", None)),
      ("Personal", "DeepSeek (via router, asks first)", "default (~/.claude)"))
check("CLAUDE_BIN wins", L.claude_binary({"CLAUDE_BIN": "/x/claude"}), "/x/claude")

# main(): exec is recorded, never run
import json  # noqa: E402
acc = os.path.join(_tmp, "accounts.json")
with open(acc, "w") as f:
    json.dump({"accounts": [SUB_A]}, f)
os.environ["CLAUDE_ROUTER_ACCOUNTS"] = acc
os.environ["CLAUDE_BIN"] = "/fake/claude"
calls = []
class _Exec(Exception):
    """A real exec never returns; the fake stops the caller the same way."""


def _fake_exec(b, a, e):
    calls.append((b, a, e.get("CLAUDE_CONFIG_DIR")))
    raise _Exec


L.os.execvpe = _fake_exec
L.account_login.logged_in = yes
try:
    L.main(["--resume", "x"])
except _Exec:
    pass
check("main execs with argv passthrough", calls, [("/fake/claude", ["/fake/claude", "--resume", "x"], "/cfg/a")])

print("\nresume: which session id, and where its transcript must land")
check("--resume <id>", L.resume_session(["--resume", "abc", "--x"]), "abc")
check("-r <id>", L.resume_session(["-r", "abc"]), "abc")
check("--resume=<id>", L.resume_session(["--resume=abc"]), "abc")
check("--resume with no id (picker): None", L.resume_session(["--resume"]), None)
check("--resume followed by a flag: None", L.resume_session(["--resume", "--model", "x"]), None)
check("no resume: None", L.resume_session(["--model", "x"]), None)

_calls = []
_orig = L.account_rotation.ensure_transcript
L.account_rotation.ensure_transcript = lambda sid, target, accounts, default_dir=None: _calls.append((sid, target))
try:
    L.prepare_resume(["--resume", "S1"], "login", SUB_A)
    L.prepare_resume(["--resume", "S2"], "router", None)
    L.prepare_resume(["--resume", "S3"], "default", None)
    L.prepare_resume(["--model", "x"], "login", SUB_A)
finally:
    L.account_rotation.ensure_transcript = _orig
check("login pick: transcript goes to that account's dir", _calls[0], ("S1", "/cfg/a"))
check("router pick: default dir (no CLAUDE_CONFIG_DIR is set)",
      _calls[1], ("S2", L.account_rotation.DEFAULT_CONFIG_DIR))
check("default pick: default dir", _calls[2], ("S3", L.account_rotation.DEFAULT_CONFIG_DIR))
check("no --resume: nothing copied", len(_calls), 3)

if fails:
    print("\n".join(["FAILURES:"] + fails))
    sys.exit(1)
