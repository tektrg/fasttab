"""Parklet -> agent delivery: a Parklet note carrying a mapped tag (any tag, e.g. `project/<name>` or `ideas`) goes to the session that tag maps to.

Two mapping kinds (mappings file holds both):
  session (2026-12-03, the default): {tag, session, project, enabled}. Any agent row Agent Bar shows
    (local + remote herdr panes, Desktop rows), matched BY NAME (row label) + project (checkout folder
    name, lowercased, worktrees folded in), so a restarted session with the same name still receives.
    The full note goes to a FILE on the target's machine (<checkout>/.claude/parklet-inbox/<id>.md)
    and a ONE-LINE message with its path goes through the Agent Bar Send path, without confirm, so a
    busy agent is never interrupted (mid-turn = retry later). No live match, busy, quiet hours, a
    refusal or a failed file write = stay `queued` and retry every RETRY_SEC; bounded by QUEUE_MAX
    records and QUEUE_MAX_AGE_SEC. Why a file: a pane message cannot hold newlines (newline = submit)
    and caps at 8000 chars; a file keeps the note whole and formatted, and stays for the agent to re-read.
  chief (2026-12-01, legacy): {tag, chief, repo, enabled}. Inbox JSON in <repo>/.claude/chief-inbox/
    pending/ + a wake for an idle chief, as below. Kept so an old mapping keeps working.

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
import unicodedata
from datetime import datetime, timezone

MAPPINGS_FILE = "parklet-chiefs.json"
DELIVERIES_FILE = "parklet-deliveries.json"
KEEP_SEC = 90 * 86400
RECENT_LIMIT = 20
QUIET_START_HOUR, QUIET_END_HOUR = 0, 7
SENDER = "parklet"
# What Parklet's hook events can carry (ParkletHookEvents.tagPattern); a mapped tag must fit it.
TAG_RE = re.compile(r"^[a-z0-9_-]+(/[a-z0-9_-]+)*$")
TAG_MAX = 100
WAKE_ACTIVITIES = ("idle", "sleeping")
HELPER_ENV = "PARKLET_MCP_PATH"
HELPER_CANDIDATES = (
    "/Applications/Parklet.app/Contents/MacOS/parklet-mcp",
    "~/Applications/Parklet.app/Contents/MacOS/parklet-mcp",
)
MCP_TIMEOUT_SEC = 20
READY_CACHE_SEC = 30
QUEUE_MAX = 50
QUEUE_MAX_AGE_SEC = 3 * 86400
RETRY_SEC = 60
NOTE_DIR = os.path.join(".claude", "parklet-inbox")
NOT_RUNNING = "target not running"
NAME_MAX = 200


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


def normalize_tag(tag):
    """Parklet's normalized tag path (IndieLibKit `TagPath.normalizedPath`), or None when nothing
    meaningful is left: per `/` segment trimmed, empty segments dropped, đ→d, accents folded,
    lowercased, runs of anything but letters/digits collapsed to `-`."""
    if not isinstance(tag, str):
        return None
    segments = [p.strip() for p in tag.split("/") if p.strip()]
    out = []
    for seg in segments:
        folded = unicodedata.normalize("NFKD", seg.replace("đ", "d").replace("Đ", "d"))
        folded = "".join(c for c in folded if not unicodedata.combining(c)).casefold()
        words = re.split(r"[^\w]+|_+", folded)
        norm = "-".join(w for w in words if w)
        if not norm:
            return None
        out.append(norm)
    return "/".join(out) or None


def tag_error(tag):
    """(normalized tag, None) or (None, why not) for a tag typed into a mapping."""
    if not isinstance(tag, str) or not tag.strip():
        return None, "tag is empty"
    norm = normalize_tag(tag)
    if norm is None:
        return None, "tag needs at least one letter or digit"
    if len(norm) > TAG_MAX:
        return None, f"tag is too long (at most {TAG_MAX} characters)"
    if not TAG_RE.match(norm):
        return None, "Parklet only sends tags written with Latin letters and digits to agents"
    return norm, None


def validate_mappings(mappings, chiefs):
    """Normalized [Mapping] or raise MappingError. `chiefs` = [{name, repo}] from the roster.
    A missing `repo` is filled in when exactly one chief has that name."""
    if not isinstance(mappings, list):
        raise MappingError("mappings must be a list")
    out, seen = [], set()
    for i, m in enumerate(mappings):
        if not isinstance(m, dict):
            raise MappingError(f"mapping {i}: must be an object")
        session_kind = "session" in m or "project" in m
        allowed = {"tag", "session", "project", "enabled"} if session_kind else {"tag", "chief", "repo", "enabled"}
        extra = set(m) - allowed
        if extra:
            raise MappingError(f"mapping {i}: unknown keys {sorted(extra)}")
        tag, chief, repo = m.get("tag"), m.get("chief"), m.get("repo")
        tag, why = tag_error(tag)
        if why:
            raise MappingError(f"mapping {i}: {why}")
        if tag in seen:
            raise MappingError(f"mapping {i}: tag {tag} is used twice")
        seen.add(tag)
        enabled = m.get("enabled", True)
        if type(enabled) is not bool:
            raise MappingError(f"mapping {i}: enabled must be true or false")
        if session_kind:
            name, project = m.get("session"), m.get("project")
            if not _clean_name(name):
                raise MappingError(f"mapping {i}: session name is required (one line, at most {NAME_MAX} chars)")
            if not _clean_name(project) or "/" in project:
                raise MappingError(f"mapping {i}: project is the checkout folder name (no slashes)")
            out.append({"tag": tag, "session": name, "project": project, "enabled": enabled})
            continue
        if not isinstance(chief, str) or not chief:
            raise MappingError(f"mapping {i}: chief is required")
        matches = [c for c in chiefs if c["name"] == chief and (repo is None or c["repo"] == repo)]
        if len(matches) != 1:
            raise MappingError(f"mapping {i}: no chief {chief!r}" + (f" in {repo}" if repo else "")
                               if not matches else f"mapping {i}: chief {chief!r} is ambiguous, give repo")
        out.append({"tag": tag, "chief": chief, "repo": matches[0]["repo"], "enabled": enabled})
    return out


def _clean_name(value):
    return (isinstance(value, str) and value.strip() == value and 0 < len(value) <= NAME_MAX
            and not any(c in value for c in "\n\r\t"))


def project_key(cwd):
    """The project a session works in, comparable across machines: the checkout folder's name,
    lowercased (`/Users/a/01_Project/AptusFit` and `/home/b/01_Project/AptusFit` match); a
    `<checkout>/.claude/worktrees/<x>` folder counts as its checkout."""
    return os.path.basename(checkout_root(cwd).rstrip("/")).lower()


def checkout_root(cwd):
    cwd = str(cwd or "")
    marker = "/.claude/worktrees/"
    return cwd.split(marker, 1)[0] if marker in cwd else cwd.rstrip("/")


def note_path(cwd, item_id):
    safe = re.sub(r"[^A-Za-z0-9._-]+", "-", str(item_id))[:100].strip("-") or "note"
    return os.path.join(checkout_root(cwd), NOTE_DIR, f"{safe}.md")


def write_local_file(path, text):
    """Atomic write on THIS machine (the remote twin lives in the server, over the herdr ssh door)."""
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = f"{path}.{os.getpid()}.tmp"
    with open(tmp, "w") as f:
        f.write(text)
    os.replace(tmp, path)


# ── attachments (2026-12-06: a note's screenshot was dropped, only its text arrived) ──
# Pictures come from parklet-mcp (get_item's image blocks, get_attachment for the ones it
# skipped), so the agent-access privacy check stays Parklet's. They are downscaled copies
# (Parklet sends at most ~1568 px). Other files: Parklet gives agents only their text.
# Held in a spool under the config home until delivered (never in the JSON log), then written
# to <note>.md's sibling folder <id>/ BEFORE the note, replacing whatever was there.

SPOOL_DIR = "parklet-attachments"
ATTACH_FILE_MAX = 10 * 1024 * 1024
ATTACH_TOTAL_MAX = 25 * 1024 * 1024
_EXT = {"image/png": "png", "image/jpeg": "jpg", "image/gif": "gif", "image/webp": "webp",
        "image/heic": "heic", "image/tiff": "tiff"}


def _safe_name(name, limit=60):
    return re.sub(r"[^A-Za-z0-9._-]+", "-", str(name or ""))[:limit].strip("-.") or "file"


def note_folder(note_file):
    return note_file[:-3] if note_file.endswith(".md") else note_file + ".files"


def replace_local_folder(folder, files):
    """`files` = [(name, local source path)]; the folder ends up holding exactly those."""
    import shutil
    tmp = f"{folder}.{os.getpid()}.tmp"
    shutil.rmtree(tmp, ignore_errors=True)
    if files:
        os.makedirs(tmp)
        for name, src in files:
            shutil.copyfile(src, os.path.join(tmp, name))
    shutil.rmtree(folder, ignore_errors=True)
    if files:
        os.replace(tmp, folder)


def write_local_files(row, folder, files):
    """Default `write_files`: this machine only (the server passes one that also reaches remotes)."""
    replace_local_folder(folder, files)


def _mb(n):
    return f"{n / 1048576:.1f} MB"


def collect_attachments(attachments, blocks, fetch_image, spool):
    """Save a note's attachments into `spool` (emptied first). `blocks` = get_item's image blocks
    in attachment order; `fetch_image(attachmentId)` -> one block or raises. Returns the manifest
    [{name, mediaType, file|None, status: saved|text|skipped|missing|unavailable, why}]. Never raises
    for one bad attachment."""
    import base64
    import shutil
    shutil.rmtree(spool, ignore_errors=True)
    manifest, total, blocks, n = [], 0, list(blocks or []), 0
    for a in attachments if isinstance(attachments, list) else []:
        if not isinstance(a, dict):
            continue
        n += 1
        name, media = str(a.get("name") or "attachment"), str(a.get("mediaType") or "")
        entry = {"name": name, "mediaType": media, "file": None}
        image = a.get("image")
        if isinstance(image, dict):
            block, why = None, None
            if image.get("included"):
                block = blocks.pop(0) if blocks else None
                why = None if block else "Parklet said it sent the picture, but it did not arrive"
            else:
                try:
                    block = fetch_image(a.get("attachmentId"))
                except Exception as e:
                    why = f"could not fetch it from Parklet: {e}"[:200]
            data = None
            if isinstance(block, dict):
                try:
                    data = base64.b64decode(block.get("data") or "", validate=True)
                except ValueError:
                    why = "Parklet sent an unreadable picture"
            if not data:
                manifest.append(entry | {"status": "missing", "why": why or "no picture data"})
                continue
            if len(data) > ATTACH_FILE_MAX:
                manifest.append(entry | {"status": "skipped",
                                         "why": f"too big ({_mb(len(data))}; cap {_mb(ATTACH_FILE_MAX)})"})
                continue
            if total + len(data) > ATTACH_TOTAL_MAX:
                manifest.append(entry | {"status": "skipped",
                                         "why": f"note total cap {_mb(ATTACH_TOTAL_MAX)} reached"})
                continue
            mime = str(block.get("mimeType") or media)
            fname = f"image-{n}.{_EXT.get(mime, 'png')}"
            content, status = data, "saved"
        else:
            text = a.get("text")
            if not isinstance(text, str) or not text.strip():
                manifest.append(entry | {"status": "unavailable",
                                         "why": "Parklet gives agents only a file's text and this one has none: open it in Parklet"})
                continue
            content = f"Text Parklet read from {name} (the original file is not available to agents: open it in Parklet)\n\n{text}\n".encode()
            if total + len(content) > ATTACH_TOTAL_MAX:
                manifest.append(entry | {"status": "skipped", "why": f"note total cap {_mb(ATTACH_TOTAL_MAX)} reached"})
                continue
            fname, status = f"file-{n}-{_safe_name(name)}.txt", "text"
        os.makedirs(spool, exist_ok=True)
        with open(os.path.join(spool, fname), "wb") as f:
            f.write(content)
        total += len(content)
        manifest.append(entry | {"file": fname, "status": status, "why": None})
    return manifest


def format_attachments(manifest, folder):
    if not manifest:
        return []
    lines = ["", f"Attachments ({len(manifest)}), saved in {folder}/ :"]
    for m in manifest:
        label = f"{_one_line(m['name'], 120)} ({m.get('mediaType') or '?'})"
        path = os.path.join(folder, m["file"]) if m.get("file") else None
        if m["status"] == "saved":
            lines.append(f"- {label}: {path} (picture; Parklet sends a downscaled copy)")
        elif m["status"] == "text":
            lines.append(f"- {label}: text only, {path} (the original file: open it in Parklet)")
        elif m["status"] == "missing":
            lines.append(f"- {label}: MISSING, {m.get('why')}")
        else:
            lines.append(f"- {label}: not included, {m.get('why')}; open it in Parklet")
    return lines


def session_targets(sessions):
    """[{name, project, machines}] once per (name, project), sorted: the picker list."""
    by = {}
    for s in sessions:
        name, project = s.get("name"), project_key(s.get("cwd"))
        if not _clean_name(name) or not project:
            continue
        by.setdefault((name, project), set()).add(s.get("machine") or "local")
    return [{"name": n, "project": p, "machines": sorted(ms)} for (n, p), ms in sorted(by.items())]


def matching_sessions(sessions, name, project):
    """Live rows for a target, best first: idle before busy, this Mac before remote ones."""
    rows = [s for s in sessions if s.get("name") == name and project_key(s.get("cwd")) == project]
    return sorted(rows, key=lambda s: (bool(s.get("busy")), (s.get("machine") or "local") != "local"))


def suggest_tag(repo):
    name = re.sub(r"[^a-z0-9_-]+", "-", os.path.basename(repo.rstrip("/")).lower()).strip("-")
    return f"project/{name}" if name else None


def suggestions(mappings, chiefs, sessions=()):
    """Disabled Mappings, tag = project/<folder, lowercased>: first one per running session whose name
    says chief (project not yet mapped), then one per unmapped roster chief (legacy)."""
    mapped = {(m.get("chief"), m.get("repo")) for m in mappings}
    used = {m["tag"] for m in mappings}
    mapped_projects = {m.get("project") for m in mappings}
    out = []
    for t in session_targets(sessions):
        tag = suggest_tag(t["project"])
        if "chief" not in t["name"].lower() or t["project"] in mapped_projects or not tag or tag in used:
            continue
        used.add(tag)
        mapped_projects.add(t["project"])
        out.append({"tag": tag, "session": t["name"], "project": t["project"], "enabled": False})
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
        """Newest first: the last `limit` deliveries (delivered/queued/failed) plus the last `limit`
        skipped rows, capped apart so a flood of unmapped tags never hides a delivery."""
        rows = sorted((r for r in self._load().values() if isinstance(r, dict)), key=lambda r: -(r.get("at") or 0))
        skipped = [r for r in rows if r.get("state") == "skipped"][:limit]
        rows = sorted([r for r in rows if r.get("state") != "skipped"][:limit] + skipped,
                      key=lambda r: -(r.get("at") or 0))
        keys = ("itemId", "tag", "chief", "project", "state", "at", "error", "woke")
        return [{k: r.get(k) for k in keys} | {"woke": bool(r.get("woke"))} for r in rows]

    def queued(self):
        return [r for r in self._load().values() if isinstance(r, dict) and r.get("state") == "queued"]

    def skipped(self):
        return [r for r in self._load().values() if isinstance(r, dict) and r.get("state") == "skipped"]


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


def format_note(note, tag, chief, folder=None):
    """The inbox message: title, date, tags, full text (+ URL when the note has one), then its
    attachments (when `folder`, the note's sibling folder on the target, is given)."""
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
    if folder:
        lines += format_attachments(note.get("attachments") or [], folder)
    return "\n".join(lines) + "\n"


def wake_text(note, tag):
    """One line (the session message path refuses multi-line text and slash commands)."""
    return (f"[Parklet] New note in your chief inbox: \"{_one_line(note.get('title') or '(untitled)', 80)}\" "
            f"({tag}). Read .claude/chief-inbox/pending/ and act on it.")


def session_message(note, tag, path):
    """One line for the Send path (no newlines, far under 8000 chars); the note itself is in `path`."""
    return (f"[Parklet] New note \"{_one_line(note.get('title') or '(untitled)', 80)}\" ({tag}). "
            f"Full text: {path} - read it and act on it.")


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
        return self.call_full(name, arguments)[0]

    def call_full(self, name, arguments):
        """(structured result dict, [image content blocks in order])."""
        result = self._request("tools/call", {"name": name, "arguments": arguments})
        images = [c for c in result.get("content") or [] if isinstance(c, dict) and c.get("type") == "image"]
        if result.get("isError"):
            text = " ".join(c.get("text", "") for c in result.get("content") or [] if isinstance(c, dict))
            raise McpError(text.strip() or f"{name} failed")
        data = result.get("structuredContent")
        if isinstance(data, dict):
            return data, images
        for c in result.get("content") or []:
            if isinstance(c, dict) and c.get("type") == "text":
                try:
                    return json.loads(c["text"]), images
                except ValueError:
                    pass
        return {}, images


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

def _redeliverable(prev):
    """A prior record that may be replaced by a fresh attempt: a skip (no mapping then) or a
    failure that never reached the target."""
    return prev.get("state") == "skipped" or (prev.get("state") == "failed" and not prev.get("inboxWritten"))


class Deliverer:
    """`chiefs()` -> [{name, repo}] (roster); `chief_state(name, repo)` -> activity str or None
    (None = unknown/gone: no wake); `wake(name, repo, text)` -> {"ok": bool, ...};
    `mcp_factory(helper)` -> context manager with call(); `inbox(repo, message)` -> path."""

    def __init__(self, mappings, log, chiefs, chief_state, wake, mcp_factory, helper,
                 inbox=post_inbox, now=time.time, tz=None, sessions=lambda: [], send=None,
                 write_note=None, attempt_lock=None, write_files=write_local_files, spool_root=None):
        self.mappings, self.log, self.chiefs = mappings, log, chiefs
        self.chief_state, self.wake, self.mcp_factory = chief_state, wake, mcp_factory
        self.helper, self.now, self.tz = helper, now, tz
        # The inbox file name carries the date: stamp it with the same clock as the records.
        self.inbox = (lambda repo, message: post_inbox(repo, message, now=now)) if inbox is post_inbox else inbox
        # Session kind: `sessions()` -> [{name, cwd, machine, rowId, busy}] (live rows);
        # `send(row, text)` -> the Send path's result dict; `write_note(row, path, text)` raises on failure.
        self.sessions, self.send, self.write_note = sessions, send, write_note
        # `write_files(row, folder, [(name, local path)])`: the note's folder holds exactly these.
        self.write_files, self.spool_root = write_files, spool_root
        self.attempt_lock = attempt_lock or threading.Lock()

    def handle_event(self, event):
        """[result per tag: delivered/queued/failed/duplicate, or skipped when unmapped]; never raises."""
        item = event.get("item") or {}
        item_id = item.get("id")
        tags = list(dict.fromkeys(filter(None, map(normalize_tag, item.get("tags") or []))))
        if not item_id or not tags:
            return []
        by_tag = {m["tag"]: m for m in self.mappings.load() if isinstance(m.get("tag"), str)}
        out = []
        for tag in tags:
            m = by_tag.get(tag)
            if m is None or not m.get("enabled", True):
                reason = (f"no mapping for {tag}" if m is None else f"mapping for {tag} is disabled")
                out.append(self._skip(item_id, tag, reason))
                continue
            try:
                out.append(self._deliver_session(item_id, tag, m) if "session" in m
                           else self._deliver(item_id, tag, m))
            except Exception as e:  # never crash the hook
                out.append({"tag": tag, "result": "failed", "reason": str(e)[:300]})
        return out

    def resend(self, item_id, tag, max_age=None, force=False):
        """Re-deliver one SKIPPED record through the normal path (the note is re-read from
        Parklet). {ok, state, error}: ok=False only when nothing was attempted (no record, no or
        disabled mapping); a record that is no longer skipped is a no-op (ok, its state)."""
        with self.log.lock:
            prev = self.log.get(item_id, tag)
        if not prev:
            return {"ok": False, "state": None, "error": f"no skipped note {item_id} for {tag}"}
        if prev.get("state") != "skipped" and not (force and prev.get("state") in ("delivered", "failed")):
            return {"ok": True, "state": prev.get("state"), "error": prev.get("error")}
        if max_age is not None and self.now() - (prev.get("at") or 0) > max_age:
            return {"ok": False, "state": "skipped", "error": "older than the auto re-send window"}
        m = next((m for m in self.mappings.load() if m.get("tag") == tag), None)  # fresh: may be gone now
        if m is None:
            return {"ok": False, "state": "skipped", "error": f"no mapping for {tag}: map it to a session first"}
        if not m.get("enabled", True):
            return {"ok": False, "state": "skipped", "error": f"mapping for {tag} is disabled: enable it first"}
        try:
            if "session" in m:
                self._deliver_session(item_id, tag, m, force=force)
            else:
                self._deliver(item_id, tag, m)
        except Exception as e:  # the record stays queued; the retry loop picks it up
            return {"ok": True, "state": "queued", "error": str(e)[:300]}
        with self.log.lock:
            cur = self.log.get(item_id, tag) or {}
        return {"ok": True, "state": cur.get("state"), "error": cur.get("error")}

    def _skip(self, item_id, tag, reason):
        """A visible `skipped` row in Recent (never a silent drop). It never blocks a later
        delivery: `_redeliverable` lets the note through once a mapping exists."""
        with self.log.lock:
            prev = self.log.get(item_id, tag)
            if not prev or _redeliverable(prev):
                self.log.put({"itemId": item_id, "tag": tag, "chief": "-", "state": "skipped",
                              "at": self.now(), "error": reason, "woke": False, "inboxWritten": False})
        return {"tag": tag, "result": "skipped", "reason": reason}

    def _claim(self, item_id, tag, chief):
        with self.log.lock:
            prev = self.log.get(item_id, tag)
            if prev and not _redeliverable(prev):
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

    # ── session kind ──

    def _spool(self, item_id, tag):
        if not self.spool_root:
            return None
        return os.path.join(self.spool_root, _safe_name(f"{item_id}-{tag}", 200))

    def _drop_spool(self, rec):
        import shutil
        spool = self._spool(rec["itemId"], rec["tag"])
        if spool:
            shutil.rmtree(spool, ignore_errors=True)

    def _deliver_session(self, item_id, tag, m, force=False):
        """`force`: a re-send of a delivered note (edited since): re-read, replace its files."""
        with self.log.lock:
            prev = self.log.get(item_id, tag)
            if prev and not _redeliverable(prev) and not (force and prev.get("state") in ("delivered", "failed")):
                return {"tag": tag, "result": "duplicate"}
            rec = {"itemId": item_id, "tag": tag, "chief": m["session"], "project": m["project"],
                   "kind": "session", "state": "queued", "at": self.now(), "createdAt": self.now(),
                   "error": None, "woke": False, "inboxWritten": False}
            if len(self.log.queued()) >= QUEUE_MAX:
                rec.update(state="failed", error=f"queue full ({QUEUE_MAX} notes waiting): not stored")
                self.log.put(rec)
                return {"tag": tag, "result": "failed", "reason": rec["error"], "woke": False}
            self.log.put(rec)
        if not self.helper:
            return self._finish(rec, "failed", "parklet-mcp not found")
        try:
            with self.mcp_factory(self.helper) as mcp:
                full = getattr(mcp, "call_full", None)
                note, blocks = full("get_item", {"id": item_id}) if full else (mcp.call("get_item", {"id": item_id}), [])

                def fetch_image(aid):
                    if not full:
                        raise McpError("this Parklet cannot send pictures")
                    got = full("get_attachment", {"id": item_id, "attachmentId": aid})[1]
                    return got[0] if got else None

                spool = self._spool(item_id, tag) or tempfile.mkdtemp(prefix="parklet-att-")
                manifest = collect_attachments(note.get("attachments"), blocks, fetch_image, spool)
        except Exception as e:
            return self._finish(rec, "failed", f"could not read the note: {e}"[:300])
        rec["note"] = {k: note.get(k) for k in ("id", "title", "createdAt", "tags", "url", "body")}
        rec["note"]["attachments"] = manifest
        rec["spool"] = spool
        with self.log.lock:
            self.log.put(rec)
        return self.attempt(rec)

    def attempt(self, rec):
        """One try at a queued session record (single-flight across event + retry loop)."""
        with self.attempt_lock:
            with self.log.lock:
                cur = self.log.get(rec["itemId"], rec["tag"])
            if not cur or cur.get("state") != "queued" or not isinstance(cur.get("note"), dict):
                return {"tag": rec["tag"], "result": (cur or {}).get("state") or "gone"}
            return self._attempt(cur)

    def _attempt(self, rec):
        if self.now() - (rec.get("createdAt") or rec.get("at") or 0) > QUEUE_MAX_AGE_SEC:
            rec.pop("note", None)
            self._drop_spool(rec)
            return self._finish(rec, "failed", f"expired: {rec.get('error') or NOT_RUNNING} for "
                                               f"{QUEUE_MAX_AGE_SEC // 86400} days")
        if in_quiet_hours(self.now(), self.tz):
            return self._finish(rec, "queued", "quiet hours: sends at 07:00")
        rows = matching_sessions(self.sessions(), rec["chief"], rec["project"])
        if not rows:
            return self._finish(rec, "queued", NOT_RUNNING)
        note, error = rec["note"], None
        for row in rows:
            if row.get("busy"):
                error = error or f"{rec['chief']} is busy: waits until idle"
                continue
            path = note_path(row.get("cwd"), rec["itemId"])
            folder = note_folder(path)
            spool = rec.get("spool") or ""
            files = [(m["file"], os.path.join(spool, m["file"])) for m in note.get("attachments") or [] if m.get("file")]
            try:
                if any(not os.path.exists(src) for _, src in files):
                    raise OSError("the saved attachments are gone from the spool: re-send the note")
                # Always: a re-send with fewer files must not leave the old ones behind.
                self.write_files(row, folder, files)
                self.write_note(row, path, format_note(note, rec["tag"], rec["chief"],
                                                       folder if note.get("attachments") else None))
            except Exception as e:
                error = f"could not write the note file on {row.get('machine') or 'local'}: {e}"[:300]
                continue
            result = self.send(row, session_message(note, rec["tag"], path)) or {}
            if result.get("ok"):
                rec.update(inboxWritten=True, woke=True)
                rec.pop("note", None)
                if rec.get("spool"):
                    import shutil
                    shutil.rmtree(rec.pop("spool"), ignore_errors=True)
                return self._receipt(rec)
            error = (f"{rec['chief']} is busy: waits until idle" if result.get("needsConfirm")
                     else str(result.get("error") or result.get("reason") or "send refused")[:300])
        return self._finish(rec, "queued", error)

    def _receipt(self, rec):
        try:
            with self.mcp_factory(self.helper) as mcp:
                mcp.call("add_comment", {"id": rec["itemId"], "body": f"Sent to {rec['chief']}"})
        except Exception as e:
            return self._finish(rec, "failed", f"sent, receipt comment failed: {e}"[:300])
        return self._finish(rec, "delivered")

    # ── chief kind (legacy) ──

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
                mcp.call("add_comment", {"id": item_id, "body": f"Sent to {chief}"})
        except Exception as e:
            return self._finish(rec, "failed", f"delivered to the inbox, receipt comment failed: {e}"[:300])
        return self._finish(rec, "delivered")


# ── HTTP glue (pure: the server passes its collaborators) ──────────────────

PREFIX = "/api/parklet-chiefs"


class Service:
    def __init__(self, config_home, chiefs, chief_state, wake, mcp_factory=McpClient,
                 find=find_helper, now=time.time, tz=None, sessions=lambda: [], send=None,
                 write_note=None, spawn=None, write_files=write_local_files):
        self.store = MappingStore(os.path.join(config_home, MAPPINGS_FILE))
        self.log = DeliveryLog(os.path.join(config_home, DELIVERIES_FILE), now)
        self.chiefs, self.chief_state, self.wake = chiefs, chief_state, wake
        self.mcp_factory, self.find, self.now, self.tz = mcp_factory, find, now, tz
        self.sessions, self.send, self.write_note = sessions, send, write_note
        self.write_files, self.spool_root = write_files, os.path.join(config_home, SPOOL_DIR)
        self.attempt_lock = threading.Lock()
        # Background runner for the auto re-send (tests pass a list.append to run jobs by hand).
        self.spawn = spawn or (lambda job: threading.Thread(target=job, name="parklet-resend", daemon=True).start())
        self._ready = None  # (at, ready, problem)

    def deliverer(self):
        return Deliverer(self.store, self.log, self.chiefs, self.chief_state, self.wake,
                         self.mcp_factory, self.find(), now=self.now, tz=self.tz,
                         sessions=self.sessions, send=self.send, write_note=self.write_note,
                         attempt_lock=self.attempt_lock, write_files=self.write_files,
                         spool_root=self.spool_root)

    def retry_pending(self):
        """Try every queued session record once (oldest first). Never raises."""
        d = self.deliverer()
        out = []
        for rec in sorted(self.log.queued(), key=lambda r: r.get("createdAt") or r.get("at") or 0):
            if rec.get("kind") != "session":
                continue
            try:
                out.append(d.attempt(rec))
            except Exception as e:
                out.append({"tag": rec.get("tag"), "result": "error", "reason": str(e)[:200]})
        return out

    def start_retry_loop(self, interval=RETRY_SEC):
        def loop():
            while True:
                time.sleep(interval)
                try:
                    self.retry_pending()
                except Exception:
                    pass
        threading.Thread(target=loop, name="parklet-retry", daemon=True).start()

    def readiness(self):
        if self._ready and self.now() - self._ready[0] < READY_CACHE_SEC:
            return self._ready[1:]
        ready, problem = probe(self.mcp_factory, self.find())
        self._ready = (self.now(), ready, problem)
        return ready, problem

    def get(self):
        chiefs = self.chiefs()
        mappings = self.store.load()
        sessions = self.sessions()
        ready, problem = self.readiness()
        targets = {m["tag"]: {"running": bool(matching_sessions(sessions, m["session"], m.get("project")))}
                   for m in mappings if "session" in m and "tag" in m}
        return {"ok": True, "mappings": mappings, "suggestions": suggestions(mappings, chiefs, sessions),
                "chiefs": [{"name": c["name"], "repo": c["repo"]} for c in chiefs],
                "sessions": session_targets(sessions), "targets": targets,
                "recent": self.log.recent(), "parkletReady": ready, "parkletProblem": problem}

    def put(self, body):
        try:
            mappings = validate_mappings((body or {}).get("mappings") if isinstance(body, dict) else None,
                                         self.chiefs())
        except MappingError as e:
            return {"ok": False, "error": str(e)}, 400
        before = {m["tag"] for m in self.store.load() if m.get("enabled", True) and "tag" in m}
        self.store.save(mappings)
        opened = {m["tag"] for m in mappings if m.get("enabled", True)} - before
        if opened:  # UI never waits: the PUT answers now, the notes go out behind it
            self.spawn(lambda: self.resend_skipped(opened))
        return {"ok": True, "mappings": mappings}, 200

    def resend_skipped(self, tags, max_age=QUEUE_MAX_AGE_SEC):
        """Auto: re-deliver every skipped record of `tags` from the last `max_age` seconds,
        oldest first. The mapping is re-read per record (it may be deleted mid-run). Never raises."""
        out = []
        try:
            d = self.deliverer()
            cutoff = self.now() - max_age
            recs = sorted((r for r in self.log.skipped() if r.get("tag") in tags and (r.get("at") or 0) >= cutoff),
                          key=lambda r: r.get("at") or 0)
            for r in recs:
                try:
                    out.append(d.resend(r["itemId"], r["tag"], max_age=max_age))
                except Exception as e:
                    out.append({"ok": False, "state": None, "error": str(e)[:200]})
        except Exception as e:
            out.append({"ok": False, "state": None, "error": str(e)[:200]})
        return out

    def resend(self, body):
        """The Send button on a skipped row: no age limit. `force: true` re-sends a delivered or
        failed note too (edited after delivery: text and attachments are re-read and replaced)."""
        b = body if isinstance(body, dict) else {}
        item_id, (tag, _) = b.get("itemId"), tag_error(b.get("tag"))
        if not isinstance(item_id, str) or not item_id.strip() or len(item_id) > NAME_MAX or tag is None:
            return {"ok": False, "error": "body must be {itemId: str, tag: str}"}, 400
        return self.deliverer().resend(item_id, tag, force=b.get("force") is True), 200

    def test(self, body):
        tag = (body or {}).get("tag") if isinstance(body, dict) else None
        tag = normalize_tag(tag) or tag
        m = next((m for m in self.store.load() if m.get("tag") == tag), None)
        if m is None:
            return {"ok": False, "error": f"no mapping for tag {tag!r}"}, 200
        if "session" in m:
            error = self.session_test(m)
            return {"ok": error is None, "error": error}, 200
        if not any(c["name"] == m["chief"] and c["repo"] == m["repo"] for c in self.chiefs()):
            return {"ok": False, "error": f"chief {m['chief']} is gone"}, 200
        try:
            self.inbox_test(m)
        except OSError as e:
            return {"ok": False, "error": f"could not write the inbox: {e}"}, 200
        return {"ok": True, "error": None}, 200

    def session_test(self, m):
        """Now, outside quiet hours too (the owner pressed Test): a harmless file + one line to the
        best idle match. None = sent; else why not (nothing is queued for a test)."""
        rows = matching_sessions(self.sessions(), m["session"], m["project"])
        if not rows:
            return NOT_RUNNING
        row = rows[0]
        if row.get("busy"):
            return f"{m['session']} is busy; try again when it is idle"
        path = os.path.join(os.path.dirname(note_path(row.get("cwd"), "x")), "test.md")
        try:
            self.write_note(row, path, f"Test from Agent Bar: Parklet notes tagged {m['tag']} arrive in this "
                                       "folder, one file per note. Nothing to do.\n")
        except Exception as e:
            return f"could not write the test file on {row.get('machine') or 'local'}: {e}"[:300]
        result = self.send(row, f"[Parklet] Test from Agent Bar: notes tagged {m['tag']} will arrive as files "
                                f"like {path}. Nothing to do; no reply needed.") or {}
        if result.get("ok"):
            return None
        if result.get("needsConfirm"):
            return f"{m['session']} is busy; try again when it is idle"
        return str(result.get("error") or result.get("reason") or "send refused")[:300]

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
            if method == "POST" and path == PREFIX + "/resend":
                return self.resend(body)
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
