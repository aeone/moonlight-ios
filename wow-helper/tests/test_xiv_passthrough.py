"""The FFXIV pass-through: /xiv/<route> on the helper goes to the Anim Menu plugin's control server
(127.0.0.1:18090 on Freyia), here a fake one on a free port.

- Only the plugin's routes go through (GET state, hotbars, tree; POST do); /tree keeps only the
  query keys the plugin reads.
- Reads are open; /xiv/do needs X-Sys and the helper key like every other action, and the helper
  adds the plugin's X-Panel header itself.
- A body over the cap is refused without reaching the plugin; a plugin that is not running, or too
  slow, gets a 503 JSON answer.
- health.features has "xiv" when the pass-through is on; --xiv off turns it off.
"""
import importlib.util, json, os, socket, sys, tempfile, threading, time, types, unittest, urllib.error, urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
HELPER_DIR = os.path.dirname(HERE)


class FakePlugin(BaseHTTPRequestHandler):
    """Answers like Panel.cs: JSON for GET /state, /hotbars, /tree; text for POST /do (X-Panel needed)."""
    seen = []
    slow = 0.0

    def do_GET(self):
        FakePlugin.seen.append(('GET', self.path, dict(self.headers), b''))
        if FakePlugin.slow: time.sleep(FakePlugin.slow)
        p = self.path.split('?')[0]
        if p == '/state': self.reply(200, 'application/json; charset=utf-8', json.dumps({'cammy': True, 'fps': 60.0}).encode())
        elif p == '/hotbars': self.reply(200, 'application/json; charset=utf-8', b'{"bars":[]}')
        elif p == '/tree': self.reply(200, 'application/json; charset=utf-8', json.dumps({'q': self.path}).encode())
        else: self.reply(404, 'text/plain; charset=utf-8', b'not found')

    def do_POST(self):
        n = int(self.headers.get('Content-Length') or 0)
        body = self.rfile.read(n)
        FakePlugin.seen.append(('POST', self.path, dict(self.headers), body))
        if self.path != '/do': self.reply(404, 'text/plain; charset=utf-8', b'not found'); return
        if self.headers.get('X-Panel') != '1': self.reply(403, 'text/plain; charset=utf-8', b'missing X-Panel header'); return
        ok = body.strip() in (b'stop', b'/gpose')
        self.reply(200 if ok else 400, 'text/plain; charset=utf-8', b'ok' if ok else b'bad command')

    def reply(self, status, ct, body):
        self.send_response(status); self.send_header('Content-Type', ct)
        self.send_header('Content-Length', str(len(body))); self.end_headers(); self.wfile.write(body)

    def log_message(self, *a): pass


def free_port():
    s = socket.socket(); s.bind(('127.0.0.1', 0)); p = s.getsockname()[1]; s.close(); return p


class XivPassThrough(unittest.TestCase):
    KEY = 'test-key-123'

    @classmethod
    def setUpClass(cls):
        # the helper under its own name with a stand-in sctelemetry (as test_companion_packs does)
        saved = sys.modules.get('sctelemetry')
        stub = types.ModuleType('sctelemetry'); stub.start = lambda config=None: None
        stub.get = stub.post = lambda *a: None
        sys.modules['sctelemetry'] = stub
        sys.path.insert(0, HELPER_DIR)
        try:
            spec = importlib.util.spec_from_file_location('wow_helper_xiv_test', os.path.join(HELPER_DIR, 'wow_helper.py'))
            cls.h = importlib.util.module_from_spec(spec); spec.loader.exec_module(cls.h)
        finally:
            if saved is None: sys.modules.pop('sctelemetry', None)
            else: sys.modules['sctelemetry'] = saved
        cls.tmp = tempfile.TemporaryDirectory()
        cls.h.KEYFILE = os.path.join(cls.tmp.name, 'helper.key')
        with open(cls.h.KEYFILE, 'w') as fh: fh.write(cls.KEY + '\n')
        cls.plugin = ThreadingHTTPServer(('127.0.0.1', 0), FakePlugin)
        threading.Thread(target=cls.plugin.serve_forever, daemon=True).start()
        cls.h.XIV = ('127.0.0.1', cls.plugin.server_address[1])
        cls.srv = ThreadingHTTPServer(('127.0.0.1', 0), cls.h.H)
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()
        cls.base = 'http://127.0.0.1:%d' % cls.srv.server_address[1]

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown(); cls.srv.server_close()
        cls.plugin.shutdown(); cls.plugin.server_close()
        cls.tmp.cleanup()

    def setUp(self):
        FakePlugin.seen.clear(); FakePlugin.slow = 0.0
        self.h.XIV = ('127.0.0.1', self.plugin.server_address[1]); self.h.XIV_TIMEOUT = 3.0

    def call(self, path, body=None, headers=None, method=None):
        req = urllib.request.Request(self.base + path, data=body, headers=headers or {}, method=method)
        try:
            with urllib.request.urlopen(req, timeout=10) as r: return r.status, r.headers.get('Content-Type'), r.read()
        except urllib.error.HTTPError as e:
            with e: return e.code, e.headers.get('Content-Type'), e.read()

    def act(self, path, body, key=KEY):
        hd = {'X-Sys': '1', 'Content-Type': 'application/json'}
        if key is not None: hd['X-Helper-Key'] = key
        return self.call(path, body, hd, 'POST')

    # ---- reads

    def test_state_and_hotbars_pass_through_unchanged(self):
        s, ct, b = self.call('/xiv/state')
        self.assertEqual((s, json.loads(b)), (200, {'cammy': True, 'fps': 60.0}))
        self.assertTrue(ct.startswith('application/json'))
        self.assertEqual(self.call('/xiv/hotbars')[2], b'{"bars":[]}')
        self.assertEqual([x[:2] for x in FakePlugin.seen], [('GET', '/state'), ('GET', '/hotbars')])

    def test_reads_need_no_key(self):
        self.assertEqual(self.call('/xiv/state')[0], 200)

    def test_tree_keeps_only_its_own_query(self):
        s, _, b = self.call('/xiv/tree?path=0/3&page=2&size=18&evil=1&x=%0d%0a')
        self.assertEqual(s, 200)
        self.assertEqual(json.loads(b)['q'], '/tree?path=0/3&page=2&size=18')
        self.call('/xiv/tree?path=../../etc&page=-1')
        self.assertEqual(FakePlugin.seen[-1][1], '/tree')

    def test_only_known_routes(self):
        for p in ('/xiv/', '/xiv/index.html', '/xiv/do', '/xiv/../health', '/xiv/state/x', '/xiv/State'):
            with self.subTest(path=p):
                s, ct, b = self.call(p)
                self.assertEqual(s, 404)
        self.assertEqual(json.loads(self.call('/xiv/nope')[2])['get'], ['/xiv/hotbars', '/xiv/state', '/xiv/tree'])
        self.assertEqual(self.act('/xiv/state', b'stop')[0], 404)    # GET routes are not POST routes
        self.assertEqual(FakePlugin.seen, [])

    # ---- commands

    def test_do_with_auth_adds_x_panel(self):
        s, ct, b = self.act('/xiv/do', b'stop')
        self.assertEqual((s, b), (200, b'ok'))
        m, path, hd, body = FakePlugin.seen[-1]
        self.assertEqual((m, path, body), ('POST', '/do', b'stop'))
        self.assertEqual(hd.get('X-Panel'), '1')
        self.assertNotIn('X-Helper-Key', hd)          # the key stays on this side

    def test_plugin_refusal_passes_through(self):
        s, _, b = self.act('/xiv/do', b'/say hello')
        self.assertEqual((s, b), (400, b'bad command'))

    def test_do_needs_x_sys_and_the_key(self):
        self.assertEqual(self.call('/xiv/do', b'stop', {'X-Helper-Key': self.KEY}, 'POST')[0], 403)
        self.assertEqual(self.act('/xiv/do', b'stop', key=None)[0], 401)
        self.assertEqual(self.act('/xiv/do', b'stop', key='wrong')[0], 401)
        self.assertEqual(self.call('/xiv/do', b'stop', {'X-Panel': '1'}, 'POST')[0], 403)   # the plugin's header is not enough
        self.assertEqual(FakePlugin.seen, [])

    def test_body_cap(self):
        s, _, b = self.act('/xiv/do', b'x' * (self.h.XIV_BODY_MAX + 1))
        self.assertEqual(s, 413)
        self.assertFalse(json.loads(b)['ok'])
        self.assertEqual(FakePlugin.seen, [])
        self.assertEqual(self.act('/xiv/do', b'/gpose' + b' ' * (self.h.XIV_BODY_MAX - 6))[0], 200)

    # ---- the plugin away

    def test_plugin_not_running_is_503_json(self):
        self.h.XIV = ('127.0.0.1', free_port())
        for s, ct, b in (self.call('/xiv/state'), self.act('/xiv/do', b'stop')):
            self.assertEqual(s, 503)
            self.assertEqual(ct, 'application/json')
            d = json.loads(b)
            self.assertEqual((d['ok'], d['xiv']), (False, 'down'))

    def test_slow_plugin_times_out_as_503(self):
        self.h.XIV_TIMEOUT = 0.3; FakePlugin.slow = 1.0
        t = time.time()
        self.assertEqual(self.call('/xiv/state')[0], 503)
        self.assertLess(time.time() - t, 0.9)

    # ---- configuration

    def test_health_feature(self):
        f = json.loads(self.call('/health')[2])['features']
        self.assertIn('xiv', f)
        self.h.XIV = None
        self.assertNotIn('xiv', json.loads(self.call('/health')[2])['features'])
        self.assertEqual(self.call('/xiv/state')[0], 404)
        self.assertEqual(self.act('/xiv/do', b'stop')[0], 404)
        self.assertEqual(FakePlugin.seen, [])

    def test_xiv_option(self):
        t = self.h.xiv_target
        self.assertEqual(t('127.0.0.1:18090'), ('127.0.0.1', 18090))
        self.assertEqual(t('18091'), ('127.0.0.1', 18091))
        self.assertEqual(t('http://localhost:18090/'), ('127.0.0.1', 18090))
        self.assertIsNone(t('off'))
        for bad in ('10.0.0.5:18090', 'example.com:80', '127.0.0.1:0', '127.0.0.1:99999', 'x'):
            with self.subTest(spec=bad):
                self.assertRaises(ValueError, t, bad)


if __name__ == '__main__':
    unittest.main()
