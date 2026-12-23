"""Mouse and a held key for the Star Citizen page's trackpad layers (POST /sys/input).

The page sends a batch of events, at most one request per animation frame:
  {"events": [{"t": "move", "dx": 4, "dy": -2}, {"t": "btn", "b": 1, "down": true},
              {"t": "scroll", "dy": -120}, {"t": "key", "vk": 70, "down": true}, {"t": "keep"}]}
Buttons are 1 left, 2 middle, 3 right (Moonlight's numbers). Scroll is in wheel units (120 = one notch).
Only the keys in KEYS can be pressed: F, held while the Interact layer is up.

Nothing may stay held: a key or button down for HOLD_S without a refresh ("keep", or the same
key/button down again) is released by a watchdog thread, and release_all() lets go of everything.
On Windows the events go out through SendInput (relative mouse moves); elsewhere there is no
backend unless a test sets one, and available() is False."""
import sys, threading, time

HOLD_S = 30.0          # longest a key or button stays down without a refresh
KEYS = {0x46}          # F
MAX_EVENTS = 64
MAX_MOVE = 4000
MAX_SCROLL = 1200


class WinBackend:
    """SendInput on the interactive desktop."""
    def __init__(self):
        import ctypes, ctypes.wintypes as W
        self.c, self.u = ctypes, ctypes.windll.user32

        class MOUSEINPUT(ctypes.Structure):
            _fields_ = [("dx", W.LONG), ("dy", W.LONG), ("mouseData", W.DWORD), ("dwFlags", W.DWORD),
                        ("time", W.DWORD), ("dwExtraInfo", ctypes.c_size_t)]

        class KEYBDINPUT(ctypes.Structure):
            _fields_ = [("wVk", W.WORD), ("wScan", W.WORD), ("dwFlags", W.DWORD), ("time", W.DWORD),
                        ("dwExtraInfo", ctypes.c_size_t)]

        class HARDWAREINPUT(ctypes.Structure):
            _fields_ = [("uMsg", W.DWORD), ("wParamL", W.WORD), ("wParamH", W.WORD)]

        class U(ctypes.Union):
            _fields_ = [("mi", MOUSEINPUT), ("ki", KEYBDINPUT), ("hi", HARDWAREINPUT)]

        class INPUT(ctypes.Structure):
            _fields_ = [("type", W.DWORD), ("u", U)]

        self.INPUT, self.MOUSEINPUT, self.KEYBDINPUT = INPUT, MOUSEINPUT, KEYBDINPUT
        self.u.SendInput.argtypes = [W.UINT, ctypes.POINTER(INPUT), ctypes.c_int]
        self.u.MapVirtualKeyW.argtypes = [W.UINT, W.UINT]

    def _send(self, inp):
        self.u.SendInput(1, self.c.byref(inp), self.c.sizeof(self.INPUT))

    def _mouse(self, flags, dx=0, dy=0, data=0):
        i = self.INPUT(type=0)
        i.u.mi = self.MOUSEINPUT(dx, dy, data & 0xFFFFFFFF, flags, 0, 0)
        self._send(i)

    def move(self, dx, dy):
        self._mouse(0x0001, dx, dy)                              # MOUSEEVENTF_MOVE, relative

    def button(self, b, down):
        flags = {1: (0x0002, 0x0004), 2: (0x0020, 0x0040), 3: (0x0008, 0x0010)}[b]
        self._mouse(flags[0] if down else flags[1])

    def scroll(self, dy):
        self._mouse(0x0800, data=dy)                              # MOUSEEVENTF_WHEEL

    def key(self, vk, down):
        i = self.INPUT(type=1)
        scan = self.u.MapVirtualKeyW(vk, 0)                       # games read scan codes
        i.u.ki = self.KEYBDINPUT(vk, scan, 0x0008 | (0 if down else 0x0002), 0, 0)   # SCANCODE, KEYUP
        self._send(i)


class Input:
    def __init__(self, backend=None, clock=time.monotonic, hold_s=HOLD_S):
        self.b, self.clock, self.hold_s = backend, clock, hold_s
        self.lock = threading.Lock()
        self.held = {}        # ("key", vk) or ("btn", b) -> last refresh

    def available(self):
        return self.b is not None

    def batch(self, events):
        """Apply a list of events in order. Returns how many were used; bad ones are skipped."""
        if not isinstance(events, list):
            return 0
        used = 0
        with self.lock:
            for e in events[:MAX_EVENTS]:
                if isinstance(e, dict) and self._one(e):
                    used += 1
        return used

    def _one(self, e):
        t, now = e.get("t"), self.clock()
        try:
            if t == "move":
                dx, dy = int(e.get("dx", 0)), int(e.get("dy", 0))
                dx, dy = max(-MAX_MOVE, min(MAX_MOVE, dx)), max(-MAX_MOVE, min(MAX_MOVE, dy))
                if dx or dy:
                    self.b.move(dx, dy)
                return True
            if t == "scroll":
                dy = max(-MAX_SCROLL, min(MAX_SCROLL, int(e.get("dy", 0))))
                if dy:
                    self.b.scroll(dy)
                return True
            if t in ("btn", "key"):
                code = int(e.get("b" if t == "btn" else "vk", 0))
                if (t == "btn" and code not in (1, 2, 3)) or (t == "key" and code not in KEYS):
                    return False
                down, k = bool(e.get("down")), (t, code)
                if down:
                    if k not in self.held:
                        (self.b.button if t == "btn" else self.b.key)(code, True)
                    self.held[k] = now            # a second down only refreshes: no repeat
                else:
                    if k in self.held:
                        del self.held[k]
                        (self.b.button if t == "btn" else self.b.key)(code, False)
                return True
            if t == "keep":
                for k in self.held:
                    self.held[k] = now
                return True
        except (TypeError, ValueError):
            return False
        return False

    def release_stale(self):
        """Let go of anything held longer than hold_s without a refresh. Returns what it released."""
        out = []
        with self.lock:
            now = self.clock()
            for k, at in list(self.held.items()):
                if now - at >= self.hold_s:
                    del self.held[k]
                    (self.b.button if k[0] == "btn" else self.b.key)(k[1], False)
                    out.append(k)
        return out

    def release_all(self):
        with self.lock:
            for k in list(self.held):
                del self.held[k]
                (self.b.button if k[0] == "btn" else self.b.key)(k[1], False)

    def held_now(self):
        with self.lock:
            return sorted(self.held)

    def watch(self, every=1.0):
        def run():
            while True:
                time.sleep(every)
                try:
                    self.release_stale()
                except Exception:
                    pass
        threading.Thread(target=run, daemon=True).start()


def _backend():
    if sys.platform != "win32":
        return None
    try:
        return WinBackend()
    except Exception:
        return None


INPUT = Input(_backend())
if INPUT.available():
    INPUT.watch()
