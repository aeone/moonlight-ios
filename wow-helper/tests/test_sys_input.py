"""POST /sys/input: the trackpad layers' mouse and held F. Runs on Linux with a recording backend
in place of SendInput.

- It needs X-Sys and the helper key, like the other actions.
- A batch is applied in order; bad events are skipped; only F can be pressed.
- A key or button held without a refresh is released after the hold limit, and a repeated down
  refreshes instead of pressing again.
"""
import importlib, json, os, sys, tempfile, threading, types, unittest, urllib.request, urllib.error
from http.server import ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))

import sysinput  # noqa: E402


class Rec:
    def __init__(self): self.calls = []
    def move(self, dx, dy): self.calls.append(('move', dx, dy))
    def button(self, b, down): self.calls.append(('btn', b, down))
    def scroll(self, dy): self.calls.append(('scroll', dy))
    def key(self, vk, down): self.calls.append(('key', vk, down))


class Clock:
    def __init__(self): self.t = 100.0
    def __call__(self): return self.t


class InputLogic(unittest.TestCase):
    def setUp(self):
        self.rec, self.clock = Rec(), Clock()
        self.inp = sysinput.Input(self.rec, clock=self.clock, hold_s=30)

    def test_batch_in_order(self):
        n = self.inp.batch([{"t": "move", "dx": 3, "dy": -2}, {"t": "btn", "b": 1, "down": True},
                            {"t": "btn", "b": 1, "down": False}, {"t": "scroll", "dy": -120}])
        self.assertEqual(n, 4)
        self.assertEqual(self.rec.calls, [('move', 3, -2), ('btn', 1, True), ('btn', 1, False), ('scroll', -120)])

    def test_bad_events_skipped_and_only_f(self):
        n = self.inp.batch([{"t": "key", "vk": 0x41, "down": True}, {"t": "btn", "b": 9, "down": True},
                            {"t": "nope"}, "x", {"t": "move", "dx": "a"}, {"t": "key", "vk": 0x46, "down": True}])
        self.assertEqual(n, 1)
        self.assertEqual(self.rec.calls, [('key', 0x46, True)])
        self.assertEqual(self.inp.batch("not a list"), 0)

    def test_moves_clamped_and_batch_capped(self):
        self.inp.batch([{"t": "move", "dx": 10 ** 6, "dy": -10 ** 6}])
        self.assertEqual(self.rec.calls, [('move', sysinput.MAX_MOVE, -sysinput.MAX_MOVE)])
        self.rec.calls.clear()
        self.assertEqual(self.inp.batch([{"t": "move", "dx": 1, "dy": 0}] * 500), sysinput.MAX_EVENTS)

    def test_stuck_key_released(self):
        self.inp.batch([{"t": "key", "vk": 0x46, "down": True}, {"t": "btn", "b": 3, "down": True}])
        self.clock.t += 29
        self.assertEqual(self.inp.release_stale(), [])
        self.clock.t += 1.5
        self.assertEqual(sorted(self.inp.release_stale()), [('btn', 3), ('key', 0x46)])
        self.assertIn(('key', 0x46, False), self.rec.calls)
        self.assertIn(('btn', 3, False), self.rec.calls)
        self.assertEqual(self.inp.held_now(), [])

    def test_keep_and_repeat_down_refresh_without_pressing_again(self):
        self.inp.batch([{"t": "key", "vk": 0x46, "down": True}])
        for _ in range(3):
            self.clock.t += 20
            self.inp.batch([{"t": "keep"}])
        self.clock.t += 20
        self.inp.batch([{"t": "key", "vk": 0x46, "down": True}])
        self.clock.t += 20
        self.assertEqual(self.inp.release_stale(), [])
        self.assertEqual(self.rec.calls, [('key', 0x46, True)])     # one press, no auto-repeat

    def test_up_without_down_does_nothing(self):
        self.inp.batch([{"t": "key", "vk": 0x46, "down": False}])
        self.assertEqual(self.rec.calls, [])

    def test_release_all(self):
        self.inp.batch([{"t": "key", "vk": 0x46, "down": True}, {"t": "btn", "b": 1, "down": True}])
        self.inp.release_all()
        self.assertEqual(self.inp.held_now(), [])
        self.assertEqual(self.rec.calls[-2:], [('key', 0x46, False), ('btn', 1, False)])


class InputRoute(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if 'wow_helper' not in sys.modules:
            m = types.ModuleType('sctelemetry')          # keep the real one (and grpc) out of this test
            m.start = lambda config=None: None
            m.get = lambda path: None
            m.post = lambda path, args: None
            sys.modules['sctelemetry'] = m
        cls.h = importlib.import_module('wow_helper')
        cls.keydir = tempfile.mkdtemp()
        cls.oldkey = cls.h.KEYFILE
        cls.h.KEYFILE = os.path.join(cls.keydir, 'helper.key')
        with open(cls.h.KEYFILE, 'w') as f: f.write('k1')
        cls.rec = Rec()
        cls.oldinput = cls.h.sysinput
        cls.h.sysinput = types.SimpleNamespace(INPUT=sysinput.Input(cls.rec))
        cls.srv = ThreadingHTTPServer(('127.0.0.1', 0), cls.h.H)
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()
        cls.base = 'http://127.0.0.1:%d' % cls.srv.server_address[1]

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()
        cls.h.sysinput = cls.oldinput
        cls.h.KEYFILE = cls.oldkey

    def setUp(self):
        self.rec.calls.clear()
        self.h.sysinput.INPUT.release_all()
        self.rec.calls.clear()

    def post(self, body, headers):
        r = urllib.request.Request(self.base + '/sys/input', data=json.dumps(body).encode(), headers=headers, method='POST')
        try:
            with urllib.request.urlopen(r) as resp: return resp.status, json.loads(resp.read())
        except urllib.error.HTTPError as e:
            return e.code, None

    def test_needs_x_sys_and_key(self):
        ev = {"events": [{"t": "move", "dx": 1, "dy": 1}]}
        self.assertEqual(self.post(ev, {})[0], 403)
        self.assertEqual(self.post(ev, {'X-Sys': '1'})[0], 401)
        self.assertEqual(self.post(ev, {'X-Sys': '1', 'X-Helper-Key': 'wrong'})[0], 401)
        self.assertEqual(self.rec.calls, [])

    def test_batch_applied(self):
        s, d = self.post({"events": [{"t": "move", "dx": 5, "dy": 6}, {"t": "key", "vk": 70, "down": True},
                                     {"t": "key", "vk": 70, "down": False}]},
                         {'X-Sys': '1', 'X-Helper-Key': 'k1'})
        self.assertEqual((s, d['ok'], d['used']), (200, True, 3))
        self.assertEqual(self.rec.calls, [('move', 5, 6), ('key', 70, True), ('key', 70, False)])

    def test_release_flag(self):
        hd = {'X-Sys': '1', 'X-Helper-Key': 'k1'}
        self.post({"events": [{"t": "key", "vk": 70, "down": True}]}, hd)
        self.post({"release": True, "events": []}, hd)
        self.assertEqual(self.rec.calls, [('key', 70, True), ('key', 70, False)])

    def test_absent_without_backend(self):
        old = self.h.sysinput
        self.h.sysinput = types.SimpleNamespace(INPUT=sysinput.Input(None))
        try:
            self.assertEqual(self.post({"events": []}, {'X-Sys': '1', 'X-Helper-Key': 'k1'})[0], 404)
        finally:
            self.h.sysinput = old


if __name__ == '__main__':
    unittest.main()
