#!/usr/bin/env python3
"""Simulate a live game session against the test log: appends position ticks (with trail
samples) and in-fight beats, walking in a slow circle. For testing wow_helper.py live behaviour."""
import json, math, os, random, sys, time

p = sys.argv[1]
port_dir = os.path.join(p, "_forever_", "Logs", "General.log")
seq = 5000
x, y, f = 0.453, 0.619, 1.25
tr = []
t0 = time.time()
while True:
    f += random.uniform(-0.3, 0.3)
    x += 0.002 * math.sin(f)
    y -= 0.002 * math.cos(f)
    tr.append("%d,%d,%d,%d" % (int(time.time() % 20 * 1000), x * 10000, y * 10000, f * 1000))
    tr = tr[-8:]
    seq += 1
    doc = json.dumps({"type": "pos", "map": {"mapID": 141, "x": round(x, 4), "y": round(y, 4),
                                             "facing": round(f, 3), "indoors": False,
                                             "tr": ";".join(tr), "fms": 1.1, "fmax": 3.4}})
    with open(port_dir, "a", encoding="utf-8") as fh:
        fh.write(f"12/17 10:59:{seq%60:02d}.000  [N][Lua] WCB1|{seq}|1/1|{doc}\n")
    if seq % 8 == 0:
        seq += 1
        fh_line = json.dumps({"type": "beat", "v": "core2"})
        with open(port_dir, "a", encoding="utf-8") as fh:
            fh.write(f"12/17 10:59:{seq%60:02d}.000  [N][Lua] WCB1|{seq}|1/1|{fh_line}\n")
    # hudS with a FORWARD game clock (GetTime-like seconds): keeps cast/GCD/cooldown sweeps live
    g = 500.0 + (time.time() - t0)
    hudS = {"type": "full", "v": "0.1.0", "actionbar": {"hudS": {
        "g": round(g, 1), "aa": True, "bu": 1,
        "gd": {"s": round(g - 0.4, 1), "d": 1.5},
        "cs": {"s": round(g - 1.0, 1), "e": round(g + 1.4, 1), "k": "cast", "nm": "Fireball", "id": 133, "i": 197},
        "L": {"n": [{"u": 1, "m": 0, "r": 1, "cd": 1, "st": round(g - 3, 1), "du": 8, "ch": -1, "cnt": -1},
                    {"u": 1, "m": 0, "r": 1, "cd": 0, "ch": -1, "cnt": -1},
                    {"u": 0, "m": 0, "r": 0, "cd": 0, "ch": -1, "cnt": -1},
                    {"u": 1, "m": 0, "r": 1, "cd": 0, "ch": 3, "cnt": 2},
                    {"u": 1, "m": 0, "r": 1, "cd": 0, "ch": -1, "cnt": -1}],
              "lt": [{"u": 1, "m": 0, "r": 1, "cd": 1, "st": round(g - 6, 1), "du": 20, "ch": -1, "cnt": -1},
                     {"u": 1, "m": 0, "r": 1, "cd": 0, "ch": -1, "cnt": -1}],
              "rt": [{"u": 1, "m": 1, "r": -1, "cd": 0, "ch": -1, "cnt": -1}],
              "fr": [{"u": 1, "m": 0, "r": 1, "cd": 0, "ch": -1, "cnt": -1}],
              "ho": [{"u": 1, "m": 0, "r": 1, "cd": 0, "ch": -1, "cnt": -1}]}}}}
    seq += 1
    with open(port_dir, "a", encoding="utf-8") as fh:
        fh.write(f"12/17 10:59:{seq%60:02d}.000  [N][Lua] WCB1|{seq}|1/1|{json.dumps(hudS)}\n")
    time.sleep(2)
