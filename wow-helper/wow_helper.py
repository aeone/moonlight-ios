#!/usr/bin/env python3
"""WoW Forever companion helper (read-only) — DS Forever-replacement web companion.

Follows WoW's Logs/General.log, reassembles the WCB1 documents DS Forever's add-ons write there,
keeps the latest of each type (merging the part-documents: `full` per key, `character` per `c`
part, `full.actionbar` per hud/hudS), and serves:

  /                the companion page (web/ next to this file; a built-in page as fallback)
  /state.json      merged snapshot for the page (map+pos+trail, player, bags, equipped,
                   actionbar hud/hudS, character parts, quests, party, auras, chat, social, dungeon)
  /health          JSON: log path, per-document age, game live / logged out
  /raw/<type>.json last raw document of a type (social: {parts:{me,group,friends,guild,...}})
  /icon/<id>.jpg   36px spell/item icon by fileDataID (404 when unknown)
  /xiv/...         FFXIV: passed on to the Anim Menu plugin on 127.0.0.1:18090 (state, hotbars, tree; POST do)

Writes nothing to the game folder. Needs only Python 3.8+.

  python wow_helper.py [--wow "D:\\Games\\World of Warcraft"] [--port 8744] [--log FILE]
"""
import argparse, json, os, re, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
try:
    import sysctl      # Windows desktop controls (System tab); absent on other platforms
except Exception:
    sysctl = None
try:
    import sysinput      # mouse and a held F for the Star Citizen page's trackpad layers (/sys/input)
except Exception:
    sysinput = None
try:
    import sc as scactions   # Star Citizen action list (/sc/actions)
except ImportError:
    scactions = None
try:
    import steam             # Steam games: list, covers, launch in Big Picture (/steam/...)
except Exception:
    steam = None
try:
    import sctelemetry as sct   # Star Citizen Game Telemetry: live readouts + actions (/sct/...)
    sct.start()                 # background thread; idles quietly until the game's telemetry is on
except Exception:
    sct = None
import hmac

# The shared key (helper.key next to this file, from 1Password item "Freyia helper key"). When it is
# there, every action (POST) needs it in X-Helper-Key; reading stays open. Without it, actions only
# need X-Sys, as before.
KEYFILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'helper.key')
def helper_key():
    try:
        return open(KEYFILE, encoding='utf-8').read().strip() or None
    except OSError:
        return None

LINE = re.compile(rb'WCB1\|(\d+)\|(\d+)/(\d+)\|(.*)$')
STATE = {}          # type -> {"doc": parsed, "at": time}
PARTS = {}          # first-seq -> {part: (n, bytes)}
LOCK = threading.Lock()
LOGINFO = {"path": None}
STARTED = time.time()
HELPERV = "wc-helper3"

def feed(raw_line):
    m = LINE.search(raw_line.rstrip(b'\r'))
    if not m:
        return
    seq, i, n, body = int(m[1]), int(m[2]), int(m[3]), m[4]
    key = seq - i
    d = PARTS.setdefault(key, {})
    d[i] = (n, body)
    if len(d) == n:
        data = b''.join(d[k][1] for k in range(1, n + 1))
        del PARTS[key]
        try:
            doc = json.loads(data.decode('utf8', 'replace'))
        except ValueError:
            return
        t = doc.get('type') or ('hud' if 'hud' in doc else None)
        if t in KEEP:
            with LOCK:
                if t == "full":
                    # `full` arrives as part-documents (bags / actionbar hud / hudS ...):
                    # keep the newest of each key...
                    old = STATE.get("full", {}).get("doc", {})
                    doc = {**old, **{k: v for k, v in doc.items() if k not in ("type", "v")}}
                    # ...and merge the actionbar INSIDE the actionbar, so a hudS-only document
                    # does not erase the hud layout (and vice versa).
                    ab = dict(old.get("actionbar") or {})
                    new_ab = doc.get("actionbar")
                    if isinstance(new_ab, dict):
                        ab.update(new_ab)
                        doc["actionbar"] = ab
                    doc["type"] = "full"
                elif t == "social":
                    # the Social add-on sends one part per document (me/group/friends/ignore/guild/
                    # requests/allies) as {"k": part, "s": doc}; keep the newest of each part.
                    old = STATE.get("social", {}).get("doc", {})
                    parts = dict(old.get("parts") or {})
                    pat = dict(old.get("at") or {})
                    k, sd = doc.get("k"), doc.get("s")
                    if isinstance(k, str) and isinstance(sd, dict):
                        parts[k] = sd
                        pat[k] = time.time()
                    doc = {"type": "social", "v": doc.get("v"), "parts": parts, "at": pat}
                elif t == "character":
                    # the Character add-on sends only the parts that changed; merge `c` part by part.
                    old = STATE.get("character", {}).get("doc", {})
                    c = dict(old.get("c") or {})
                    new_c = doc.get("c")
                    if isinstance(new_c, dict):
                        c.update(new_c)
                    doc["c"] = c
                    doc["type"] = "character"
                STATE[t] = {"doc": doc, "at": time.time(), "n": next(SEQ)}
    if len(PARTS) > 400:           # drop the oldest unfinished documents
        for k in sorted(PARTS)[:200]:
            del PARTS[k]

SEQ = __import__("itertools").count()   # document order, so a replayed old "bye" is not newer than later documents
KEEP = {"pos", "auras", "party", "quests", "aggro", "bye", "full", "chat", "pad",
        "character", "beat", "dungeon", "mapart", "social"}

def newest_log(wow):
    best = None
    for sub in ("_forever_", "_classic_beta_"):
        p = os.path.join(wow, sub, "Logs", "General.log")
        if os.path.exists(p) and (best is None or os.path.getmtime(p) > os.path.getmtime(best)):
            best = p
    return best

def follow(wow):
    f, pos, path = None, 0, None
    while True:
        try:
            p = newest_log(wow)
            if p != path or f is None:
                if f: f.close()
                path, LOGINFO["path"] = p, p
                if not p:
                    time.sleep(2); continue
                f = open(p, 'rb')
                size = os.path.getsize(p)
                start = max(0, size - 8_000_000)     # the file can be 1+ GB: read only the tail
                f.seek(start)
                if start: f.readline()
                pos = f.tell()
            size = os.path.getsize(p)
            if size < pos:                            # truncated at a client launch
                f.seek(0); pos = 0
                with LOCK:
                    STATE.clear(); PARTS.clear()
            f.seek(pos)
            chunk = f.read(1_000_000)
            if chunk:
                end = chunk.rfind(b'\n')
                if end < 0:
                    time.sleep(0.3); continue
                chunk = chunk[:end + 1]
                pos += len(chunk)
                for ln in chunk.split(b'\n'):
                    feed(ln)
                continue
        except OSError:
            f = None
        except MemoryError:
            # the PC is short of memory (a big game running): keep the thread alive and try again
            time.sleep(2)
        time.sleep(0.4)

def _age(t):
    return round(time.time() - STATE[t]["at"], 1) if t in STATE else None

def _g(t):
    return STATE.get(t, {}).get("doc") if t in STATE else None

def snapshot():
    with LOCK:
        age = _age
        pos, au, pa, qu = _g("pos"), _g("auras"), _g("party"), _g("quests")
        fu = _g("full")
        # game / live: the common header of every companion's state (companion-packs/STATE.md)
        out = {"game": "wow", "helper": HELPERV, "log": LOGINFO["path"], "ages": {t: _age(t) for t in STATE}}
        # logged out: "bye" is the newest document AND auras are stale (live auras mean the game is
        # running; the add-on also says bye on a /reload). A fresh in-fight "beat" means live.
        ba = _age("beat")
        aa = age("auras")
        live = (ba is not None and ba < 30) or (aa is not None and aa < 120)
        out["loggedOut"] = ("bye" in STATE and
                            STATE["bye"]["n"] > max([STATE[k]["n"] for k in STATE if k != "bye"] or [-1])
                            and (age("auras") is None or age("auras") > 60))
        out["gameLive"] = bool(live) and not out["loggedOut"]
        out["live"] = out["gameLive"]

        # ---- map: the rich collectMap snapshot with the fast position tick merged on top ----
        m = {}
        if isinstance(fu, dict) and isinstance(fu.get("map"), dict):
            m = dict(fu["map"])
        if pos:
            p = pos.get("map") or {}
            for k in ("mapID", "x", "y", "facing", "indoors", "tr", "ag", "fms", "fmax"):
                if k in p: m[k] = p[k]
        if m:
            out["map"] = m
        out["mapAge"] = age("full")
        out["posAge"] = age("pos")

        # ---- player / money ----
        if isinstance(fu, dict) and isinstance(fu.get("player"), dict):
            out["player"] = fu["player"]

        # ---- bags ----
        if isinstance(fu, dict) and isinstance(fu.get("bags"), dict):
            b = fu["bags"]
            used = (b["total"] - b["free"]) if isinstance(b.get("total"), int) and isinstance(b.get("free"), int) else None
            out["bags"] = {"free": b.get("free"), "total": b.get("total"), "used": used,
                           "bags": [{k: x.get(k) for k in ("bag", "slots", "free", "name")} for x in b.get("bags", [])],
                           "items": b.get("items", [])}
            out["bagsAge"] = age("full")

        # ---- equipped (paper doll rows) ----
        # (real data: a dict {slots:[...], ilvl, ammo, ...}; older/synthetic: a plain list of slots)
        eqd = fu.get("equipped") if isinstance(fu, dict) else None
        if isinstance(eqd, dict) and isinstance(eqd.get("slots"), list):
            out["equipped"] = eqd["slots"]
            out["equippedInfo"] = {k: eqd.get(k) for k in ("ilvl", "ammo", "ammoNeeded", "alertc") if k in eqd}
        elif isinstance(eqd, list):
            out["equipped"] = eqd

        # ---- action bar: hud (layout) + hudS (state) ----
        if isinstance(fu, dict) and isinstance(fu.get("actionbar"), dict):
            out["actionbar"] = fu["actionbar"]
            out["barAge"] = age("full")

        # ---- character session parts (who / stats / rep / skills / currency / sets / pet ...) ----
        cd = _g("character")
        if isinstance(cd, dict):
            c = cd.get("c") or {}
            # sx is the deep stats tree, str the game's string table, grid/eqs/tabs/pad the pad-controller
            # plumbing: /raw/character.json only
            out["char"] = {k: v for k, v in c.items() if k not in ("sx", "str", "grid", "eqs", "tabs", "pad")}
            out["charAge"] = age("character")

        # ---- auras ----
        if au:
            now = au.get("now", 0)
            f = lambda lst: [{"n": a.get("n"), "left": (round(a["exp"] - now) if a.get("exp") else None),
                              "me": a.get("me"), "tip": (a.get("tip") or [])[1:], "i": a.get("i"),
                              "dur": a.get("dur"), "s": a.get("s"), "t": a.get("t"), "sp": a.get("sp")}
                             for a in lst or []]
            out["buffs"], out["debuffs"] = f(au.get("b")), f(au.get("d"))
            out["aurasAge"] = age("auras")

        # ---- party ----
        if pa:
            p = pa.get("p", {})
            out["party"] = [{k: m.get(k) for k in ("n", "c", "lv", "role", "dead", "off", "pt", "col", "u")} for m in p.get("m", [])]
            out["partyInfo"] = {k: p.get(k) for k in ("grp", "fight", "on") if k in p}

        # ---- quests ----
        if qu:
            q = qu.get("q", {})
            out["quests"] = [{"title": x.get("title"), "lv": x.get("lv"), "zone": x.get("zone"),
                              "done": x.get("done"), "ready": x.get("ready"), "failed": x.get("failed"),
                              "obj": [o.get("t") for o in x.get("obj", [])],
                              # detail for the quest page (all optional)
                              "id": x.get("id"), "desc": x.get("desc"), "dist": x.get("dist"),
                              "rw": x.get("rw"), "turnin": (x.get("qdb") or {}).get("turnin"),
                              "x": x.get("x"), "y": x.get("y"), "watch": x.get("watch"),
                              "trivial": x.get("trivial"), "grp": x.get("grp"), "freq": x.get("freq"),
                              "canAbandon": x.get("canAbandon"),
                              "objs": [{k: o.get(k) for k in ("t", "f", "have", "need", "k")}
                                       for o in x.get("obj", [])]} for x in q.get("list", [])]
            out["questMaps"] = q.get("qdbMaps")
            out["questFocus"] = q.get("focus")
            out["questMax"] = q.get("maxQ")

        # ---- chat ----
        c = _g("chat")
        if c and isinstance(c.get("chat"), dict):
            out["chat"] = c["chat"].get("lines", [])[-250:]
            out["chatCan"] = c["chat"].get("can")

        # ---- social (friends / guild / group / ... from the Social add-on, one entry per part) ----
        so = _g("social")
        if so:
            out["social"] = so.get("parts", {})
            out["socialAges"] = {k: round(time.time() - t, 1) for k, t in (so.get("at") or {}).items()}

        # ---- dungeon atlas ----
        d = _g("dungeon")
        if d: out["dungeon"] = d
        return out

def health():
    with LOCK:
        ages = {t: _age(t) for t in STATE}
        ba = _age("beat")
        aa = ages.get("auras")
        live = (ba is not None and ba < 30) or (aa is not None and aa < 120)
        logged_out = ("bye" in STATE and
                      STATE["bye"]["n"] > max([STATE[k]["n"] for k in STATE if k != "bye"] or [-1]))
        out = {"helper": HELPERV, "started": int(STARTED), "uptimeS": round(time.time() - STARTED),
               "log": LOGINFO["path"], "ages": ages, "beatAge": ba, "posAge": ages.get("pos"),
               "aurasAge": ages.get("auras"), "loggedOut": logged_out,
               "gameLive": bool(live) and not logged_out,
               "features": [f for f, on in (("steam", steam), ("sys", sysctl), ("sc", scactions), ("sct", sct),
                                                     ("input", sysinput if sysinput is not None and sysinput.INPUT.available() else None),
                                                     ("packs", packs_dir()), ("xiv", XIV)) if on is not None],
               "needsKey": helper_key() is not None}
        return out

def raw(t):
    with LOCK:
        return STATE.get(t, {}).get("doc")

WEB = os.path.join(os.path.dirname(os.path.abspath(__file__)), "web")
MIME = {".html": "text/html; charset=utf-8", ".js": "text/javascript; charset=utf-8",
        ".css": "text/css; charset=utf-8", ".svg": "image/svg+xml", ".png": "image/png",
        ".json": "application/json"}

def serve_static(path):
    """Serve a file from web/ next to this script. Safe basenames only ('/', '..' rejected)."""
    name = path.lstrip("/") or "index.html"
    if "/" in name or ".." in name or name.startswith("."):
        return None
    ext = os.path.splitext(name)[1].lower()
    fp = os.path.join(WEB, name)
    if not os.path.isfile(fp):
        return None
    try:
        with open(fp, "rb") as fh:
            return fh.read(), MIME.get(ext, "application/octet-stream")
    except OSError:
        return None

# ---- companion packs (companion-packs/SCHEMA.md): /packs/ lists them, /packs/<id>.json is one.
# Looked for in companion-packs/packs next to this script (the deploy), then in the repo's
# companion-packs/packs one level up (running from a checkout), or the folder given by --packs.
PACKS_DIRS = [os.path.join(os.path.dirname(os.path.abspath(__file__)), "companion-packs", "packs"),
              os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "companion-packs", "packs")]

def packs_dir():
    for d in PACKS_DIRS:
        if os.path.isdir(d):
            return d
    return None

def pack_bytes(name):
    """A pack's file as it is on disk, or None. Names are [a-z0-9-] only, so no path can escape."""
    d = packs_dir()
    if d is None or not re.fullmatch(r'[a-z0-9][a-z0-9-]{0,39}', name):
        return None
    fp = os.path.join(d, name + ".json")
    try:
        with open(fp, "rb") as fh:
            return fh.read()
    except OSError:
        return None

def packs_list():
    d = packs_dir()
    out = []
    for f in sorted(os.listdir(d)) if d else []:
        stem = f[:-5]
        if not f.endswith(".json") or not re.fullmatch(r'[a-z0-9][a-z0-9-]{0,39}', stem):
            continue
        try:
            with open(os.path.join(d, f), encoding="utf-8") as fh:
                p = json.load(fh)
        except (OSError, ValueError):
            continue
        if isinstance(p, dict):
            out.append({"id": stem, "title": p.get("title"), "game": p.get("game"), "version": p.get("version"),
                        "draft": bool(p.get("draft")), "path": "packs/%s.json" % stem})
    return {"packs": out}

# ---- FFXIV pass-through (companion-packs/packs/xiv.json has state.base "xiv/"): /xiv/<route> goes to
# the Anim Menu Dalamud plugin's control server, which listens only on this PC's 127.0.0.1:18090, so a
# pack renderer on another device can drive FFXIV streamed from here. Only the plugin's own routes go
# through: reads like every other helper page, /xiv/do (a command) with the helper's action auth (the
# helper adds the plugin's X-Panel header itself). --xiv off turns it off.
XIV = ("127.0.0.1", 18090)
XIV_GET = {"/xiv/state": "/state", "/xiv/hotbars": "/hotbars", "/xiv/tree": "/tree"}
XIV_POST = {"/xiv/do": "/do"}
XIV_BODY_MAX = 1024          # the plugin refuses a command over 300 characters anyway
XIV_REPLY_MAX = 4_000_000
XIV_TIMEOUT = 3.0            # seconds, to connect and for the answer (the plugin answers on the game's next frame)

def xiv_target(spec):
    """'off' -> None; 'PORT', 'HOST:PORT' or 'http://HOST:PORT/' -> (host, port). Loopback only: the
    plugin listens on 127.0.0.1, and the helper must not become a relay to anywhere else."""
    if spec is None or spec.strip().lower() in ("", "off", "none", "no"):
        return None
    m = re.fullmatch(r'(?:http://)?(?:(127\.0\.0\.1|localhost):)?(\d{1,5})/?', spec.strip())
    if not m or not 0 < int(m[2]) < 65536:
        raise ValueError("--xiv wants off, PORT or 127.0.0.1:PORT, not %r" % spec)
    return "127.0.0.1", int(m[2])

def xiv_query(qs):
    """The query /tree understands, rebuilt from its known keys only: path (child indexes '0/3'), page, size."""
    from urllib.parse import parse_qs, urlencode
    q = parse_qs(qs or "", keep_blank_values=True)
    out = []
    for k, pat in (("path", r'[0-9/]{0,64}'), ("page", r'\d{1,4}'), ("size", r'\d{1,3}')):
        v = (q.get(k) or [None])[0]
        if v is not None and re.fullmatch(pat, v):
            out.append((k, v))
    return ("?" + urlencode(out, safe="/")) if out else ""

def xiv_down(why):
    return 503, "application/json", json.dumps({"ok": False, "xiv": "down", "error":
        "the Anim Menu plugin is not answering on %s:%d (%s): is FFXIV running with /anim panel on?" % (XIV[0], XIV[1], why)}).encode()

def xiv_call(method, path, body=None):
    """One request to the plugin -> (status, content type, body). Never raises."""
    import http.client
    conn = http.client.HTTPConnection(XIV[0], XIV[1], timeout=XIV_TIMEOUT)
    try:
        hdr = {"X-Panel": "1", "Content-Type": "text/plain; charset=utf-8"} if method == "POST" else {}
        conn.request(method, path, body=body, headers=hdr)
        r = conn.getresponse()
        data = r.read(XIV_REPLY_MAX + 1)
        if len(data) > XIV_REPLY_MAX:
            return 502, "application/json", json.dumps({"ok": False, "error": "the plugin's answer is too big"}).encode()
        return r.status, r.getheader("Content-Type") or "application/octet-stream", data
    except (OSError, http.client.HTTPException) as ex:
        return xiv_down(type(ex).__name__ if not str(ex) else str(ex))
    finally:
        conn.close()

# Fallback page (used when web/ was not deployed next to the script, e.g. a one-file install on
# Freyia). The real companion lives in web/ — see the README; deploy the whole wow-helper folder.
FALLBACK_PAGE = """<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1">
<title>WoW companion</title><style>body{margin:0;background:#14110d;color:#e8dcc0;font:14px -apple-system,system-ui,sans-serif;padding:12px}</style>
<h2>WoW companion</h2><p>Helper <span id=h>…</span> is running but the <code>web/</code> companion files
were not found next to the script. Deploy the whole <code>wow-helper/</code> folder (README).</p>
<pre id=s></pre><script>fetch('health').then(r=>r.json()).then(h=>{h&&(document.getElementById('h').textContent=h.helper+' · log '+(h.log||'none'));});
fetch('state.json').then(r=>r.json()).then(s=>{document.getElementById('s').textContent=JSON.stringify(s.ages||{},null,1);});</script>"""

# ---- icons: fileDataID -> name (icons.json next to this script, from the community listfile) -> fetched
# once from the public icon CDN, cached in icons/ next to the script. Only an icon name leaves this machine.
ICON_NAMES = None
ICON_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "icons")
PIXEL = bytes.fromhex("47494638396101000100800000000000ffffff21f90401000000002c00000000010001000002024401003b")
def icon_bytes(fid):
    global ICON_NAMES
    if ICON_NAMES is None:
        try: ICON_NAMES = json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "icons.json")))
        except Exception: ICON_NAMES = {}
    name = ICON_NAMES.get(str(fid))
    if not name or not re.fullmatch(r'[a-z0-9_\-]+', name): return None
    fp = os.path.join(ICON_DIR, name + ".jpg")
    if os.path.isfile(fp): return open(fp, 'rb').read()
    try:
        import urllib.request
        data = urllib.request.urlopen("https://wow.zamimg.com/images/wow/icons/medium/%s.jpg" % name, timeout=8).read()
        os.makedirs(ICON_DIR, exist_ok=True); open(fp, 'wb').write(data)
        return data
    except Exception:
        return None

class H(BaseHTTPRequestHandler):
    def send_body(self, status, ct, body):
        self.send_response(status); self.send_header('Content-Type', ct); self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)

    def xiv_unknown(self):
        self.send_body(404, 'application/json', json.dumps({"ok": False, "error": "not an Anim Menu route the helper passes on",
                                                            "get": sorted(XIV_GET), "post": sorted(XIV_POST)}).encode())

    def do_GET(self):
        p = self.path.split('?')[0]
        if p.startswith('/xiv/') and XIV is not None:
            if p not in XIV_GET: self.xiv_unknown(); return
            q = self.path.partition('?')[2]
            self.send_body(*xiv_call('GET', XIV_GET[p] + (xiv_query(q) if p == '/xiv/tree' else ''))); return
        m = re.fullmatch(r'/icon/(\d+)\.jpg', p)
        if m:
            data = icon_bytes(m.group(1))
            if data is None: self.send_error(404); return
            self.send_response(200); self.send_header('Content-Type', 'image/jpeg')
            self.send_header('Cache-Control', 'max-age=604800'); self.send_header('Content-Length', str(len(data)))
            self.end_headers(); self.wfile.write(data); return
        if p.startswith('/sys/') and sysctl is not None:
            body = self.sys_get(p)
            if body is None: self.send_error(404); return
            self.send_response(200); self.send_header('Content-Type', 'application/json'); self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body); return
        if p.startswith('/sct') and sct is not None:
            try: r = sct.get(self.path)
            except Exception as ex: r = json.dumps({"error": str(ex)}).encode(), 'application/json'
            if r is None: self.send_error(404); return
            body, ct = r
            self.send_response(200); self.send_header('Content-Type', ct); self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body); return
        m = re.fullmatch(r'/steam/cover/(\d+)\.jpg', p)
        if m and steam is not None:
            c = steam.cover(int(m.group(1)))
            if c is None: self.send_error(404); return
            data, ct = c
            self.send_response(200); self.send_header('Content-Type', ct)
            self.send_header('Cache-Control', 'max-age=86400'); self.send_header('Content-Length', str(len(data)))
            self.end_headers(); self.wfile.write(data); return
        if p == '/steam/games' and steam is not None:
            try: body, ct = json.dumps({"games": steam.games()}).encode(), 'application/json'
            except Exception as ex: body, ct = json.dumps({"games": [], "error": str(ex)}).encode(), 'application/json'
        elif p == '/sc/actions' and scactions is not None:
            try: body, ct = json.dumps(scactions.build()).encode(), 'application/json'
            except Exception as ex: body, ct = json.dumps({"error": str(ex)}).encode(), 'application/json'
        elif p == '/state.json':
            body, ct = json.dumps(snapshot()).encode(), 'application/json'
        elif p == '/health':
            body, ct = json.dumps(health()).encode(), 'application/json'
        elif p.startswith('/raw/') and p.endswith('.json'):
            body, ct = json.dumps(raw(p[5:-5])).encode(), 'application/json'
        elif p in ('/packs', '/packs/'):
            body, ct = json.dumps(packs_list()).encode(), 'application/json'
        elif p.startswith('/packs/'):
            data = pack_bytes(p[7:-5]) if p.endswith('.json') else None
            if data is None: self.send_error(404); return
            body, ct = data, 'application/json'
        elif p.startswith('/'):
            s = serve_static(p)
            if s:
                body, ct = s
            elif p in ('/', '/index.html'):
                body, ct = FALLBACK_PAGE.encode(), 'text/html; charset=utf-8'
            else:
                self.send_error(404); return
        else:
            self.send_error(404); return
        self.send_response(200)
        self.send_header('Content-Type', ct); self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)
    def sys_get(self, p):
        try:
            if p == '/sys/windows': d = sysctl.windows()
            elif p == '/sys/shortcuts': d = sysctl.shortcuts_json()
            elif p == '/sys/start': d = sysctl.start_items()
            elif p == '/sys/tray': d = sysctl.tray_items(fresh='fresh' in self.path)
            else: return None
        except Exception as ex:
            d = {"error": str(ex)}
        return json.dumps(d).encode()

    def do_POST(self):
        # Actions need a custom header: a web page on another site cannot send one without our consent.
        p = self.path.split('?')[0]
        if self.headers.get('X-Sys') != '1':
            self.send_error(403); return
        key = helper_key()
        if key and not hmac.compare_digest(self.headers.get('X-Helper-Key', '').encode(), key.encode()):
            self.send_error(401, 'Needs the helper key'); return
        if p.startswith('/xiv/') and XIV is not None:
            if p not in XIV_POST: self.xiv_unknown(); return
            try: n = int(self.headers.get('Content-Length') or 0)
            except ValueError: n = -1
            if n < 0 or n > XIV_BODY_MAX:
                self.close_connection = True      # the body is not read
                self.send_body(413 if n > 0 else 400, 'application/json', json.dumps(
                    {"ok": False, "error": "a command body is at most %d bytes" % XIV_BODY_MAX if n > 0 else "bad Content-Length"}).encode())
                return
            self.send_body(*xiv_call('POST', XIV_POST[p], self.rfile.read(n))); return
        if p == '/sys/input':
            if sysinput is None or not sysinput.INPUT.available():
                self.send_error(404); return
            try:
                n = int(self.headers.get('Content-Length') or 0)
                a = json.loads(self.rfile.read(min(n, 16384)) or b'{}')
                if a.get('release'): sysinput.INPUT.release_all()
                body = json.dumps({"ok": True, "used": sysinput.INPUT.batch(a.get('events', []))}).encode()
            except Exception as ex:
                body = json.dumps({"ok": False, "error": str(ex)}).encode()
            self.send_response(200); self.send_header('Content-Type', 'application/json')
            self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body); return
        if not ((p.startswith('/sys/') and sysctl is not None) or (p.startswith('/steam/') and steam is not None)
                or (p.startswith('/sct/') and sct is not None)):
            self.send_error(404); return
        try:
            n = int(self.headers.get('Content-Length') or 0)
            a = json.loads(self.rfile.read(min(n, 4096)) or b'{}')
            if p.startswith('/sct/'):
                d = sct.post(p, a)
                if d is None: self.send_error(404); return
                body = json.dumps(d).encode()
                self.send_response(200); self.send_header('Content-Type', 'application/json')
                self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body); return
            if p == '/steam/launch': ok = steam.launch(int(a['id']))
            elif p == '/steam/bigpicture': ok = steam.big_picture()
            elif p == '/sys/focus': ok = sysctl.focus(int(a['id']))
            elif p == '/sys/minimize': ok = sysctl.minimize(int(a['id']))
            elif p == '/sys/close': ok = sysctl.close(int(a['id']))
            elif p == '/sys/shortcut': ok = sysctl.shortcut(str(a['id']))
            elif p == '/sys/launch': ok = sysctl.launch(str(a['id']))
            elif p == '/sys/menukey': ok = sysctl.menukey(str(a['k']))
            elif p == '/sys/tray/open': ok = sysctl.tray_open(int(a['i']), str(a['name']), bool(a.get('right'))).get('ok', False)
            else: self.send_error(404); return
            body = json.dumps({"ok": bool(ok)}).encode()
        except Exception as ex:
            body = json.dumps({"ok": False, "error": str(ex)}).encode()
        self.send_response(200); self.send_header('Content-Type', 'application/json')
        self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)

    def log_message(self, *a): pass

if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('--wow', default=r'D:\Games\World of Warcraft')
    ap.add_argument('--port', type=int, default=8744)
    ap.add_argument('--bind', default='0.0.0.0')
    ap.add_argument('--log', default=None, help='append log here (default: wow_helper.log next to the script)')
    ap.add_argument('--xiv', default='127.0.0.1:18090', help='pass /xiv/... on to the Anim Menu plugin on this port (default 127.0.0.1:18090), or off')
    ap.add_argument('--packs', default=None, help='companion packs folder (default: companion-packs/packs next to the script, or in the repo)')
    a = ap.parse_args()
    try: XIV = xiv_target(a.xiv)
    except ValueError as ex: ap.error(str(ex))
    if a.packs:
        PACKS_DIRS.insert(0, os.path.abspath(a.packs))
    if a.log is None:
        a.log = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'wow_helper.log')
    try:
        sys.stdout = sys.stderr = open(a.log, 'a', buffering=1)
    except OSError:
        pass
    threading.Thread(target=follow, args=(a.wow,), daemon=True).start()
    print(HELPERV, 'serving on', a.bind, a.port, 'log in', a.wow,
          'web dir', WEB if os.path.isdir(WEB) else '(none — fallback page)',
          'packs', packs_dir() or '(none — the page uses its bundled copy)',
          'xiv', ('%s:%d' % XIV) if XIV else 'off', flush=True)
    ThreadingHTTPServer((a.bind, a.port), H).serve_forever()
