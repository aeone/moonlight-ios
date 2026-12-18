"""Windows desktop controls for the companion's System tab: running windows, shortcuts, Start menu, tray icons.

Runs in the helper, which lives in the interactive user session, so it can see and drive the desktop.
Only things the helper itself lists can be acted on (windows by handle, Start items by a hash of their path,
tray icons by position and name, shortcuts and menu keys from fixed tables): the page cannot ask for an arbitrary program."""
import ctypes, ctypes.wintypes as W, hashlib, json, os, subprocess, threading, time

u = ctypes.windll.user32
k32 = ctypes.windll.kernel32
dwm = ctypes.windll.dwmapi
try: u.SetProcessDPIAware()          # tray rectangles and cursor positions are in physical pixels
except Exception: pass
u.GetWindowTextW.argtypes = [W.HWND, W.LPWSTR, ctypes.c_int]
u.GetClassNameW.argtypes = [W.HWND, W.LPWSTR, ctypes.c_int]
u.GetWindowLongW.argtypes = [W.HWND, ctypes.c_int]
u.GetWindow.argtypes = [W.HWND, W.UINT]
u.IsWindowVisible.argtypes = [W.HWND]
u.IsIconic.argtypes = [W.HWND]
u.ShowWindow.argtypes = [W.HWND, ctypes.c_int]
u.SetForegroundWindow.argtypes = [W.HWND]
u.PostMessageW.argtypes = [W.HWND, W.UINT, W.WPARAM, W.LPARAM]
u.GetWindowThreadProcessId.argtypes = [W.HWND, ctypes.POINTER(W.DWORD)]
k32.OpenProcess.restype = W.HANDLE
k32.QueryFullProcessImageNameW.argtypes = [W.HANDLE, W.DWORD, W.LPWSTR, ctypes.POINTER(W.DWORD)]

HERE = os.path.dirname(os.path.abspath(__file__))
NOWIN = 0x08000000      # CREATE_NO_WINDOW

# ---- windows ----
def _exe(h):
    pid = W.DWORD(0)
    u.GetWindowThreadProcessId(h, ctypes.byref(pid))
    ph = k32.OpenProcess(0x1000, False, pid.value)
    if not ph: return ""
    try:
        buf = ctypes.create_unicode_buffer(520); n = W.DWORD(520)
        if k32.QueryFullProcessImageNameW(ph, 0, buf, ctypes.byref(n)):
            return os.path.splitext(os.path.basename(buf.value))[0]
    finally:
        k32.CloseHandle(ph)
    return ""

def windows():
    out = []
    fg = u.GetForegroundWindow()
    def cb(h, _):
        if not u.IsWindowVisible(h): return True
        if u.GetWindow(h, 4): return True                                   # owned popups
        ex = u.GetWindowLongW(h, -20)
        if (ex & 0x80) and not (ex & 0x40000): return True                  # tool windows
        cloaked = ctypes.c_int(0)
        dwm.DwmGetWindowAttribute(h, 14, ctypes.byref(cloaked), 4)
        if cloaked.value: return True                                       # other virtual desktops, UWP shells
        buf = ctypes.create_unicode_buffer(256)
        u.GetWindowTextW(h, buf, 256)
        t = buf.value.strip()
        if not t or t == "Program Manager": return True
        out.append({"id": int(h), "title": t, "exe": _exe(h), "fg": h == fg, "min": bool(u.IsIconic(h))})
        return True
    u.EnumWindows(ctypes.WINFUNCTYPE(W.BOOL, W.HWND, W.LPARAM)(cb), 0)
    return out

def _alive(h):
    return any(w["id"] == h for w in windows())

def focus(h):
    if not _alive(h): return False
    if u.IsIconic(h): u.ShowWindow(h, 9)
    u.keybd_event(0x12, 0, 0, 0); u.keybd_event(0x12, 0, 2, 0)    # an Alt tap lets us take the foreground
    u.BringWindowToTop(h); u.SetForegroundWindow(h)
    return True

def minimize(h):
    if not _alive(h): return False
    u.ShowWindow(h, 6); return True

def close(h):
    if not _alive(h): return False
    u.PostMessageW(h, 0x0010, 0, 0); return True                    # WM_CLOSE, as the X button does

# ---- keys ----
VK = {"ctrl": 0x11, "shift": 0x10, "alt": 0x12, "win": 0x5B, "tab": 9, "esc": 0x1B, "enter": 13, "space": 32, "del": 0x2E,
      "left": 0x25, "up": 0x26, "right": 0x27, "down": 0x28, "f4": 0x73, "f5": 0x74, "f11": 0x7A, "prtsc": 0x2C,
      "home": 0x24, "end": 0x23, "pgup": 0x21, "pgdn": 0x22}
for c in "abcdefghijklmnopqrstuvwxyz": VK[c] = ord(c.upper())
for c in "0123456789": VK[c] = ord(c)
EXT = {0x5B, 0x25, 0x26, 0x27, 0x28, 0x2E, 0x24, 0x23, 0x21, 0x22}

def press(keys):
    codes = [VK[x] for x in keys]
    for c in codes: u.keybd_event(c, 0, 1 if c in EXT else 0, 0)
    for c in reversed(codes): u.keybd_event(c, 0, (1 if c in EXT else 0) | 2, 0)

SHORTCUTS = [
    ("Desktop", [("desk", "Show desktop", "win+d"), ("task", "Task view", "win+tab"), ("alttab", "Alt+Tab", "alt+tab"),
                 ("start", "Start menu", "win"), ("search", "Search", "win+s"), ("run", "Run…", "win+r"),
                 ("vdn", "New virtual desktop", "win+ctrl+d"), ("vleft", "Desktop ◀", "win+ctrl+left"), ("vright", "Desktop ▶", "win+ctrl+right")]),
    ("Windows", [("snl", "Snap left", "win+left"), ("snr", "Snap right", "win+right"), ("max", "Maximise", "win+up"),
                 ("min", "Minimise / restore", "win+down"), ("alt4", "Close (Alt+F4)", "alt+f4"), ("full", "Fullscreen (F11)", "f11")]),
    ("Tools", [("tm", "Task Manager", "ctrl+shift+esc"), ("exp", "File Explorer", "win+e"), ("snip", "Screenshot tool", "win+shift+s"),
               ("clip", "Clipboard history", "win+v"), ("notif", "Notifications", "win+n"), ("qs", "Quick settings", "win+a"),
               ("set", "Settings", "win+i"), ("proj", "Display / project", "win+p"), ("emoji", "Emoji", "win+.")]),
]
SC = {i: ks for _g, rows in SHORTCUTS for i, _l, ks in rows}
VK["."] = 0xBE

def shortcut(sid):
    ks = SC.get(sid)
    if not ks: return False
    press(ks.split("+")); return True

MENUKEYS = {"up", "down", "left", "right", "enter", "esc", "tab", "space"}
def menukey(name):
    if name not in MENUKEYS: return False
    press([name]); return True

def shortcuts_json():
    return [{"group": g, "items": [{"id": i, "label": l, "keys": ks} for i, l, ks in rows]} for g, rows in SHORTCUTS]

# ---- Start menu ----
_start = {"t": 0, "items": [], "map": {}}
def start_items():
    if time.time() - _start["t"] < 60 and _start["items"]: return _start["items"]
    roots = [os.path.join(os.environ.get("ProgramData", r"C:\ProgramData"), r"Microsoft\Windows\Start Menu\Programs"),
             os.path.join(os.environ.get("APPDATA", ""), r"Microsoft\Windows\Start Menu\Programs")]
    seen, items, mp = set(), [], {}
    for r in roots:
        for dp, _dn, fn in os.walk(r):
            for f in fn:
                if not f.lower().endswith(".lnk"): continue
                nm = f[:-4]
                if "uninstall" in nm.lower(): continue
                full = os.path.join(dp, f)
                folder = os.path.relpath(dp, r)
                key = nm.lower()
                if key in seen: continue
                seen.add(key)
                i = hashlib.sha1(full.encode("utf-8", "ignore")).hexdigest()[:10]
                items.append({"id": i, "name": nm, "folder": "" if folder == "." else folder})
                mp[i] = full
    items.sort(key=lambda x: x["name"].lower())
    _start.update(t=time.time(), items=items, map=mp)
    return items

def launch(i):
    start_items()
    p = _start["map"].get(i)
    if not p: return False
    os.startfile(p); return True

# ---- tray (through UI Automation in tray.ps1) ----
_tray = {"t": 0, "items": []}
_lock = threading.Lock()
def _ps(args, timeout=20):
    r = subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", os.path.join(HERE, "tray.ps1")] + args,
                       capture_output=True, timeout=timeout, creationflags=NOWIN)
    return r.stdout.decode("utf-8", "replace").strip()

def tray_items(fresh=False):
    with _lock:
        if not fresh and time.time() - _tray["t"] < 8 and _tray["items"]: return _tray["items"]
        try: items = json.loads(_ps(["-Action", "list"]) or "[]")
        except Exception: items = []
        _tray.update(t=time.time(), items=items)
        return items

def tray_open(i, name, right):
    items = tray_items()
    if i < 0 or i >= len(items) or items[i]["name"] != name: return {"ok": False, "err": "tray changed"}
    args = ["-Action", "open", "-Index", str(i), "-Name", name[:20]]
    if right: args.append("-Right")
    try: return json.loads(_ps(args) or "{}")
    except Exception: return {"ok": False}
