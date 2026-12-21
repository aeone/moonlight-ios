"""Run the integration on its own (no trover helper): python -m sctelemetry --port 8745

Serves the same routes the helper mounts. With --key-file, POST /sct/action needs X-Helper-Key
(and X-Sys: 1, as the helper asks), exactly like the helper.
"""
import argparse
import hmac
import json
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import sctelemetry as sct

KEY = None


class H(BaseHTTPRequestHandler):
    def _send(self, code, body, ct):
        self.send_response(code)
        self.send_header("Content-Type", ct)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path.split("?")[0] == "/":
            self.send_response(302); self.send_header("Location", "/sct/"); self.end_headers(); return
        r = sct.get(self.path)
        if r is None:
            self.send_error(404); return
        self._send(200, *r)

    def do_POST(self):
        if self.headers.get("X-Sys") != "1":
            self.send_error(403); return
        if KEY and not hmac.compare_digest(self.headers.get("X-Helper-Key", "").encode(), KEY.encode()):
            self.send_error(401, "Needs the helper key"); return
        try:
            n = int(self.headers.get("Content-Length") or 0)
            args = json.loads(self.rfile.read(min(n, 4096)) or b"{}")
            d = sct.post(self.path, args)
        except Exception as e:
            d = {"ok": False, "status": "error", "message": str(e)}
        if d is None:
            self.send_error(404); return
        self._send(200, json.dumps(d).encode(), "application/json")

    def log_message(self, *a):
        pass


def main():
    global KEY
    ap = argparse.ArgumentParser()
    ap.add_argument("--port", type=int, default=8745)
    ap.add_argument("--bind", default="127.0.0.1")
    ap.add_argument("--game", default=None, help="telemetry address, default 127.0.0.1:2942")
    ap.add_argument("--passphrase-file", default=None)
    ap.add_argument("--root", action="append", default=None, help="Star Citizen folder (repeatable)")
    ap.add_argument("--key-file", default=None)
    a = ap.parse_args()
    if a.key_file:
        KEY = open(a.key_file, encoding="utf-8").read().strip() or None
    sct.start({"address": a.game, "roots": a.root, "passphrase_file": a.passphrase_file})
    print("sctelemetry on http://%s:%d/sct/" % (a.bind, a.port), flush=True)
    ThreadingHTTPServer((a.bind, a.port), H).serve_forever()


if __name__ == "__main__":
    main()
