#!/usr/bin/env python3
"""WoW Forever companion helper (read-only).

Follows WoW's Logs/General.log, reassembles the WCB1 documents DS Forever's add-ons write there,
keeps the latest of each type, and serves a small web page (and /state.json) for the Moonlight
fork's Instruments mode. Writes nothing to the game folder. Needs only Python 3.8+.

  python wow_helper.py [--wow "D:\\Games\\World of Warcraft"] [--port 8744]
"""
import argparse, json, os, re, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LINE = re.compile(rb'WCB1\|(\d+)\|(\d+)/(\d+)\|(.*)$')
STATE = {}          # type -> {"doc": parsed, "at": time}
PARTS = {}          # first-seq -> {part: (n, bytes)}
LOCK = threading.Lock()
LOGINFO = {"path": None}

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
                STATE[t] = {"doc": doc, "at": time.time()}
    if len(PARTS) > 400:           # drop the oldest unfinished documents
        for k in sorted(PARTS)[:200]:
            del PARTS[k]

KEEP = {"pos", "auras", "party", "quests", "aggro", "bye"}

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
                with LOCK: STATE.clear()
            f.seek(pos)
            chunk = f.read(4_000_000)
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
        time.sleep(0.4)

def snapshot():
    with LOCK:
        g = lambda t: STATE.get(t, {}).get("doc")
        age = lambda t: round(time.time() - STATE[t]["at"], 1) if t in STATE else None
        pos, au, pa, qu = g("pos"), g("auras"), g("party"), g("quests")
        out = {"log": LOGINFO["path"], "loggedOut": "bye" in STATE and
               STATE["bye"]["at"] >= max([STATE[k]["at"] for k in STATE if k != "bye"] or [0])}
        if pos: out["map"] = pos.get("map"); out["posAge"] = age("pos")
        if au:
            now = au.get("now", 0)
            f = lambda lst: [{"n": a.get("n"), "left": (round(a["exp"] - now) if a.get("exp") else None),
                              "me": a.get("me"), "tip": (a.get("tip") or [])[1:]} for a in lst or []]
            out["buffs"], out["debuffs"] = f(au.get("b")), f(au.get("d"))
            out["aurasAge"] = age("auras")
        if pa:
            p = pa.get("p", {})
            out["party"] = [{k: m.get(k) for k in ("n", "c", "lv", "role", "dead", "off", "pt")} for m in p.get("m", [])]
        if qu:
            q = qu.get("q", {})
            out["quests"] = [{"title": x.get("title"), "lv": x.get("lv"), "zone": x.get("zone"),
                              "done": x.get("done"), "ready": x.get("ready"), "failed": x.get("failed"),
                              "obj": [o.get("t") for o in x.get("obj", [])]} for x in q.get("list", [])]
            out["questFocus"] = q.get("focus")
        return out

PAGE = """<!doctype html><meta charset=utf-8><meta name=viewport content="width=device-width,initial-scale=1">
<title>WoW companion</title><style>
body{margin:0;background:#14110d;color:#e8dcc0;font:15px -apple-system,system-ui,sans-serif}
h2{margin:10px 12px 4px;font-size:13px;color:#d4a94a;text-transform:uppercase;letter-spacing:.08em}
#top{padding:10px 12px;border-bottom:1px solid #3a3022;font-size:17px;color:#f2c75c}
.row{padding:3px 12px;display:flex;justify-content:space-between;gap:8px}.dim{color:#9a8e74}.bad{color:#e06b5a}.ok{color:#8fcf7a}
.q{padding:4px 12px}.q b{font-weight:600}.o{margin-left:12px;color:#bdb193;font-size:14px}
.cols{display:flex;flex-wrap:wrap}.cols>div{flex:1 1 260px;min-width:0}
</style><div id=top>connecting…</div><div class=cols><div id=a></div><div id=b></div></div>
<script>
const C={DRUID:'#ff7c0a',PRIEST:'#fff',WARRIOR:'#c69b6d',MAGE:'#3fc7eb',ROGUE:'#fff468',HUNTER:'#aad372',PALADIN:'#f48cba',SHAMAN:'#0070dd',WARLOCK:'#8788ee'};
const t=s=>s==null?'':s<0?'0s':s>=3600?Math.round(s/3600)+'h':s>=60?Math.round(s/60)+'m':s+'s';
const e=s=>String(s??'').replace(/[&<>]/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;'}[c]));
async function tick(){try{const s=await (await fetch('state.json')).json();const m=s.map||{};
document.getElementById('top').innerHTML=s.loggedOut?'Logged out':e(m.zone||'—')+(m.subzone?' · '+e(m.subzone):'')+(m.x!=null?` <span class=dim>${(m.x*100).toFixed(1)}, ${(m.y*100).toFixed(1)}</span>`:'');
let a='';
a+='<h2>Buffs</h2>'+((s.buffs||[]).map(x=>`<div class=row><span>${e(x.n)}</span><span class=dim>${t(x.left==null?null:x.left-Math.round(s.aurasAge||0))}</span></div>`).join('')||'<div class="row dim">none</div>');
a+='<h2>Debuffs</h2>'+((s.debuffs||[]).map(x=>`<div class="row bad"><span>${e(x.n)}</span><span>${t(x.left)}</span></div>`).join('')||'<div class="row dim">none</div>');
a+='<h2>Party</h2>'+((s.party||[]).map(x=>`<div class=row><span style="color:${C[x.c]||'#fff'}">${e(x.n)}${x.off?' <span class=dim>(offline)</span>':''}${x.dead?' <span class=bad>dead</span>':''}</span><span class=dim>${e(x.role||'')} ${x.lv||''}</span></div>`).join('')||'<div class="row dim">solo</div>');
let b='<h2>Quests</h2>'+((s.quests||[]).map(q=>`<div class=q><b class="${q.ready||q.done?'ok':q.failed?'bad':''}">${e(q.title)}</b> <span class=dim>${q.lv||''}</span>${(q.obj||[]).map(o=>`<div class=o>${e(o)}</div>`).join('')}</div>`).join('')||'<div class="row dim">none</div>');
document.getElementById('a').innerHTML=a;document.getElementById('b').innerHTML=b;}
catch(x){document.getElementById('top').textContent='helper not reachable'}}
tick();setInterval(tick,1000);
</script>"""

class H(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.split('?')[0] == '/state.json':
            body, ct = json.dumps(snapshot()).encode(), 'application/json'
        elif self.path.split('?')[0] in ('/', '/index.html'):
            body, ct = PAGE.encode(), 'text/html; charset=utf-8'
        else:
            self.send_error(404); return
        self.send_response(200)
        self.send_header('Content-Type', ct); self.send_header('Cache-Control', 'no-store')
        self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)
    def log_message(self, *a): pass

if __name__ == '__main__':
    ap = argparse.ArgumentParser()
    ap.add_argument('--wow', default=r'D:\Games\World of Warcraft')
    ap.add_argument('--port', type=int, default=8744)
    ap.add_argument('--bind', default='0.0.0.0')
    a = ap.parse_args()
    threading.Thread(target=follow, args=(a.wow,), daemon=True).start()
    print('serving on', a.bind, a.port, 'log in', a.wow, flush=True)
    ThreadingHTTPServer((a.bind, a.port), H).serve_forever()
