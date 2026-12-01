"""Parklet -> chief delivery: a Parklet note tagged `project/<name>` lands in that project's chief inbox.

Contract (owner-approved 2026-12-01; the Fast Tab settings pane is the other side):
`command-bar-macos/.claude/parklet-chief-contract.md` (gitignored). Summary:

  Parklet for Mac --(IndieHooks HTTP sink)--> POST /api/hooks/event (app_hook_events)
    --> enabled plugin `parklet-to-chief` (dashboard/plugins/parklet-to-chief, event JSON on stdin)
    --> POST /api/parklet-chiefs/deliver (this module, in the server: one dedupe lock, live chief state)
    --> parklet-mcp get_item --> <repo>/.claude/chief-inbox/pending/<file>.json (from=parklet)
    --> wake the chief (only idle/asleep, outside 00:00-07:00 local) --> parklet-mcp add_comment receipt.

Files (both 0600, under ~/.config/agent-dashboard or CHIEF_DASHBOARD_CONFIG_HOME):
  parklet-chiefs.json      {"version": 1, "mappings": [{tag, chief, repo, enabled}]}
  parklet-deliveries.json  {"version": 1, "deliveries": {"<itemId>|<tag>": record}}
      record = {itemId, tag, chief, state: queued|delivered|failed, at, error, woke, inboxWritten}

ONE OWNER of a (note, tag) delivery: `Deliverer.handle_event`. It records `queued` under a lock
BEFORE any side effect, so the two events Parklet sends for one note (entry.created +
item.tags.added) and a crash mid-delivery never deliver twice. Only a `failed` record whose
inbox message was never written may run again; a failed receipt comment never re-delivers.

Pure except the small I/O helpers (McpClient, post_inbox, file stores); every collaborator is
injected so tests run headless with a fake MCP.
"""
import json
import os
import queue
import re
import subprocess
import tempfile
import threading
import time
from datetime import datetime, timezone

MAPPINGS_FILE = "parklet-chiefs.json"
DELIVERIES_FILE = "parklet-deliveries.json"
KEEP_SEC = 90 * 86400
RECENT_LIMIT = 20
QUIET_START_HOUR, QUIET_END_HOUR = 0, 7
SENDER = "parklet"
TAG_RE = re.compile(r"^project/[a-z0-9_-]+(/[a-z0-9_-]+)*$")
WAKE_ACTIVITIES = ("idle", "sleeping")
HELPER_ENV = "PARKLET_MCP_PATH"
HELPER_CANDIDATES = (
    "/Applications/Parklet.app/Contents/MacOS/parklet-mcp",
    "~/Applications/Parklet.app/Contents/MacOS/parklet-mcp",
)
MCP_TIMEOUT_SEC = 20
READY_CACHE_SEC = 30


# ── small file helpers ─────────────────────────────────────────────────────

def _read_json(path, default):
    try:
        with open(path) as f:
            data = json.load(f)
    except (OSError, ValueError):
        return default
    return data if isinstance(data, dict) else default


def _write_json_0600(path, data):
    folder = os.path.dirname(path)
    os.makedirs(folder, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=folder, prefix=".parklet-")
    try:
        os.fchmod(fd, 0o600)
        with os.fdopen(fd, "w") as f:
            json.dump(data, f, indent=1, sort_keys=True)
        os.replace(tmp, path)
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


# ── mappings ───────────────────────────────────────────────────────────────

class MappingError(ValueError):
    pass


def validate_mappings(mappings, chiefs):
    """Normalized [Mapping] or raise MappingError. `chiefs` = [{name, repo}] from the roster.
    A missing `repo` is filled in when exactly one chief has that name."""
    if not isinstance(mappings, list):
        raise MappingError("mappings must be a list")
    out, seen = [], set()
    for i, m in enumerate(mappings):
        if not isinstance(m, dict):
            raise MappingError(f"mapping {i}: must be an object")
        extra = set(m) - {"tag", "chief", "repo", "enabled"}
        if extra:
            raise MappingError(f"mapping {i}: unknown keys {sorted(extra)}")
        tag, chief, repo = m.get("tag"), m.get("chief"), m.get("repo")
        if not isinstance(tag, str) or not TAG_RE.match(tag) or len(tag) > 100:
            raise MappingError(f"mapping {i}: tag must look like project/<name> (lowercase a-z 0-9 _ -)")
        if tag in seen:
            raise MappingError(f"mapping {i}: tag {tag} is used twice")
        seen.add(tag)
        if not isinstance(chief, str) or not chief:
            raise MappingError(f"mapping {i}: chief is required")
        enabled = m.get("enabled", True)
        if type(enabled) is not bool:
            raise MappingError(f"mapping {i}: enabled must be true or false")
        matches = [c for c in chiefs if c["name"] == chief and (repo is None or c["repo"] == repo)]
        if len(matches) != 1:
            raise MappingError(f"mapping {i}: no chief {chief!r}" + (f" in {repo}" if repo else "")
                               if not matches else f"mapping {i}: chief {chief!r} is ambiguous, give repo")
        out.append({"tag": tag, "chief": chief, "repo": matches[0]["repo"], "enabled": enabled})
    return out


def suggest_tag(repo):
    name = re.sub(r"[^a-z0-9_-]+", "-", os.path.basename(repo.rstrip("/")).lower()).strip("-")
    return f"project/{name}" if name else None


def suggestions(mappings, chiefs):
    """One disabled Mapping per roster chief with no mapping, tag = project/<folder, lowercased>."""
    mapped = {(m["chief"], m["repo"]) for m in mappings}
    used = {m["tag"] for m in mappings}
    out = []
    for c in chiefs:
        tag = suggest_tag(c["repo"])
        if (c["name"], c["repo"]) in mapped or not tag or tag in used:
            continue
        used.add(tag)
        out.append({"tag": tag, "chief": c["name"], "repo": c["repo"], "enabled": False})
    return out


class MappingStore:
    def __init__(self, path):
        self.path = path

    def load(self):
        data = _read_json(self.path, {})
        maps = data.get("mappings")
        return [m for m in maps if isinstance(m, dict)] if isinstance(maps, list) else []

    def save(self, mappings):
        _write_json_0600(self.path, {"version": 1, "mappings": mappings})


# ── delivery log (dedupe) ──────────────────────────────────────────────────

class DeliveryLog:
    """(itemId, tag) -> record. Callers hold `lock` across check-and-claim."""

    def __init__(self, path, now=time.time):
        self.path, self.now = path, now
        self.lock = threading.Lock()

    def _load(self):
        d = _read_json(self.path, {}).get("deliveries")
        return d if isinstance(d, dict) else {}

    def get(self, item_id, tag):
        return self._load().get(f"{item_id}|{tag}")

    def put(self, record):
        records = self._load()
        cutoff = self.now() - KEEP_SEC
        records = {k: v for k, v in records.items() if isinstance(v, dict) and (v.get("at") or 0) >= cutoff}
        records[f"{record['itemId']}|{record['tag']}"] = record
        _write_json_0600(self.path, {"version": 1, "deliveries": records})

    def recent(self, limit=RECENT_LIMIT):
        rows = sorted(self._load().values(), key=lambda r: -(r.get("at") or 0))[:limit]
        keys = ("itemId", "tag", "chief", "state", "at", "error", "woke")
        return [{k: r.get(k) for k in keys} | {"woke": bool(r.get("woke"))} for r in rows]


# ── chief inbox ────────────────────────────────────────────────────────────

def post_inbox(repo, message, now=time.time, sender=SENDER):
    """One JSON file in <repo>/.claude/chief-inbox/pending/, the chief-inbox-post.sh format
    ({postedAt, from, message}); json.dump only, so any text stays inert. Returns the path."""
    pending = os.path.join(repo, ".claude", "chief-inbox", "pending")
    os.makedirs(pending, exist_ok=True)
    ts = datetime.fromtimestamp(now(), timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    path = os.path.join(pending, f"{ts}-{os.getpid()}-{os.urandom(3).hex()}.json")
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        f.write(json.dumps({"postedAt": ts, "from": sender, "message": message}) + "\n")
    os.replace(tmp, path)
    return path


def _one_line(text, limit=120):
    text = " ".join(str(text or "").split())
    return text if len(text) <= limit else text[:limit - 1] + "…"


def format_note(note, tag, chief):
    """The inbox message: title, date, tags, full text (+ URL when the note has one)."""
    title = _one_line(note.get("title") or "(untitled)", 200)
    tags = note.get("tags") if isinstance(note.get("tags"), list) else []
    lines = [f"Parklet note for chief {chief} (tagged {tag})",
             f"Title: {title}",
             f"Date: {note.get('createdAt') or '?'}",
             f"Tags: {', '.join(str(t) for t in tags) or '-'}",
             f"Parklet id: {note.get('id') or '?'}"]
    if note.get("url"):
        lines.append(f"URL: {note['url']}")
    lines += ["", str(note.get("body") or "").rstrip()]
    return "\n".join(lines) + "\n"


def wake_text(note, tag):
    """One line (the session message path refuses multi-line text and slash commands)."""
    return (f"[Parklet] New note in your chief inbox: \"{_one_line(note.get('title') or '(untitled)', 80)}\" "
            f"({tag}). Read .claude/chief-inbox/pending/ and act on it.")


def in_quiet_hours(now_ts, tz=None):
    hour = datetime.fromtimestamp(now_ts, tz).hour
    return QUIET_START_HOUR <= hour < QUIET_END_HOUR


def should_wake(activity, now_ts, tz=None):
    """Wake only an idle or asleep chief, never 00:00-07:00 local. Unknown state = no wake
    (the inbox message alone is safe); busy or waiting-on-the-person = never interrupted."""
    return activity in WAKE_ACTIVITIES and not in_quiet_hours(now_ts, tz)


# ── parklet-mcp (stdio JSON-RPC, one JSON message per line) ────────────────

class McpError(RuntimeError):
    pass


def find_helper(env=None, exists=os.path.exists):
    env = os.environ if env is None else env
    candidates = [env.get(HELPER_ENV)] if env.get(HELPER_ENV) else []
    candidates += [os.path.expanduser(p) for p in HELPER_CANDIDATES]
    for path in candidates:
        if path and exists(path):
            return path
    return None


class McpClient:
    """Starts the helper for one batch of calls; `call(name, args)` -> structured result dict."""

    def __init__(self, binary, timeout=MCP_TIMEOUT_SEC):
        self.binary, self.timeout = binary, timeout

    def __enter__(self):
        self.proc = subprocess.Popen([self.binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.DEVNULL, shell=False, start_new_session=True)
        self.lines = queue.Queue()
        threading.Thread(target=self._pump, daemon=True).start()
        self.next_id = 0
        self._request("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                     "clientInfo": {"name": "agent-dashboard", "version": "1"}})
        self._send({"jsonrpc": "2.0", "method": "notifications/initialized"})
        return self

    def __exit__(self, *exc):
        try:
            self.proc.stdin.close()
            self.proc.wait(timeout=2)
        except Exception:
            self.proc.kill()

    def _pump(self):
        for line in self.proc.stdout:
            self.lines.put(line)
        self.lines.put(None)

    def _send(self, msg):
        self.proc.stdin.write((json.dumps(msg) + "\n").encode())
        self.proc.stdin.flush()

    def _request(self, method, params):
        self.next_id += 1
        rid = self.next_id
        self._send({"jsonrpc": "2.0", "id": rid, "method": method, "params": params})
        deadline = time.monotonic() + self.timeout
        while True:
            try:
                line = self.lines.get(timeout=max(0.1, deadline - time.monotonic()))
            except queue.Empty:
                raise McpError(f"parklet-mcp timed out on {method}")
            if line is None:
                raise McpError("parklet-mcp exited")
            try:
                msg = json.loads(line)
            except ValueError:
                continue
            if msg.get("id") != rid:
                continue
            if "error" in msg:
                raise McpError(str((msg["error"] or {}).get("message") or msg["error"]))
            return msg.get("result") or {}

    def list_tools(self):
        return [t.get("name") for t in self._request("tools/list", {}).get("tools") or []]

    def call(self, name, arguments):
        result = self._request("tools/call", {"name": name, "arguments": arguments})
        if result.get("isError"):
            text = " ".join(c.get("text", "") for c in result.get("content") or [] if isinstance(c, dict))
            raise McpError(text.strip() or f"{name} failed")
        data = result.get("structuredContent")
        if isinstance(data, dict):
            return data
        for c in result.get("content") or []:
            if isinstance(c, dict) and c.get("type") == "text":
                try:
                    return json.loads(c["text"])
                except ValueError:
                    pass
        return {}


def probe(mcp_factory, helper):
    """(ready, problem). Helper present, initialize + tools/list answer, and a cheap gated call
    (list_tags) is not refused (AI access off / locked)."""
    if not helper:
        return False, "Parklet for Mac not found (no Parklet.app/Contents/MacOS/parklet-mcp)"
    try:
        with mcp_factory(helper) as mcp:
            tools = mcp.list_tools()
            missing = {"get_item", "add_comment"} - set(tools)
            if missing:
                return False, f"parklet-mcp lacks {sorted(missing)}: update Parklet"
            mcp.call("list_tags", {})
    except (McpError, OSError) as e:
        return False, f"Parklet AI access: {e}"[:300]
    return True, None


# ── delivery (one owner) ───────────────────────────────────────────────────

class Deliverer:
    """`chiefs()` -> [{name, repo}] (roster); `chief_state(name, repo)` -> activity str or None
    (None = unknown/gone: no wake); `wake(name, repo, text)` -> {"ok": bool, ...};
    `mcp_factory(helper)` -> context manager with call(); `inbox(repo, message)` -> path."""

    def __init__(self, mappings, log, chiefs, chief_state, wake, mcp_factory, helper,
                 inbox=post_inbox, now=time.time, tz=None):
        self.mappings, self.log, self.chiefs = mappings, log, chiefs
        self.chief_state, self.wake, self.mcp_factory = chief_state, wake, mcp_factory
        self.helper, self.inbox, self.now, self.tz = helper, inbox, now, tz

    def handle_event(self, event):
        """[result per project/* tag]; never raises."""
        item = event.get("item") or {}
        item_id = item.get("id")
        tags = [t for t in (item.get("tags") or []) if isinstance(t, str) and t.startswith("project/")]
        if not item_id or not tags:
            return []
        by_tag = {m["tag"]: m for m in self.mappings.load()}
        out = []
        for tag in tags:
            m = by_tag.get(tag)
            if m is None or not m.get("enabled", True):
                out.append({"tag": tag, "result": "skipped", "reason": "no enabled mapping"})
                continue
            try:
                out.append(self._deliver(item_id, tag, m))
            except Exception as e:  # never crash the hook
                out.append({"tag": tag, "result": "failed", "reason": str(e)[:300]})
        return out

    def _claim(self, item_id, tag, chief):
        with self.log.lock:
            prev = self.log.get(item_id, tag)
            if prev and not (prev.get("state") == "failed" and not prev.get("inboxWritten")):
                return None
            rec = {"itemId": item_id, "tag": tag, "chief": chief, "state": "queued", "at": self.now(),
                   "error": None, "woke": False, "inboxWritten": False}
            self.log.put(rec)
            return rec

    def _finish(self, rec, state, error=None):
        rec.update(state=state, error=error, at=self.now())
        with self.log.lock:
            self.log.put(rec)
        return {"tag": rec["tag"], "result": state, "reason": error, "woke": rec["woke"]}

    def _deliver(self, item_id, tag, m):
        chief, repo = m["chief"], m["repo"]
        rec = self._claim(item_id, tag, chief)
        if rec is None:
            return {"tag": tag, "result": "duplicate"}
        if not any(c["name"] == chief and c["repo"] == repo for c in self.chiefs()):
            return self._finish(rec, "failed", f"chief {chief} is gone (no {repo}/.claude/chief/{chief}/)")
        if not self.helper:
            return self._finish(rec, "failed", "parklet-mcp not found")
        try:
            with self.mcp_factory(self.helper) as mcp:
                note = mcp.call("get_item", {"id": item_id})
        except Exception as e:
            return self._finish(rec, "failed", f"could not read the note: {e}"[:300])
        self.inbox(repo, format_note(note, tag, chief))
        rec["inboxWritten"] = True
        with self.log.lock:
            self.log.put(rec)
        try:
            if should_wake(self.chief_state(chief, repo), self.now(), self.tz):
                rec["woke"] = bool((self.wake(chief, repo, wake_text(note, tag)) or {}).get("ok"))
        except Exception:
            rec["woke"] = False  # the inbox message is already there; a lost wake is fine
        try:
            with self.mcp_factory(self.helper) as mcp:
                mcp.call("add_comment", {"id": item_id, "body": f"sent to {chief}"})
        except Exception as e:
            return self._finish(rec, "failed", f"delivered to the inbox, receipt comment failed: {e}"[:300])
        return self._finish(rec, "delivered")


# ── HTTP glue (pure: the server passes its collaborators) ──────────────────

PREFIX = "/api/parklet-chiefs"


class Service:
    def __init__(self, config_home, chiefs, chief_state, wake, mcp_factory=McpClient,
                 find=find_helper, now=time.time, tz=None):
        self.store = MappingStore(os.path.join(config_home, MAPPINGS_FILE))
        self.log = DeliveryLog(os.path.join(config_home, DELIVERIES_FILE), now)
        self.chiefs, self.chief_state, self.wake = chiefs, chief_state, wake
        self.mcp_factory, self.find, self.now, self.tz = mcp_factory, find, now, tz
        self._ready = None  # (at, ready, problem)

    def deliverer(self):
        return Deliverer(self.store, self.log, self.chiefs, self.chief_state, self.wake,
                         self.mcp_factory, self.find(), now=self.now, tz=self.tz)

    def readiness(self):
        if self._ready and self.now() - self._ready[0] < READY_CACHE_SEC:
            return self._ready[1:]
        ready, problem = probe(self.mcp_factory, self.find())
        self._ready = (self.now(), ready, problem)
        return ready, problem

    def get(self):
        chiefs = self.chiefs()
        mappings = self.store.load()
        ready, problem = self.readiness()
        return {"ok": True, "mappings": mappings, "suggestions": suggestions(mappings, chiefs),
                "chiefs": [{"name": c["name"], "repo": c["repo"]} for c in chiefs],
                "recent": self.log.recent(), "parkletReady": ready, "parkletProblem": problem}

    def put(self, body):
        try:
            mappings = validate_mappings((body or {}).get("mappings") if isinstance(body, dict) else None,
                                         self.chiefs())
        except MappingError as e:
            return {"ok": False, "error": str(e)}, 400
        self.store.save(mappings)
        return {"ok": True, "mappings": mappings}, 200

    def test(self, body):
        tag = (body or {}).get("tag") if isinstance(body, dict) else None
        m = next((m for m in self.store.load() if m.get("tag") == tag), None)
        if m is None:
            return {"ok": False, "error": f"no mapping for tag {tag!r}"}, 200
        if not any(c["name"] == m["chief"] and c["repo"] == m["repo"] for c in self.chiefs()):
            return {"ok": False, "error": f"chief {m['chief']} is gone"}, 200
        try:
            self.inbox_test(m)
        except OSError as e:
            return {"ok": False, "error": f"could not write the inbox: {e}"}, 200
        return {"ok": True, "error": None}, 200

    def inbox_test(self, m):
        post_inbox(m["repo"], f"Test from Agent Bar: Parklet notes tagged {m['tag']} will arrive here "
                              f"for chief {m['chief']}. Nothing to do; archive this message.", now=self.now)

    def deliver(self, event):
        return {"ok": True, "results": self.deliverer().handle_event(event)}, 200

    def handle(self, method, path, read_body, is_remote, client_host, content_type=""):
        """(json, status) for /api/parklet-chiefs*, else None. Loopback main listener only."""
        if path != PREFIX and not path.startswith(PREFIX + "/"):
            return None
        if is_remote or client_host not in ("127.0.0.1", "::1", "::ffff:127.0.0.1"):
            return {"ok": False, "error": "loopback only"}, 403
        if method == "GET" and path == PREFIX:
            return self.get(), 200
        if method in ("PUT", "POST"):
            if "application/json" not in (content_type or "").lower():
                return {"ok": False, "error": "Content-Type must be application/json"}, 400
            try:
                body = json.loads(read_body() or b"null")
            except ValueError:
                return {"ok": False, "error": "body must be JSON"}, 400
            if method == "PUT" and path == PREFIX:
                return self.put(body)
            if method == "POST" and path == PREFIX + "/test":
                return self.test(body)
            if method == "POST" and path == PREFIX + "/deliver":
                import app_hook_events
                try:
                    app_hook_events.validate(body)
                except app_hook_events.Invalid as e:
                    return {"ok": False, "error": f"invalid event: {e}"[:200]}, 400
                return self.deliver(body)
        return {"ok": False, "error": "not found"}, 404
