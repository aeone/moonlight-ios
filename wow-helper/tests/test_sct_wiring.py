"""The helper's /sct wiring: GET and POST reach sctelemetry, and POST keeps the X-Sys and key checks.

Uses a stand-in sctelemetry module, so it needs neither grpc nor the game:
  python -m unittest discover -s wow-helper/tests -p 'test_*.py'
"""
import importlib, json, os, sys, tempfile, threading, types, unittest, urllib.request, urllib.error
from http.server import ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))


def fake_sct():
    m = types.ModuleType('sctelemetry')
    m.calls = []
    m.start = lambda config=None: None
    def get(path):
        p = path.split('?')[0]
        if p in ('/sct', '/sct/'): return b'<html>sct</html>', 'text/html; charset=utf-8'
        if p == '/sct/health': return json.dumps({"connected": True}).encode(), 'application/json'
        return None
    def post(path, args):
        if path != '/sct/action': return None
        m.calls.append(args)
        return {"ok": True, "status": "ok", "message": ""}
    m.get, m.post = get, post
    return m


class SctWiring(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.sct = fake_sct()
        sys.modules['sctelemetry'] = cls.sct
        cls.h = importlib.import_module('wow_helper')
        cls.keydir = tempfile.mkdtemp()
        cls.h.KEYFILE = os.path.join(cls.keydir, 'helper.key')
        with open(cls.h.KEYFILE, 'w') as f: f.write('k1')
        cls.srv = ThreadingHTTPServer(('127.0.0.1', 0), cls.h.H)
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()
        cls.base = 'http://127.0.0.1:%d' % cls.srv.server_address[1]

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown()
        sys.modules.pop('sctelemetry', None)

    def req(self, path, body=None, headers=None):
        r = urllib.request.Request(self.base + path, data=None if body is None else json.dumps(body).encode(),
                                   headers=headers or {}, method='GET' if body is None else 'POST')
        try:
            with urllib.request.urlopen(r) as resp: return resp.status, resp.read()
        except urllib.error.HTTPError as e:
            return e.code, b''

    def test_health_lists_sct(self):
        s, b = self.req('/health')
        self.assertIn('sct', json.loads(b)['features'])

    def test_get_page_and_json(self):
        self.assertEqual(self.req('/sct/')[1], b'<html>sct</html>')
        self.assertTrue(json.loads(self.req('/sct/health')[1])['connected'])
        self.assertEqual(self.req('/sct/nothing')[0], 404)

    def test_post_needs_xsys_and_key(self):
        a = {"name": "v_lights"}
        self.assertEqual(self.req('/sct/action', a)[0], 403)
        self.assertEqual(self.req('/sct/action', a, {'X-Sys': '1'})[0], 401)
        self.assertEqual(self.req('/sct/action', a, {'X-Sys': '1', 'X-Helper-Key': 'wrong'})[0], 401)
        self.sct.calls.clear()
        s, b = self.req('/sct/action', a, {'X-Sys': '1', 'X-Helper-Key': 'k1'})
        self.assertEqual((s, json.loads(b)['ok']), (200, True))
        self.assertEqual(self.sct.calls, [a])
        self.assertEqual(self.req('/sct/other', a, {'X-Sys': '1', 'X-Helper-Key': 'k1'})[0], 404)


if __name__ == '__main__':
    unittest.main()
