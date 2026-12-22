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


if __name__ == '__main__':
    unittest.main()
