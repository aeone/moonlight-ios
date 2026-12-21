"""Star Citizen telemetry for trover's helper: live ship/player readouts and game actions.

Reads Star Citizen's own telemetry service (CIG's Telemetry SDK 5.0.0, gRPC on 127.0.0.1:2942)
and serves it as JSON plus a bottom-screen page. Sends only the documented game actions, one per
deliberate tap; a readout never triggers an action (SDK licence s.4).

Module API (shaped like trover's steam.py / sysctl.py):

  start(config=None)        start the stream thread (idempotent); config: address, roots, passphrase_file
  state()                   latest frame as JSON-able dict (+ connected/error/age_ms)
  actions(fresh=False)      [{name, category, holdable}] the game accepts now
  trigger(name, hold_ms=0)  {ok, status, message}
  health()                  {connected, code, error, passphrase_from, frame_age_ms, game_state, ...}

HTTP glue for the helper (it keeps its own key check for POST):

  get(path)   -> (body bytes, content type) or None     GET /sct/, /sct/state.json, /sct/actions, /sct/health
  post(path, args) -> dict or None                      POST /sct/action {name, hold_ms?}
"""
import json
import os

from .client import Telemetry, DEFAULT_ADDRESS

PREFIX = "/sct/"
HERE = os.path.dirname(os.path.abspath(__file__))
_t = None


def start(config=None):
    global _t
    if _t is None:
        c = dict(config or {})
        if not c.get("passphrase_file"):
            c["passphrase_file"] = os.environ.get("SCT_PASSPHRASE_FILE") or None
        _t = Telemetry(address=c.get("address") or os.environ.get("SCT_ADDRESS") or DEFAULT_ADDRESS,
                       roots=c.get("roots"), passphrase_file=c.get("passphrase_file"))
        _t.start()
    return _t


def state():
    return start().state()


def actions(fresh=False):
    return start().actions(fresh=fresh)


def trigger(name, hold_ms=0):
    return start().trigger(name, hold_ms)


def health():
    return start().health()


def _page():
    with open(os.path.join(HERE, "web", "sct.html"), "rb") as f:
        return f.read()


def get(path):
    p = path.split("?")[0]
    if not p.startswith(PREFIX[:-1]):
        return None
    if p in ("/sct", "/sct/", "/sct/index.html"):
        return _page(), "text/html; charset=utf-8"
    if p == "/sct/state.json":
        d = state()
    elif p == "/sct/actions":
        try:
            d = {"actions": actions(fresh="fresh" in path)}
        except Exception as e:
            from .client import _explain_exc
            d = {"actions": [], "error": _explain_exc(e)}
    elif p == "/sct/health":
        d = health()
    else:
        return None
    return json.dumps(d).encode(), "application/json"


def post(path, args):
    p = path.split("?")[0]
    if p != "/sct/action":
        return None
    try:
        hold = int(args.get("hold_ms") or 0)
    except (TypeError, ValueError):
        return {"ok": False, "status": "bad_request", "message": "hold_ms must be a number"}
    return trigger(str(args.get("name", "")), hold)
