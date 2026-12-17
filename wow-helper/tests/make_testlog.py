#!/usr/bin/env python3
"""Build a synthetic WoW General.log carrying WCB1 documents shaped exactly like the
WowCompanion add-ons write them (from the Lua sources), for testing wow_helper.py offline.

  python tests/make_testlog.py [outdir]     # writes outdir/_forever_/Logs/General.log

The 'full' documents come as real part-documents (bags / actionbar hud / hudS / player+map)
so the helper's merge is exercised, and one hud document is fragmented across WCB1 parts
like Sink.lua cuts it (MAX_LINE 900)."""
import json, os, sys

seq = 0
lines = []

def emit(doc, split_at=None):
    """One document -> WCB1 log lines, fragmented like Sink.lua (parts i/n)."""
    global seq
    body = json.dumps(doc, ensure_ascii=False)
    parts = [body] if split_at is None else [body[:split_at], body[split_at:]]
    n = len(parts)
    for i, p in enumerate(parts, 1):
        seq += 1
        lines.append(f"12/17 10:00:{seq%60:02d}.000  [N][Lua] WCB1|{seq}|{i}/{n}|{p}")

L = lambda *a: list(a)

# ---- full: player + map (collectMap's shape, abbreviated) ----
emit({"type": "full", "v": "0.1.0", "reason": "login",
      "player": {"name": "Ada Wren", "level": 31, "class": "Mage", "hpMax": 4200,
                 "powerMax": 3600, "zone": "Elwynn Forest", "subzone": "Northshire Valley",
                 "realm": "Dragonmermaid", "money": 123456},
      "map": {"mapID": 141, "x": 0.4520, "y": 0.6180, "facing": 1.20, "zone": "Elwynn Forest",
              "subzone": "Northshire Valley", "viewRadius": 0.20, "superTracked": 6,
              "me": {"lvl": 31, "race": "Human", "cls": "MAGE", "g": "0123", "on": [6, 7], "done": [1, 2]},
              "quests": [{"questID": 6, "x": 0.4400, "y": 0.6200, "title": "The Beginning", "dist": 12},
                         {"questID": 7, "x": 0.5000, "y": 0.5500, "title": "Crop Problems", "dist": 120,
                          "done": True, "tx": 0.4520, "ty": 0.6100}],
              "pois": [{"id": 1, "name": "Northshire Lake", "x": 0.4700, "y": 0.6600, "atlas": "quest"}],
              "taxi": [{"name": "Northshire Landing", "x": 0.4550, "y": 0.5900}],
              "fly": [{"x": 0.4550, "y": 0.5900, "id": 331, "name": "Northshire Landing"}],
              "uwp": {"m": 141, "x": 0.5500, "y": 0.4500, "st": 1},
              "corpse": {"x": 0.4000, "y": 0.5000, "src": "ghost"},
              "rect": {"c": 0, "t": 1500, "b": 1000, "l": -10000, "r": -10500},
              "cont": 0, "wx": 1420.0, "wy": -10220.0, "onTaxi": 0, "indoors": False, "inst": False,
              "fac": "Alliance",
              "chk": {"ok": 1, "e": 1},
              "grpN": 2,
              "grp": [{"n": "Jane Light", "c": "MAGE", "col": "3fc7eb", "wx": 1400.0, "wy": -10200.0},
                      {"n": "Torq Ironfist", "c": "WARRIOR", "col": "c69b6d", "wx": 1430.0, "wy": -10260.0, "dead": True}],
              "availN": 2, "avail": [{"id": 80}, {"id": 81}],
              "vignettes": []},
      "equipped": [
          {"slot": 1, "name": "Head", "id": 1001, "quality": 1, "item": "Worn Cloth Helm", "ilvl": 10, "dur": 90},
          {"slot": 2, "name": "Neck"},
          {"slot": 6, "name": "Chest", "id": 1002, "quality": 2, "item": "Apprentice's Robe", "ilvl": 15, "dur": 70, "alert": 1},
          {"slot": 17, "name": "Main hand", "id": 1003, "quality": 3, "item": "Wand of the PR", "ilvl": 20, "dur": 100},
          {"slot": 16, "name": "Trinket"}]})

# ---- full: bags part ----
emit({"type": "full", "v": "0.1.0", "reason": "bags",
      "bags": {"free": 34, "total": 60,
               "bags": [{"bag": 0, "slots": 20, "free": 12, "name": "Bag"},
                        {"bag": 1, "slots": 20, "free": 12, "name": "Quiver"},
                        {"bag": 4, "slots": 20, "free": 10, "name": "Large Bag"}],
               "items": [
                   {"bag": 0, "slot": 0, "id": 79, "name": "Pepper", "count": 8, "quality": 0},
                   {"bag": 0, "slot": 1, "id": 4151, "name": "Kobold Scale", "count": 3, "quality": 0},
                   {"bag": 0, "slot": 2, "id": 1147, "name": "Linen Cloth", "count": 12, "quality": 1},
                   {"bag": 0, "slot": 3, "id": 3371, "name": "Heavy Leather", "count": 2, "quality": 2},
                   {"bag": 0, "slot": 4, "id": 2048, "name": "Rusted Sword", "quality": 3, "ilvl": 18, "locked": True},
                   {"bag": 1, "slot": 0, "id": 2589, "name": "Recipe: Linen Bandage", "quality": 1, "quest": True},
                   {"bag": 1, "slot": 1, "id": 3372, "name": "Medium Leather", "count": 1, "quality": 2, "bound": True},
                   {"bag": 4, "slot": 2, "id": 2589, "name": "Silver Ore", "count": 14, "quality": 0},
                   {"bag": 4, "slot": 5, "id": 817, "name": "Strange Ore", "count": 3, "quality": 1},
                   {"bag": 4, "slot": 7, "id": 1529, "name": "Elixir of Minor Mage", "count": 2, "quality": 3}]}})

# ---- full: actionbar hud part (big enough that we exercise the fragmented emit) ----
hud = {"type": "full", "v": "0.1.0", "reason": "bar", "actionbar": {"hud": {
    "ok": True, "page": 1, "pages": [True, True, False], "hidden": False,
    "cv": {"swapT": False},
    "L": {
        "n": [{"p": 1, "s": 0, "k": "spell", "id": 133, "n": "Fireball", "i": 197, "ct": 2000, "e": True, "c": 0},
              {"p": 2, "s": 0, "k": "spell", "id": 10285, "n": "Arcane Shock", "i": 247, "ct": -1, "e": True, "c": 1},
              {"p": 5, "s": 0, "k": "spell", "id": 118, "n": "Polyymorph: Sheep", "i": 447, "e": True, "c": 2},
              {"p": 6, "s": 0, "k": "fixed", "fx": "interact", "e": True, "c": 3},
              {"p": 7, "s": 0, "k": "item", "id": 1003, "n": "Wand of the PR", "ct": -1, "e": True, "c": 4}],
        "lt": [{"p": 1, "s": 0, "k": "spell", "id": 64, "n": "Frost Nova", "i": 58, "e": True, "c": 8},
               {"p": 2, "s": 0, "k": "spell", "id": 122, "n": "Frost Armor", "i": 136, "ct": 0, "e": True, "c": 9}],
        "rt": [{"p": 1, "s": 0, "k": "spell", "id": 81, "n": "Teleport: Ironforge", "i": 112, "e": True, "c": 16}],
        "fr": [{"p": 1, "s": 0, "k": "spell", "id": 42988, "n": "Arcane Brilliance", "i": 521, "ct": 0, "e": True, "c": 24}],
        "ho": [{"p": 1, "s": 0, "k": "spell", "id": 33395, "n": "Fade", "i": 550, "e": True, "c": 32}],
    },
    "ov": {"fr": "Party"}}}}
body = json.dumps(hud, ensure_ascii=False)
emit(hud, split_at=len(body) // 2)

# ---- full: hudS part (state; arrives AFTER the layout — must not erase hud) ----
emit({"type": "full", "v": "0.1.0", "actionbar": {"hudS": {
    "g": 500.0, "aa": True, "bu": 1,
    "gd": {"s": 499.5, "d": 1.5},
    "cs": {"s": 499.2, "e": 501.2, "k": "cast", "nm": "Fireball", "id": 133, "i": 197},
    "sw": {"s": 499.8, "k": 1, "d": 1.0},
    "fs": [{"i": 133, "u": 1, "m": 0, "r": 1, "chk": 0}],
    "L": {"n": [{"u": 1, "m": 0, "r": 1, "cd": 1, "st": 499.3, "du": 8, "ch": -1, "cnt": -1},
                {"u": 1, "m": 1, "r": 1, "cd": 0, "ch": -1, "cnt": -1},
                {"u": 0, "m": 0, "r": 0, "cd": 0, "ch": -1, "cnt": -1},
                {"u": 1, "m": 0, "r": 1, "cd": 0, "ch": 3, "cnt": 2},
                {"u": 1, "m": 0, "r": 1, "cd": 0, "ch": -1, "cnt": -1}],
          "lt": [{"u": 1, "m": 0, "r": 1, "cd": 1, "st": 499.9, "du": 20, "ch": -1, "cnt": -1},
                 {"u": 1, "m": 0, "r": 1, "cd": 0, "ch": -1, "cnt": -1}],
          "rt": [{"u": 1, "m": 1, "r": -1, "cd": 0, "ch": -1, "cnt": -1}],
          "fr": [{"u": 1, "m": 0, "r": 1, "cd": 0, "ch": -1, "cnt": -1}],
          "ho": [{"u": 1, "m": 0, "r": 1, "cd": 0, "ch": -1, "cnt": -1}]},
    "F": {"n6": {"e": 1, "i": 236}}}}})

# ---- pos ticks with the trail ring (Trail.lua's compact string) ----
emit({"type": "pos", "map": {"mapID": 141, "x": 0.4520, "y": 0.6180, "facing": 1.20, "indoors": False,
                             "tr": "10000,4510,6170,1200;10050,4512,6172,1200;10100,4514,6175,1210;10150,4516,6178,1210",
                             "fms": 1.2, "fmax": 3.4}})
emit({"type": "pos", "map": {"mapID": 141, "x": 0.4530, "y": 0.6190, "facing": 1.25, "indoors": False,
                             "tr": "10200,4520,6180,1220;10250,4522,6183,1220;10300,4524,6186,1230"}})

# ---- character parts (two documents: the merge must keep both) ----
emit({"type": "character", "v": "c", "c": {"who": {"name": "Ada Wren", "title": "Sergeant Ada Wren",
                                                   "lvl": 31, "cls": "Mage", "clsFile": "MAGE", "race": "Human",
                                                   "faction": "Alliance", "spec": "Fire"},
                                           "st": [{"h": "Stats", "r": [{"k": "STRENGTH", "v": "20"},
                                                                      {"k": "INTELLECT", "v": "180"},
                                                                      {"k": "SPIRIT", "v": "90"}]}]}})
emit({"type": "character", "v": "c", "c": {"cur": [{"n": "Gold", "v": "12"}], "win": True}})

# ---- auras / party / quests / chat / beat ----
emit({"type": "auras", "now": 500.0, "b": [{"n": "Arcane Brilliance", "exp": 800.0, "me": 1, "tip": ["Arcane Brilliance", "+25% intellect"]}],
      "d": [{"n": "Poison", "exp": 520.0, "me": 1, "tip": ["Poison"]}]})
emit({"type": "party", "p": {"m": [{"n": "Jane Light", "c": "MAGE", "lv": 30, "role": "DAMAGER", "pt": 1},
                                    {"n": "Torq Ironfist", "c": "WARRIOR", "lv": 31, "role": "TANK", "dead": True}]}})
emit({"type": "quests", "q": {"list": [{"title": "The Beginning", "lv": 5, "zone": "Elwynn Forest",
                                        "obj": [{"t": "Slay 6 Kobolds"}], "ready": False},
                                       {"title": "Crop Problems", "lv": 5, "zone": "Elwynn Forest", "done": True, "ready": True,
                                        "obj": [{"t": "Talk to Farmer"}]}], "focus": "The Beginning"}})
emit({"type": "chat", "chat": {"lines": [{"ch": "say", "hm": "Ada Wren", "text": "hello"},
                                          {"ch": "system", "text": "Jane Light joined."}], "can": 1}})
emit({"type": "beat", "v": "core2"})

outdir = sys.argv[1] if len(sys.argv) > 1 else "testdata"
p = os.path.join(outdir, "_forever_", "Logs")
os.makedirs(p, exist_ok=True)
with open(os.path.join(p, "General.log"), "w", encoding="utf-8") as fh:
    fh.write("\n".join(lines) + "\n")
print(f"wrote {len(lines)} lines to {os.path.join(p, 'General.log')}")
