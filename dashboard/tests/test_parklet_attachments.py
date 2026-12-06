#!/usr/bin/env python3
"""Direct-run tests for Parklet note ATTACHMENTS reaching the agent's inbox (2026-12-06: a note's
screenshot was dropped, only its text arrived).
- Images from get_item's image blocks (attachment order) land next to the note as
  <id>/image-N.<ext>; images get_item skipped are fetched one by one with get_attachment.
- Per-file and per-note size caps: what is skipped is named in the note, with why.
- Non-image files: Parklet gives agents only their text -> saved as a .txt, the note says so.
- Missing pictures (fetch fails, no image block) are named in the note; delivery still goes out.
- A forced re-send (note edited after delivery) replaces the folder: no stale files left.
- Attachments are written BEFORE the note, so the note never links a file that is not there.
Fake MCP, temp dirs, fixed clock. Hostile input: only `$(echo INJECTED)`."""
import base64
import json
import os
import sys
import tempfile
from datetime import datetime

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(os.path.dirname(HERE), "server", "lib"))
import app_hook_events as ahe  # noqa: E402
import parklet_chief as pc  # noqa: E402

SENTINEL = "$(echo INJECTED)"
ITEM = "A366EF4B-6D93-49B6-8331-034497712513"
TAG = "project/fasttab"
MAP = {"tag": TAG, "session": "fasttab-chief", "project": "fasttab", "enabled": True}
PNG = b"\x89PNG\r\n\x1a\nfake-png-bytes"
JPG = b"\xff\xd8\xff\xe0fake-jpeg"
fails = []


def check(label, got, want):
    ok = got == want
    if not ok:
        fails.append(f"{label}: got {got!r} want {want!r}")
    print(f"  {'PASS' if ok else 'FAIL'}  {label}")


def img_att(aid, name, included=True, mime="image/png"):
    image = {"included": True, "mimeType": mime, "width": 10, "height": 10} if included \
        else {"included": False, "skipReason": "More than 5 images; call get_attachment with its attachmentId."}
    return {"attachmentId": aid, "name": name, "mediaType": mime, "text": None, "image": image}


def block(data, mime="image/png"):
    return {"type": "image", "mimeType": mime, "data": base64.b64encode(data).decode()}


class FakeMcp:
    """attachments: get_item's attachment list; blocks: its image blocks; extra: aid -> bytes for
    get_attachment (missing aid = error)."""

    def __init__(self, attachments=(), blocks=(), extra=None, body="see this"):
        self.attachments, self.blocks, self.extra, self.body = list(attachments), list(blocks), extra or {}, body
        self.calls = []

    def __call__(self, helper):
        return self

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False

    def call(self, name, args):
        return self.call_full(name, args)[0]

    def call_full(self, name, args):
        self.calls.append((name, args))
        if name == "get_item":
            return ({"id": ITEM, "title": f"Card {SENTINEL}", "tags": [TAG], "body": self.body,
                     "createdAt": "2026-12-06T04:53:32Z", "attachments": self.attachments}, list(self.blocks))
        if name == "get_attachment":
            data = self.extra.get(args["attachmentId"])
            if data is None:
                raise pc.McpError("entry not found")
            return ({"id": ITEM, "attachmentId": args["attachmentId"], "image": {"included": True}}, [block(data)])
        return ({"added": True}, [])


class World:
    def __init__(self, mcp):
        self.tmp = tempfile.mkdtemp()
        self.root = os.path.join(self.tmp, "fasttab")
        os.makedirs(self.root)
        self.now_ts = datetime(2026, 12, 6, 10, 30).timestamp()
        self.mcp = mcp
        self.sent, self.order = [], []
        self.rows = [{"name": "fasttab-chief", "cwd": self.root, "machine": "local", "busy": False, "rowId": "r0"}]
        self.svc = pc.Service(os.path.join(self.tmp, "cfg"), lambda: [], lambda n, r: None,
                              lambda n, r, t: {"ok": False}, mcp_factory=self.mcp,
                              find=lambda: "/fake/parklet-mcp", now=lambda: self.now_ts,
                              sessions=lambda: list(self.rows), send=self._send,
                              write_note=self._write_note, write_files=self._write_files)
        self.svc.store.save([MAP])

    def _write_note(self, row, path, text):
        self.order.append("note")
        pc.write_local_file(path, text)

    def _write_files(self, row, folder, files):
        self.order.append("files")
        pc.replace_local_folder(folder, files)

    def _send(self, row, text):
        self.sent.append(text)
        return {"ok": True}

    def event(self):
        e = {"event": "entry.created", "v": 1, "app": "parklet", "eventId": "evt",
             "occurredAt": "2026-12-06T04:53:32Z",
             "item": {"id": ITEM, "tags": [TAG], "kind": "note", "origin": "local", "hasSecrets": False},
             "paths": {"library": "/x/lib.sqlite"}}
        return self.svc.deliverer().handle_event(ahe.validate(e))

    @property
    def folder(self):
        return os.path.join(self.root, ".claude", "parklet-inbox", ITEM)

    def note(self):
        with open(self.folder + ".md") as f:
            return f.read()

    def files(self):
        return sorted(os.listdir(self.folder)) if os.path.isdir(self.folder) else []

    def read(self, name):
        with open(os.path.join(self.folder, name), "rb") as f:
            return f.read()

    def state(self):
        return (self.svc.log.get(ITEM, TAG) or {}).get("state")

    def spool_left(self):
        spool = os.path.join(self.tmp, "cfg", pc.SPOOL_DIR)
        return [] if not os.path.isdir(spool) else os.listdir(spool)


print("one image: saved next to the note and linked by absolute path")
w = World(FakeMcp([img_att("a1", "shot.png")], [block(PNG)]))
w.event()
check("delivered", w.state(), "delivered")
check("file saved", (w.files(), w.read("image-1.png")), (["image-1.png"], PNG))
check("note links the file", os.path.join(w.folder, "image-1.png") in w.note(), True)
check("note names the original", "shot.png" in w.note(), True)
check("files written before the note", w.order, ["files", "note"])
check("spool cleaned after delivery", w.spool_left(), [])
check("sentinel kept as text, never run", (SENTINEL in w.note(), "INJECTED\n" in w.note()), (True, False))

print("several images, incl. one get_item skipped (fetched with get_attachment) and a jpeg")
atts = [img_att("a1", "one.png"), img_att("a2", "two.jpg", mime="image/jpeg"), img_att("a3", "six.png", included=False)]
w = World(FakeMcp(atts, [block(PNG), block(JPG, "image/jpeg")], extra={"a3": PNG + b"3"}))
w.event()
check("three files in order", w.files(), ["image-1.png", "image-2.jpg", "image-3.png"])
check("skipped one fetched", w.read("image-3.png"), PNG + b"3")
check("get_attachment called for it", [a["attachmentId"] for n, a in w.mcp.calls if n == "get_attachment"], ["a3"])

print("missing picture: fetch fails -> named in the note, delivery still goes out")
w = World(FakeMcp([img_att("a1", "gone.png", included=False)], []))
w.event()
check("delivered anyway", w.state(), "delivered")
check("no file", w.files(), [])
check("note says missing", ("gone.png" in w.note(), "MISSING" in w.note()), (True, True))

print("image block count short (get_item said included, no block) -> missing, not shifted")
w = World(FakeMcp([img_att("a1", "first.png"), img_att("a2", "second.png")], [block(PNG)]))
w.event()
check("first saved", w.files(), ["image-1.png"])
check("second named missing", "second.png" in w.note() and "MISSING" in w.note(), True)

print("big file: over the per-file cap is skipped and named")
w = World(FakeMcp([img_att("a1", "huge.png"), img_att("a2", "small.png")],
                  [block(b"x" * (pc.ATTACH_FILE_MAX + 1)), block(PNG)]))
w.event()
check("only the small one", w.files(), ["image-2.png"])
check("note says skipped, too big", ("huge.png" in w.note(), "too big" in w.note().lower()), (True, True))

print("per-note total cap")
n = pc.ATTACH_TOTAL_MAX // pc.ATTACH_FILE_MAX + 2
w = World(FakeMcp([img_att(f"a{i}", f"p{i}.png") for i in range(n)], [block(b"y" * pc.ATTACH_FILE_MAX)] * n))
w.event()
check("stops under the total", sum(len(w.read(f)) for f in w.files()) <= pc.ATTACH_TOTAL_MAX, True)
check("rest named as skipped", "total" in w.note().lower(), True)

print("non-image file: its text is saved, the note says the original stays in Parklet")
pdf = {"attachmentId": "f1", "name": f"spec {SENTINEL}.pdf", "mediaType": "application/pdf", "text": "PDF TEXT"}
bin_ = {"attachmentId": "f2", "name": "data.zip", "mediaType": "application/zip", "text": None}
w = World(FakeMcp([pdf, bin_], []))
w.event()
txt = [f for f in w.files() if f.endswith(".txt")]
check("one .txt", len(txt), 1)
check("txt has the text", b"PDF TEXT" in w.read(txt[0]), True)
check("no shell chars in file name", any(c in txt[0] for c in "$() "), False)
check("zip named, not available", ("data.zip" in w.note(), "open it in Parklet" in w.note()), (True, True))

print("no attachments: no folder, note unchanged shape")
w = World(FakeMcp([], []))
w.event()
check("no folder", os.path.isdir(w.folder), False)
check("no attachments section", "Attachments" in w.note(), False)

print("edited after delivery: forced re-send re-reads the note and replaces the folder")
w = World(FakeMcp([img_att("a1", "old.png"), img_att("a2", "old2.png")], [block(PNG), block(PNG)]))
w.event()
check("first delivery: two files", len(w.files()), 2)
w.mcp.attachments, w.mcp.blocks, w.mcp.body = [img_att("b1", "new.png")], [block(JPG)], "edited text"
reply, status = w.svc.handle("POST", pc.PREFIX + "/resend", lambda: json.dumps({"itemId": ITEM, "tag": TAG, "force": True}).encode(),
                             False, "127.0.0.1", "application/json")
check("resend ok", (status, reply["ok"], reply["state"]), (200, True, "delivered"))
check("stale files gone", (w.files(), w.read("image-1.png")), (["image-1.png"], JPG))
check("note has new text", "edited text" in w.note(), True)
check("sent twice", len(w.sent), 2)
reply, _ = w.svc.handle("POST", pc.PREFIX + "/resend", lambda: json.dumps({"itemId": ITEM, "tag": TAG}).encode(),
                        False, "127.0.0.1", "application/json")
check("without force a delivered note is a no-op", (reply["state"], len(w.sent)), ("delivered", 2))

print("target not running: attachments wait in the spool, go out on retry")
w = World(FakeMcp([img_att("a1", "shot.png")], [block(PNG)]))
rows, w.rows = w.rows, []
w.event()
check("queued", w.state(), "queued")
check("spool holds it", len(w.spool_left()), 1)
check("record holds no image bytes", "ZmFrZS" not in json.dumps(w.svc.log.get(ITEM, TAG)), True)
w.rows = rows
w.svc.retry_pending()
check("delivered on retry", (w.state(), w.files()), ("delivered", ["image-1.png"]))
check("spool cleaned", w.spool_left(), [])

print("file write fails: stays queued, the note is not written")
w = World(FakeMcp([img_att("a1", "shot.png")], [block(PNG)]))


def boom(row, folder, files):
    raise OSError("disk full")


w.svc.write_files = boom
w.event()
check("queued", w.state(), "queued")
check("no note file", os.path.exists(w.folder + ".md"), False)

print("old fake MCP without call_full still delivers (text only)")


class OldMcp(FakeMcp):
    call_full = None

    def call(self, name, args):
        return FakeMcp.call_full(self, name, args)[0]


w = World(OldMcp([img_att("a1", "shot.png")], [block(PNG)]))
w.event()
check("delivered", w.state(), "delivered")
check("image named missing", "MISSING" in w.note(), True)

if fails:
    print(f"\n{len(fails)} FAILED:")
    for f in fails:
        print("  " + f)
    sys.exit(1)
print("\nall passed")
