"""Companion packs (companion-packs/): every pack fits the schema, the WoW pack still has every button
the WoW page had before it was drawn from the pack, the page's bundled copy is in step, and the
helper serves /packs/ and /packs/<id>.json.

  python -m unittest discover -s wow-helper/tests -p 'test_*.py'
"""
import copy, importlib.util, json, os, re, shutil, subprocess, sys, threading, types, unittest, urllib.error, urllib.request
from http.server import ThreadingHTTPServer

HERE = os.path.dirname(os.path.abspath(__file__))
HELPER_DIR = os.path.dirname(HERE)
ROOT = os.path.dirname(HELPER_DIR)
PACKS = os.path.join(ROOT, 'companion-packs')
sys.path.insert(0, PACKS)
import validate  # noqa: E402  (companion-packs/validate.py)
import bundle    # noqa: E402  (companion-packs/bundle.py)


def load(name):
    with open(os.path.join(PACKS, 'packs', name + '.json'), encoding='utf-8') as fh:
        return json.load(fh)


def views(page):
    return [s for s in page['sections'] if s.get('kind') == 'view']


def widgets(page):
    for s in page['sections']:
        yield from s.get('items', []) or []


class EveryPackValidates(unittest.TestCase):
    def test_all_packs(self):
        files = validate.pack_files()
        self.assertIn('wow.json', [os.path.basename(f) for f in files])
        for f in files:
            with self.subTest(pack=os.path.basename(f)):
                self.assertEqual(validate.check_file(f), [])

    def test_cross_check_with_jsonschema(self):
        try:
            import jsonschema
        except ImportError:
            self.skipTest('jsonschema not installed (uv run --with jsonschema to include this check)')
        schema = validate.load_schema()
        jsonschema.Draft202012Validator.check_schema(schema)
        for f in validate.pack_files():
            with open(f, encoding='utf-8') as fh:
                jsonschema.validate(json.load(fh), schema, cls=jsonschema.Draft202012Validator)

    def test_the_validator_catches_mistakes(self):
        good = load('wow')
        def errs(mutate):
            p = copy.deepcopy(good); mutate(p); return validate.check_pack(p)
        self.assertTrue(errs(lambda p: p.update(colour='red')))                                   # unknown field
        self.assertTrue(errs(lambda p: p['pages'][0].update(label='A label far too long')))        # > 14 chars
        self.assertTrue(errs(lambda p: p['pages'].append(copy.deepcopy(p['pages'][0]))))          # duplicate id
        self.assertTrue(errs(lambda p: p['pages'][0]['sections'].append(
            {'kind': 'row', 'items': [{'w': 'button', 'label': 'x', 'action': {'do': 'page', 'page': 'nope'}}]})))
        self.assertTrue(errs(lambda p: p['pages'][0]['sections'].append(
            {'kind': 'row', 'items': [{'w': 'button', 'label': 'x', 'action': {'do': 'key', 'keys': 'ctrl+'}}]})))
        self.assertTrue(errs(lambda p: p['pages'][0]['sections'].append(
            {'kind': 'row', 'items': [{'w': 'text', 'text': 'Bags {bags.used'}]})))                 # unbalanced
        self.assertTrue(errs(lambda p: p['pages'][0]['sections'].append(
            {'kind': 'row', 'items': [{'w': 'readout', 'bind': 'a..b'}]})))                        # bad path
        def too_tall(p):
            p['pages'][0]['overflow'] = 'page'; p['pages'][0]['sections'][0]['rows'] = 7
        self.assertTrue(errs(too_tall))                                                             # 7 rows > 6
        self.assertEqual(errs(lambda p: p['pages'][0]['sections'].append(
            {'kind': 'row', 'items': [{'w': 'button', 'label': 'Map', 'action': {'do': 'key', 'keys': 'ctrl+shift+M'}}]})), [])


class OnlyAndDevice(unittest.TestCase):
    """`only` (pages, sections, widgets for some renderers) and `do: device` (SCHEMA.md)."""
    BTN = {'w': 'button', 'label': 'Fast core', 'only': ['overryide'], 'action': {'do': 'device', 'op': 'fastCore'}}

    def errs(self, mutate, base='xiv'):
        p = copy.deepcopy(load(base)); mutate(p); return validate.check_pack(p)

    def add(self, *items, page=0, **sec):
        def m(p):
            p['pages'][page]['overflow'] = 'scroll'
            p['pages'][page]['sections'].append({'kind': 'row', 'items': list(items), **sec})
        return m

    def test_xiv_has_the_device_buttons_marked(self):
        pack = load('xiv')
        self.assertNotIn('draft', pack)
        dev = {w['label']: w for p in pack['pages'] for w in widgets(p) if w.get('action', {}).get('do') == 'device'}
        self.assertEqual(sorted(dev), ['Copy logs', 'Fast core'])
        for w in dev.values():
            self.assertEqual(w['only'], ['overryide'])
        self.assertEqual(pack['state']['base'], 'xiv/')

    def test_good_forms(self):
        self.assertEqual(self.errs(self.add(self.BTN)), [])
        self.assertEqual(self.errs(self.add({'w': 'text', 'text': 'Thor only'}, only=['overryide'])), [])
        self.assertEqual(self.errs(self.add({'w': 'button', 'label': 'x', 'action': {'do': 'device', 'op': 'copyLogs'}},
                                            only=['overryide'])), [])     # only on the section covers it
        self.assertEqual(self.errs(lambda p: p['pages'][1].update(only=['web', 'overryide'])), [])

    def test_mistakes(self):
        dev = {'w': 'button', 'label': 'x', 'action': {'do': 'device', 'op': 'fastCore'}}
        self.assertTrue(self.errs(self.add(dev)))                                                   # device, not marked
        self.assertTrue(self.errs(self.add({**dev, 'only': ['thor']})))                             # unknown renderer
        self.assertTrue(self.errs(self.add({**dev, 'only': []})))                                   # empty
        self.assertTrue(self.errs(self.add({**dev, 'only': ['overryide', 'overryide']})))          # twice
        self.assertTrue(self.errs(self.add({**self.BTN, 'only': ['web']}, only=['overryide'])))     # nobody draws it
        self.assertTrue(self.errs(self.add({'w': 'button', 'label': 'x', 'action': {'do': 'device'}}, only=['overryide'])))
        def page_for_overryide(p):     # the Dashboard's Outfits button would lead nowhere on the web page
            next(g for g in p['pages'] if g['id'] == 'outfits')['only'] = ['overryide']
        self.assertTrue(self.errs(page_for_overryide))
        def both_marked(p):
            page_for_overryide(p)
            for w in widgets(p['pages'][0]):
                if w.get('action', {}).get('do') == 'page': w['only'] = ['overryide']
        self.assertEqual(self.errs(both_marked), [])

    def test_web_page_skips_what_is_not_for_it(self):
        node = shutil.which('node')
        if not node:
            self.skipTest('node not installed')
        with open(os.path.join(HELPER_DIR, 'web', 'app.js'), encoding='utf-8') as fh:
            js = fh.read()
        block = js[js.index('// <for-renderer>'):js.index('// </for-renderer>')]
        pack = {'schema': 1, 'pages': [
            {'id': 'a', 'sections': [
                {'kind': 'row', 'items': [{'w': 'text', 'text': 'all'}, {'w': 'text', 'text': 'thor', 'only': ['overryide']},
                                          {'w': 'button', 'label': 'dev', 'action': {'do': 'device', 'op': 'x'}},
                                          {'w': 'button', 'label': 'on', 'action': {'do': 'page', 'page': 'a'},
                                           'actionOn': {'do': 'device', 'op': 'x'}},
                                          {'w': 'text', 'text': 'web', 'only': ['web']}]},
                {'kind': 'view', 'view': 'xiv.x', 'only': ['overryide']},
                {'kind': 'grid', 'items': [], 'repeat': {'each': 'gear', 'item': {'w': 'text', 'text': 'r', 'only': ['overryide']}}}]},
            {'id': 'b', 'only': ['overryide'], 'sections': []}],
            'status': {'kind': 'row', 'only': ['overryide'], 'items': [{'w': 'text', 'text': 's'}]}}
        script = block + '\nconst p = %s;\nconst o = forRenderer(p, RENDERER);\nprocess.stdout.write(JSON.stringify({o, p}));' % json.dumps(pack)
        r = subprocess.run([node, '-e', script], capture_output=True, text=True, timeout=30)
        self.assertEqual(r.returncode, 0, r.stderr)
        res = json.loads(r.stdout)
        o = res['o']
        self.assertEqual(res['p'], pack)                                   # the pack itself is left alone
        self.assertEqual([g['id'] for g in o['pages']], ['a'])
        secs = o['pages'][0]['sections']
        self.assertEqual(len(secs), 2)
        self.assertEqual([w.get('text') for w in secs[0]['items']], ['all', 'web'])
        self.assertNotIn('repeat', secs[1])
        self.assertNotIn('status', o)


class WowPackHasTheOldButtons(unittest.TestCase):
    """Against tests/old_wow_page_buttons.json, written from the page before it rendered from the pack."""
    @classmethod
    def setUpClass(cls):
        with open(os.path.join(PACKS, 'tests', 'old_wow_page_buttons.json'), encoding='utf-8') as fh:
            cls.old = json.load(fh)
        cls.pack = load('wow')
        cls.pages = {p['id']: p for p in cls.pack['pages']}

    def test_tabs_in_order_with_their_labels(self):
        self.assertEqual([(p['id'], p['label']) for p in self.pack['pages']],
                         [(t['id'], t['label']) for t in self.old['tabs']])

    def test_segments(self):
        for s in self.old['segments']:
            with self.subTest(**s):
                page = self.pages[s['page']]
                opts = [(o['v'], o['label']) for w in widgets(page) if w.get('w') == 'segmented' and w['ui'] == s['a']
                        for o in w['options']]
                opts += [(o['v'], o['label']) for v in views(page) if (v.get('params') or {}).get('ui') == s['a']
                         for o in v['params'].get('subs', [])]
                self.assertIn((s['v'], s['label']), opts)

    def test_controls(self):
        for c in self.old['controls']:
            with self.subTest(page=c['page'], a=c['a']):
                self.assertTrue(any(c['a'] in v.get('controls', []) for v in views(self.pages[c['page']])))

    def test_taps_reach_the_bridge_with_the_same_fields(self):
        for t in self.old['taps']:
            with self.subTest(page=t['page']):
                vs = [v for v in views(self.pages[t['page']]) if t['a'] in v.get('controls', [])]
                self.assertTrue(vs)
                tap = vs[0]['params']['tap']
                self.assertEqual(tap['do'], 'bridge')
                self.assertEqual(tap['tap']['t'], t['bridge']['t'])
                self.assertEqual(sorted(k for k in tap['tap'] if k != 't'), sorted(t['bridge']['fields']))
                for f in t['bridge']['fields']:
                    self.assertEqual(tap['tap'][f], '{.%s}' % f)

    def test_layers(self):
        self.assertEqual({x['k']: x['label'] for x in self.pack['data']['layers']}, self.old['layers'])
        self.assertEqual([x['k'] for x in self.pack['data']['layers']], list(self.old['layers']))


class WebPageUsesThePack(unittest.TestCase):
    def read(self, *p):
        with open(os.path.join(HELPER_DIR, *p), encoding='utf-8') as fh:
            return fh.read()

    def test_bundled_copy_in_step(self):
        self.assertEqual(bundle.main(['--check']), 0, 'run python3 companion-packs/bundle.py')

    def test_index_loads_bundle_before_app(self):
        html = self.read('web', 'index.html')
        self.assertLess(html.index('pack-wow.js'), html.index('app.js'))
        self.assertNotIn('data-t=', html)        # the tab strip comes from the pack now

    def test_page_draws_every_view_the_pack_names(self):
        js = self.read('web', 'app.js')
        named = {v['view'] for p in load('wow')['pages'] for v in views(p)}
        for v in sorted(named):
            with self.subTest(view=v):
                self.assertRegex(js, r"'%s'\s*:" % re.escape(v))


class HelperServesPacks(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        # load the helper under its own name with a stand-in sctelemetry, so neither the real
        # telemetry thread starts nor test_sct_wiring's import of wow_helper sees this copy
        saved = sys.modules.get('sctelemetry')
        stub = types.ModuleType('sctelemetry'); stub.start = lambda config=None: None
        stub.get = stub.post = lambda *a: None
        sys.modules['sctelemetry'] = stub
        sys.path.insert(0, HELPER_DIR)
        try:
            spec = importlib.util.spec_from_file_location('wow_helper_packs_test', os.path.join(HELPER_DIR, 'wow_helper.py'))
            cls.h = importlib.util.module_from_spec(spec); spec.loader.exec_module(cls.h)
        finally:
            if saved is None: sys.modules.pop('sctelemetry', None)
            else: sys.modules['sctelemetry'] = saved
        cls.h.KEYFILE = os.path.join(HERE, 'no-such-helper.key')
        cls.srv = ThreadingHTTPServer(('127.0.0.1', 0), cls.h.H)
        threading.Thread(target=cls.srv.serve_forever, daemon=True).start()
        cls.base = 'http://127.0.0.1:%d' % cls.srv.server_address[1]

    @classmethod
    def tearDownClass(cls):
        cls.srv.shutdown(); cls.srv.server_close()

    def get(self, path):
        try:
            with urllib.request.urlopen(self.base + path) as r: return r.status, r.read()
        except urllib.error.HTTPError as e:
            return e.code, b''

    def test_list(self):
        s, b = self.get('/packs/')
        self.assertEqual(s, 200)
        ids = {p['id']: p for p in json.loads(b)['packs']}
        self.assertEqual(ids['wow']['path'], 'packs/wow.json')
        self.assertEqual(ids['wow']['game'], 'wow')
        self.assertEqual(self.get('/packs')[0], 200)

    def test_one_pack_as_on_disk(self):
        s, b = self.get('/packs/wow.json')
        self.assertEqual(s, 200)
        with open(os.path.join(PACKS, 'packs', 'wow.json'), 'rb') as fh:
            self.assertEqual(b, fh.read())

    def test_no_escape_and_missing(self):
        for p in ('/packs/nope.json', '/packs/../wow_helper.py', '/packs/..%2fschema.json', '/packs/WOW.json', '/packs/wow'):
            with self.subTest(path=p):
                self.assertEqual(self.get(p)[0], 404)

    def test_health_says_packs(self):
        self.assertIn('packs', json.loads(self.get('/health')[1])['features'])

    def test_state_has_the_common_header_and_bags_used(self):
        h = self.h
        with h.LOCK:
            h.STATE['full'] = {'doc': {'bags': {'free': 3, 'total': 16, 'bags': [], 'items': []}}, 'at': h.time.time(), 'n': 1}
        try:
            s = json.loads(self.get('/state.json')[1])
        finally:
            with h.LOCK:
                h.STATE.pop('full', None)
        self.assertEqual(s['game'], 'wow')
        self.assertIn('live', s)
        self.assertEqual(s['live'], s['gameLive'])
        self.assertEqual(s['bags']['used'], 13)


if __name__ == '__main__':
    unittest.main()
