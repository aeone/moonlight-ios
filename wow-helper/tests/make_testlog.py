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
      "equipped": {"ilvl": 17.5, "ammoNeeded": False, "slots": [
          {"slot": 1, "name": "Head", "id": 1001, "quality": 1, "item": "Worn Cloth Helm", "ilvl": 10, "dur": 90, "icon": 133136},
          {"slot": 2, "name": "Neck"},
          {"slot": 6, "name": "Chest", "id": 1002, "quality": 2, "item": "Apprentice's Robe", "ilvl": 15, "dur": 70, "alert": 1, "icon": 132643,
           "stats": [{"k": "ITEM_MOD_INTELLECT_SHORT", "n": "Intellect", "v": 7}, {"k": "RESISTANCE0_NAME", "n": "Armor", "v": 12}]},
          {"slot": 17, "name": "Main hand", "id": 1003, "quality": 3, "item": "Wand of the PR", "ilvl": 20, "dur": 100, "icon": 135144},
          {"slot": 16, "name": "Trinket"}]}})

# ---- full: bags part ----
emit({"type": "full", "v": "0.1.0", "reason": "bags",
      "bags": {"free": 34, "total": 60,
               "bags": [{"bag": 0, "slots": 20, "free": 12, "name": "Bag"},
                        {"bag": 1, "slots": 20, "free": 12, "name": "Quiver"},
                        {"bag": 4, "slots": 20, "free": 10, "name": "Large Bag"}],
               "items": [
                   {"bag": 0, "slot": 0, "id": 79, "name": "Pepper", "count": 8, "quality": 0, "icon": 133973, "itype": "Consumable", "isub": "Food"},
                   {"bag": 0, "slot": 1, "id": 4151, "name": "Kobold Scale", "count": 3, "quality": 0},
                   {"bag": 0, "slot": 2, "id": 1147, "name": "Linen Cloth", "count": 12, "quality": 1},
                   {"bag": 0, "slot": 3, "id": 3371, "name": "Heavy Leather", "count": 2, "quality": 2, "icon": 134344, "ilvl": 1},
                   {"bag": 0, "slot": 4, "id": 2048, "name": "Rusted Sword", "quality": 3, "ilvl": 18, "locked": True, "icon": 135274, "itype": "Weapon", "isub": "Swords"},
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
        "ho": [{"p": 1, "s": 0, "k": "spell", "id": 33395, "n": "Fade", "i": 550, "e": True, "c": 32},
               {"p": 2, "s": 0, "k": "macro", "id": 11, "n": "follow yoos", "i": 5852173, "e": True, "c": 33}],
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
          "ho": [{"u": 1, "m": 0, "r": 1, "cd": 0, "ch": -1, "cnt": -1},
                 {"u": 1, "m": 0, "r": 1, "cd": 0, "ch": -1, "cnt": -1}]},
    "F": {"n6": {"e": 1, "i": 236}}}}})

# ---- flat action slots (ActionBar.lua slotInfo shape; macros carry no name) ----
emit({"type": "full", "v": "0.1.0", "actionbar": {"combat": False, "page": 1, "slots": [
    {"slot": 1, "kind": "spell", "id": 133, "name": "Fireball", "icon": 135812, "key": "1", "usable": True, "range": 1, "cdStart": 0, "cdDur": 0, "charges": 0},
    {"slot": 2, "kind": "macro", "icon": 5976941, "key": "2", "usable": True, "range": 1},
    {"slot": 3, "kind": "macro", "icon": 132276, "key": "3", "usable": False},
    {"slot": 4, "kind": "item", "id": 159, "name": "Water", "icon": 132794, "key": "4", "usable": True}]}})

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
emit({"type": "auras", "now": 500.0, "b": [{"n": "Arcane Brilliance", "exp": 800.0, "me": True, "i": 135932, "dur": 1800, "tip": ["Spell ID: 1", "+25% intellect"]},
            {"n": "Might of Stormwind", "exp": 760.0, "me": False, "i": 135763, "dur": 3600, "s": 2, "tip": ["Spell ID: 2", "Increases hitpoints by 300."]}],
      "d": [{"n": "Poison", "exp": 520.0, "me": False, "i": 132273, "t": "Poison", "tip": ["Spell ID: 3", "Poisoned"]}]})
emit({"type": "party", "p": {"m": [{"n": "Ada Wren", "c": "MAGE", "lv": 31, "role": "NONE", "pt": "MANA", "u": "player"},
                                    {"n": "Jane Light", "c": "MAGE", "lv": 30, "role": "DAMAGER", "pt": "MANA", "u": "party1"},
                                    {"n": "Torq Ironfist", "c": "WARRIOR", "lv": 31, "role": "TANK", "pt": "RAGE", "dead": True, "u": "party2"},
                                    {"n": "Offie", "c": "PRIEST", "lv": 29, "role": "HEALER", "pt": "MANA", "off": True, "u": "party3"}], "grp": True}})
emit({"type": "quests", "q": {"qdbMaps": {"1429": "Elwynn Forest"}, "list": [
    {"id": 6, "title": "The Beginning", "lv": 5, "zone": "Elwynn Forest", "dist": 120, "done": False, "ready": False,
     "desc": "Kill the kobolds that plague the vineyard.\n\nBring me their candles.",
     "obj": [{"t": "0/6 Kobold Worker slain", "f": False, "have": 0, "need": 6, "k": "monster"}],
     "rw": {"xp": 250, "m": 400, "ch": [{"c": 1, "ic": 132954, "id": 7106, "n": "Zodiac Gloves", "q": 2}]},
     "qdb": {"turnin": [{"m": 1429, "n": "Marshal McBride", "x": 0.4, "y": 0.6}]}},
    {"id": 7, "title": "Crop Problems", "lv": 5, "zone": "Elwynn Forest", "done": True, "ready": True, "dist": 40,
     "desc": "The harvest is failing.", "obj": [{"t": "Talk to Farmer", "f": True, "have": 1, "need": 1, "k": "log"}],
     "rw": {"xp": 90, "it": [{"c": 3, "ic": 133973, "id": 79, "n": "Pepper", "q": 1}]}},
    {"id": 8, "title": "Wolves Across the Border", "lv": 6, "zone": "Westfall", "done": False, "ready": False,
     "obj": [{"t": "3/8 Wolf pelt", "f": False, "have": 3, "need": 8, "k": "item"}], "rw": {"xp": 300}}],
    "focus": "The Beginning"}})
chat = [
    {"ch": "say", "hm": "10:01", "who": "Ada Wren", "cls": "MAGE", "text": "hello"},
    {"ch": "system", "hm": "10:01", "text": "Jane Light joined the party.", "style": "plain"},
    {"ch": "channel", "hm": "10:02", "chan": "1. General - Elwynn Forest", "idx": 1, "who": "Sevros", "cls": "PALADIN", "text": "lf group for Deadmines"},
    {"ch": "channel", "hm": "10:02", "chan": "2. Trade - City", "idx": 2, "who": "Mara", "cls": "MAGE", "text": "Portals to Ironforge, free"},
    {"ch": "party", "hm": "10:03", "who": "Jane Light", "cls": "MAGE", "text": "ready when you are"},
    {"ch": "raid", "hm": "10:03", "who": "Torq Ironfist", "cls": "WARRIOR", "text": "pull in 10"},
    {"ch": "guild", "hm": "10:04", "who": "Brann", "cls": "WARRIOR", "text": "anyone for a run tonight?"},
    {"ch": "officer", "hm": "10:04", "who": "Brann", "cls": "WARRIOR", "text": "promote Ada?"},
    {"ch": "whisper", "hm": "10:05", "who": "Jane Light", "cls": "MAGE", "text": "psst, summon me?"},
    {"ch": "whisper", "hm": "10:05", "who": "Jane Light", "dir": "out", "text": "on my way"},
    {"ch": "yell", "hm": "10:06", "who": "Stormwind Crier", "text": "Hear ye!"},
    {"ch": "npc", "hm": "10:06", "who": "Marshal McBride", "text": "Welcome, recruit."},
    {"ch": "emote", "hm": "10:06", "who": "Jane Light", "style": "emote", "text": "waves."},
    {"ch": "loot", "hm": "10:07", "text": "You receive loot: [Linen Cloth]x2.", "style": "plain"},
    {"ch": "xp", "hm": "10:07", "text": "You gain 40 experience.", "style": "plain"},
    {"ch": "error", "hm": "10:07", "text": "Not enough mana.", "style": "plain"},
    {"ch": "other", "hm": "10:08", "text": "something unmapped"}]
for i, l in enumerate(chat, 1): l["i"] = i; l["t"] = 1000 + i
emit({"type": "chat", "chat": {"lines": chat, "can": {"chans": [{"i": 1, "n": "General"}, {"i": 2, "n": "Trade"}], "guild": True, "party": True, "raid": False}}})

# ---- social: one document per part, shaped like Social.lua's collectors ----
emit({"type": "social", "v": "so1", "k": "friends", "s": {
    "n": 3, "on": 1, "bnN": 2, "bnOn": 1, "req": 0,
    "list": [{"n": "Jane Light", "lvl": 30, "cls": "MAGE", "area": "Goldshire", "on": True, "note": "dungeon buddy"},
             {"n": "Oldfriend", "lvl": 60, "cls": "PRIEST", "area": "", "on": False, "dnd": True},
             {"n": "Afker", "lvl": 12, "cls": "ROGUE", "area": "Stormwind City", "on": True, "afk": True}],
    "bn": [{"tag": "Mara#1234", "char": "Mara", "realm": "Dragonmermaid", "lvl": 45, "cls": "MAGE", "area": "Ironforge",
            "on": True, "fav": True, "game": "WoW"},
           {"tag": "Quiet#9999", "on": False, "last": 1700000000, "note": "back soon"}]}})
emit({"type": "social", "v": "so1", "k": "guild", "s": {
    "inGuild": True, "name": "The Test Guild", "rank": "Member", "motd": "Raid Friday!", "n": 3, "on": 2,
    "list": [{"n": "Brann", "rank": "Guild Master", "ri": 0, "lvl": 60, "cls": "WARRIOR", "zone": "Ironforge", "note": "boss", "on": True},
             {"n": "Ada Wren", "rank": "Member", "ri": 4, "lvl": 31, "cls": "MAGE", "zone": "Elwynn Forest", "on": True, "st": 1},
             {"n": "Sleeper", "rank": "Initiate", "ri": 5, "lvl": 20, "cls": "HUNTER", "zone": "Darkshore", "on": False, "ago": 52}]}})
emit({"type": "social", "v": "so1", "k": "group", "s": {
    "kind": "party", "n": 2, "lead": "Ada Wren", "list": [
        {"n": "Ada Wren", "lvl": 31, "cls": "MAGE", "on": True, "rank": 2, "me": True},
        {"n": "Jane Light", "lvl": 30, "cls": "MAGE", "on": True, "role": "DAMAGER", "zone": "Elwynn Forest", "rc": "ready"}]}})
emit({"type": "beat", "v": "core2"})

outdir = sys.argv[1] if len(sys.argv) > 1 else "testdata"
p = os.path.join(outdir, "_forever_", "Logs")
os.makedirs(p, exist_ok=True)
with open(os.path.join(p, "General.log"), "w", encoding="utf-8") as fh:
    fh.write("\n".join(lines) + "\n")
print(f"wrote {len(lines)} lines to {os.path.join(p, 'General.log')}")
