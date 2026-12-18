"""Star Citizen action list: the game's default binds (sc/sc_defaults.json, from the bindings sheet) with the
player's own changes from actionmaps.xml applied. Served as /sc/actions for the Star Citizen page.

A device that has an override in actionmaps.xml replaces that device's defaults for the action; an override whose
input is empty (e.g. "kb1_ ") means the bind was cleared. Keyboard and mouse count as one device here ("kb"),
the gamepad is "gp". Joystick binds and analog axes are left out (a touch button cannot do those)."""
import json, os, re
import xml.etree.ElementTree as ET

HERE = os.path.dirname(os.path.abspath(__file__))
DEFAULTS = os.path.join(HERE, "sc", "sc_defaults.json")
CANDIDATES = [
    os.environ.get("SC_ACTIONMAPS", ""),
    r"E:\Games\Roberts Space Industries\StarCitizen\LIVE\user\client\0\Profiles\default\actionmaps.xml",
    os.path.join(HERE, "sc", "actionmaps.xml"),
]
AXES = ("thumblx", "thumbly", "thumbrx", "thumbry", "maxis", "mouse_", "rotz", "slider", "hmd", "button", "hat")
TAB_OF = {  # sheet group -> tab
    "1. flight": "Flight", "1. flight.scm": "Flight", "1. flight.nav": "Flight", "2. flight.scm.gun": "Guns",
    "flight.scm.misl": "Missiles", "flight.scm.mng": "Mining", "flight.scm.slvg": "Salvage", "flight.scan": "Scan",
    "foot": "Foot", "foot + gun": "Foot", "foot + melee": "Foot", "foot + obj": "Foot", "foot + tractor": "Foot",
    "foot + med": "Foot", "eva": "EVA", "drive": "Drive", "turret": "Turret", "pit": "PIT", "interact": "PIT",
    "0. base": "PIT", "dead": "PIT", "camera": "Camera",
}
MAP_TAB = {  # actions the sheet did not group: by the game's own action map
    "player_emotes": "Emotes", "player_choice": "PIT", "spaceship_view": "Camera", "flycam": "Camera",
    "view_director_mode": "Camera", "vehicle_mobiglas": "PIT", "mapui": "PIT", "hacking": "More",
}
SECTION = {  # action map -> heading
    "spaceship_movement": "Movement", "spaceship_targeting": "Targeting", "spaceship_targeting_advanced": "Targeting",
    "spaceship_weapons": "Weapons", "spaceship_missiles": "Missiles", "spaceship_defensive": "Countermeasures",
    "spaceship_power": "Power", "vehicle_capacitor_assignment": "Power", "spaceship_general": "Ship", "seat_general": "Seat",
    "vehicle_general": "Vehicle", "spaceship_hud": "HUD", "spaceship_view": "View", "player": "Player",
    "zero_gravity_eva": "EVA", "turret_movement": "Turret", "turret_advanced": "Turret", "spaceship_mining": "Mining",
    "spaceship_salvage": "Salvage", "spaceship_scanning": "Scanning", "spaceship_docking": "Docking",
    "tractor_beam": "Tractor beam", "lights_controller": "Lights", "vehicle_driver": "Driving",
    "spaceship_radar": "Radar", "spaceship_target_hailing": "Targeting",
}

_cache = {"mtime": None, "path": None, "data": None}

def _find():
    for p in CANDIDATES:
        if p and os.path.isfile(p):
            return p
    return None

def _split(inp):
    m = re.match(r"^([a-z]{2})(\d+)_(.*)$", inp)
    return (m.group(1), m.group(3).strip()) if m else (None, "")

def _usable(tok):
    return bool(tok) and not any(a in tok for a in AXES)

def overrides(path):
    out = {}
    if not path:
        return out
    root = ET.parse(path).getroot()
    for am in root.iter("actionmap"):
        for a in am.findall("action"):
            for rb in a.findall("rebind"):
                dev, tok = _split(rb.get("input", ""))
                dev = {"kb": "kb", "mo": "kb", "gp": "gp"}.get(dev)
                if dev is None:
                    continue
                e = out.setdefault((am.get("name"), a.get("name")), {"kb": [], "gp": []})
                mode = rb.get("activationMode") or ""
                taps = int(rb.get("multiTap") or 1)
                if "double_tap" in mode:
                    taps = max(taps, 2)
                e[dev].append({"k": tok, "taps": taps, "mode": mode} if _usable(tok) else None)
    return out

def pretty(name):
    s = re.sub(r"^(v_|ci_|pc_)", "", name).replace("_", " ").strip()
    return s[:1].upper() + s[1:]

def build():
    path = _find()
    mt = os.path.getmtime(path) if path else None
    if _cache["data"] is not None and _cache["mtime"] == mt and _cache["path"] == path:
        return _cache["data"]
    base = json.load(open(DEFAULTS, encoding="utf-8"))
    ov = overrides(path)
    items = []
    for b in base:
        key = (b["map"], b["name"])
        o = ov.get(key)
        res = {}
        for dev in ("kb", "gp"):
            if o and o[dev]:
                res[dev] = [x for x in o[dev] if x]
            else:
                res[dev] = [{"k": t, "taps": 1, "mode": ""} for t in b[dev] if _usable(t)]
        tab = TAB_OF.get(b["our"]) or MAP_TAB.get(b["map"]) or "More"
        label = b["label"] if b["label"] and not b["label"].startswith(("@", "(UIL")) else pretty(b["name"])
        items.append({"id": b["map"] + "." + b["name"], "map": b["map"], "label": label, "tab": tab,
                      "section": SECTION.get(b["map"], pretty(b["map"])), "prio": b["prio"],
                      "kb": res["kb"], "gp": res["gp"], "changed": bool(o)})
    tabs = []
    for t in ("Flight", "Guns", "Missiles", "Mining", "Salvage", "Scan", "Foot", "EVA", "Drive", "Turret", "PIT", "Camera", "Emotes", "More"):
        n = sum(1 for i in items if i["tab"] == t and (i["kb"] or i["gp"]))
        tabs.append({"name": t, "bound": n, "total": sum(1 for i in items if i["tab"] == t)})
    data = {"source": path, "tabs": tabs, "items": items}
    _cache.update(mtime=mt, path=path, data=data)
    return data
