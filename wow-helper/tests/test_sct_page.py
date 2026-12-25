"""The Star Citizen page's licence limits that can be checked without a browser (SDK LICENSE s.4).

- The pages a new phone starts with hold only single-action buttons, and nothing that ends the
  ship or the seat (self-destruct, eject, emergency exit).
- Alerts are flashes only: no sound, no vibration.
- Only a tap sends an action: send() is called from one click handler and nowhere else.
- No prompt/confirm/alert: the page runs in a WKWebView that may not show them.
"""
import json, os, re, unittest

PAGE = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), 'sctelemetry', 'web', 'sct.html')
DANGER = re.compile(r'self.?destruct|eject|emergency', re.I)


class SctPage(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with open(PAGE, encoding='utf-8') as f:
            cls.html = f.read()
        m = re.search(r'<script type="application/json" id="default-pages">(.*?)</script>', cls.html, re.S)
        cls.defaults = json.loads(m.group(1))['pages']
        cls.script = cls.html.split('<script>', 1)[1]

    def test_default_pages_are_single_actions(self):
        self.assertTrue(self.defaults)
        for p in self.defaults:
            self.assertTrue(p['buttons'], p['name'])
            for b in p['buttons']:
                self.assertLessEqual(set(b), {'a', 'label', 'hold'}, b)
                self.assertIsInstance(b['a'], str)
                self.assertRegex(b['a'], r'^[A-Za-z0-9_.\-]{1,80}$')
                self.assertLessEqual(b.get('hold', 0), 10000)

    def test_default_pages_leave_out_dangerous_actions(self):
        for p in self.defaults:
            for b in p['buttons']:
                self.assertIsNone(DANGER.search(b['a']), b)
        keys = re.findall(r"\['[^']*', '([A-Za-z0-9_]+)'", self.script)     # the fixed tabs' KEYS
        self.assertIn('v_toggle_landing_system', keys)
        for k in keys:
            self.assertIsNone(DANGER.search(k), k)

    def test_no_sound_or_vibration(self):
        for word in ('Audio', 'speechSynthesis', 'vibrate', '<audio', '.play('):
            self.assertNotIn(word, self.html, word)

    def test_only_a_tap_sends(self):
        calls = [l.strip() for l in self.script.splitlines() if re.search(r'\bsend\(', l)]
        self.assertEqual(len(calls), 2, calls)          # the definition and the one click handler
        self.assertTrue(any(l.startswith('async function send(') for l in calls))
        self.assertTrue(any("addEventListener('click'" in l for l in calls))
        self.assertEqual(self.script.count("BASE + 'action'"), 1)   # one place POSTs to /sct/action

    def test_no_blocking_dialogs(self):
        self.assertIsNone(re.search(r'\b(prompt|confirm|alert)\(', self.script))

    def test_default_pages_cover_each_activity(self):
        ids = {p['id']: p for p in self.defaults}
        self.assertLessEqual({'pilot', 'ship', 'gunner', 'ifcs', 'foot', 'mine', 'salv', 'scan'}, set(ids))
        acts = set(re.findall(r"\['([a-z_]*)', '[^']*'\]", self.script.split('const ACTS', 1)[1].split(';', 1)[0]))
        self.assertLessEqual({'', 'pilot', 'crew', 'gunner', 'foot', 'mining', 'salvage', 'scanning'}, acts)
        for p in self.defaults:
            self.assertIn(p.get('act', ''), acts, p['id'])
        shown = [p['act'] for p in self.defaults if p.get('act')]
        self.assertEqual(len(shown), len(set(shown)))            # one default page per activity

    def test_mode_sub_tabs(self):
        # The pilot, crew and gunner pages have sub-tabs for the operator modes. Each sub-tab is a
        # default page for one mode, whose first button is the game's own switch to that mode.
        ids = {p['id']: p for p in self.defaults}
        modes = re.search(r"const MODE_ACTS = \[([^\]]*)\]", self.script).group(1)
        modes = set(re.findall(r"'([a-z_]+)'", modes))
        self.assertEqual(modes, {'combat', 'missile', 'quantum_navigation', 'mining', 'salvage', 'scanning'})
        switch = {'combat': 'v_set_guns_mode', 'missile': 'v_set_missile_mode', 'quantum_navigation': 'v_set_quantum_mode',
                  'mining': 'v_set_mining_mode', 'salvage': 'v_set_salvage_mode', 'scanning': 'v_set_scan_mode'}
        self.assertEqual(set(ids['pilot']['tabs']), {'guns', 'msl', 'qt', 'scan', 'mine', 'salv'})
        self.assertTrue(ids['ship']['tabs'] and ids['gunner']['tabs'])
        for p in self.defaults:
            tabs = p.get('tabs')
            if tabs is None:
                continue
            self.assertIn(p['id'], ('pilot', 'ship', 'gunner'))
            self.assertEqual(len(tabs), len(set(tabs)))
            self.assertLessEqual(len(tabs), 8)
            for t in tabs:
                self.assertIn(t, ids)
                self.assertNotIn('tabs', ids[t])                     # a sub-tab has no sub-tabs
                self.assertIn(ids[t]['act'], modes, t)
                self.assertEqual(ids[t]['buttons'][0]['a'], switch[ids[t]['act']], t)
        # older saved decks are migrated, not dropped
        load = self.script.split('function loadDeck', 1)[1].split('\n}', 1)[0]
        self.assertIn('d.v !== DECK_V', load)
        self.assertIn('r.tabs === undefined', load)
        self.assertIn('const DECK_V = 3', self.script)

    def test_layers_leave_out_dangerous_actions_and_one_tap_each(self):
        body = self.script.split('function openLayer', 1)[1].split('function closeLayer', 1)[0]
        self.assertIn('!DANGER.test(a.name)', body)
        self.assertIn('key(', body)                              # a layer's buttons are the deck's own keys
        self.assertNotIn('send(', body)

    def test_held_f_is_always_let_go(self):
        s = self.script
        for hook in ("addEventListener('pagehide', closeLayer)", "addEventListener('blur', closeLayer)",
                     "addEventListener('visibilitychange'", "addEventListener('pointercancel', end)",
                     "addEventListener('lostpointercapture', end)"):
            self.assertIn(hook, s)
        close = s.split('function closeLayer', 1)[1].split('\n}', 1)[0]
        self.assertIn('inRelease()', close)
        self.assertIn('release: true', s.split('function inRelease', 1)[1].split('\n}', 1)[0])
        # F (0x46) is the only key the page presses.
        self.assertEqual(re.findall(r"t: 'key', vk: (\w+), down: true", s), ['VK_F'])
        self.assertIn('const VK_F = 0x46', s)

    def test_telemetry_only_displays(self):
        # Following the activity picks a page to show; it never sends.
        body = self.script.split('function followActivity', 1)[1].split('\nfunction ', 1)[0]
        self.assertNotIn('send(', body)
        self.assertNotIn('inEv(', body)
        self.assertIn('debug.displayinfo=1', self.html)          # how to turn the FPS on

    def test_nothing_scrolls_and_text_is_readable(self):
        # No view scrolls: past what fits, the strip at the right picks a page (tests/sct_fit.py
        # checks it in a browser at each screen size).
        self.assertIsNone(re.search(r'overflow(-[xy])?\s*:\s*(auto|scroll)', self.html))
        self.assertIn('id="side"', self.html)
        self.assertIn('function layout(', self.script)
        # no text under 11 px (svg font-size="" attributes scale with their gauge, so aren't counted)
        sizes = re.findall(r'font-size:\s*(?:clamp\()?(\d+(?:\.\d+)?)px', self.html)
        self.assertTrue(sizes)
        self.assertGreaterEqual(min(float(s) for s in sizes), 11, sizes)


if __name__ == '__main__':
    unittest.main()
