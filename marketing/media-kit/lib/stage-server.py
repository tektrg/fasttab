"""Serves one made-up page per demo tab (demo/stage.json) on 127.0.0.1.
Chrome reaches it by real-looking host names (--host-resolver-rules); Safari by
http://127.0.0.1:PORT/<host>/<path>. Usage: python3 -I stage-server.py <stage.json> <port>"""
import html, json, sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import urlsplit

stage = json.load(open(sys.argv[1]))
pages = {}
for tab in [t for b in stage["chromium"] for t in b["tabs"]] + stage["safari"]:
    u = urlsplit(tab["url"])
    pages[(u.hostname, u.path)] = tab

def render(tab):
    t, s = html.escape(tab["title"]), html.escape(tab["site"])
    body = html.escape(stage["body"])
    return f"""<!doctype html><meta charset=utf-8><title>{t}</title>
<style>/* made-up site styling, not app UI. indie-design: allow */ body{{font:18px/1.6 -apple-system,system-ui,sans-serif;max-width:680px;margin:64px auto;padding:0 24px;color:#222;background:#fbfaf7}}
.site{{font-weight:600;letter-spacing:.04em;text-transform:uppercase;font-size:13px;opacity:.6}}h1{{font-size:40px;line-height:1.15}}
.ph{{height:14px;background:#e9e6df;border-radius:7px;margin:14px 0}}</style>
<div class=site>{s}</div><h1>{t}</h1><p>{body}</p>""" + "".join(
        f'<div class=ph style="width:{w}%"></div>' for w in (96, 88, 92, 70, 95, 84, 60))

class H(BaseHTTPRequestHandler):
    def do_GET(self):
        host = (self.headers.get("Host") or "").split(":")[0]
        path = self.path.split("?")[0]
        if host in ("127.0.0.1", "localhost"):
            parts = path.lstrip("/").split("/", 1)
            host, path = parts[0], "/" + (parts[1] if len(parts) > 1 else "")
        tab = pages.get((host, path))
        data = render(tab).encode() if tab else b"not a demo page"
        self.send_response(200 if tab else 404)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.end_headers(); self.wfile.write(data)
    def log_message(self, *a): pass

ThreadingHTTPServer(("127.0.0.1", int(sys.argv[2])), H).serve_forever()
