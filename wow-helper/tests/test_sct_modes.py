"""The Star Citizen deck's mode sub-tabs, in headless Chromium with made-up telemetry (tests/sct_fake.py).

- The sub-tab for the operator mode the game reports is picked after it has held for 1 s, and marked.
- A sub-tab picked by hand stays until the mode changes. Following waits while the menu is open.
- A gunner in guns mode stays on the gunner page (guns is the pilot's sub-tab, not the gunner's).
- Older saved decks keep their pages and buttons and gain the mode pages and sub-tabs.
- The row of sub-tabs fits at every screen size, and nothing is ever sent.
Needs playwright and its Chromium; skipped without them:
  uv run --no-project --with playwright python -m unittest tests.test_sct_modes
"""
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

try:
    from playwright.sync_api import sync_playwright
    HAVE = True
except ImportError:
    HAVE = False

import sct_fake  # noqa: E402
from sct_fake import state  # noqa: E402


@unittest.skipUnless(HAVE, "needs playwright")
class Modes(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.pw = sync_playwright().start()
        try:
            cls.browser = cls.pw.chromium.launch()
        except Exception as e:
            cls.pw.stop()
            if "Executable doesn't exist" in str(e):
                raise unittest.SkipTest("playwright's Chromium isn't installed")
            raise

    @classmethod
    def tearDownClass(cls):
        cls.browser.close()
        cls.pw.stop()

    def fake(self, w=538, h=425, deck=None):
        f = sct_fake.Fake(self.browser, w, h, deck)
        self.addCleanup(f.close)
        f.ev("show('deck')")
        return f

    def test_follows_the_mode_after_1_s(self):
        f = self.fake()
        f.set(state("pilot", "FLIGHT"))
        f.settle()
        d = f.deck()
        self.assertEqual(d["cur"], "pilot")
        self.assertEqual(d["tabs"], ["pilot", "guns", "msl", "qt", "scan", "mine", "salv"])
        self.assertEqual((d["on"], d["now"]), ("pilot", "pilot"))
        f.set(state("pilot", "COMBAT"))
        f.page.wait_for_timeout(500)
        self.assertEqual(f.deck()["cur"], "pilot")            # not yet: the mode must hold for 1 s
        f.settle()
        d = f.deck()
        self.assertEqual((d["cur"], d["host"], d["on"], d["now"]), ("guns", "pilot", "guns", "guns"))
        self.assertIn("v_set_guns_mode", d["keys"])
        self.assertIn("v_weapon_preset_next", d["keys"])
        # a blip shorter than 1 s changes nothing
        f.set(state("pilot", "MISSILE"))
        f.page.wait_for_timeout(450)
        f.set(state("pilot", "COMBAT"))
        f.settle()
        self.assertEqual(f.deck()["cur"], "guns")
        for op, pid in (("MISSILE", "msl"), ("QUANTUM_NAVIGATION", "qt"), ("MINING", "mine"), ("SALVAGE", "salv"),
                        ("SCANNING", "scan"), ("FLIGHT", "pilot"), ("REFUEL", "pilot")):
            f.set(state("pilot", op))
            f.settle()
            d = f.deck()
            self.assertEqual((d["cur"], d["now"]), (pid, pid), op)
        self.assertEqual(f.sent, [])

    def test_a_tab_picked_by_hand_stays_until_the_mode_changes(self):
        f = self.fake()
        f.set(state("pilot", "COMBAT"))
        f.settle()
        self.assertTrue(f.tap_tab("msl"))
        f.settle(1800)
        d = f.deck()
        self.assertEqual((d["cur"], d["on"], d["now"]), ("msl", "msl", "guns"))   # shown by hand, game says guns
        self.assertIn("v_weapon_cycle_missile_fwd", d["keys"])
        f.set(state("pilot", "SCANNING"))
        f.settle()
        self.assertEqual(f.deck()["cur"], "scan")
        # frozen while the menu is open
        f.set(state("pilot", "MINING", menu=True))
        f.settle()
        self.assertEqual(f.deck()["cur"], "scan")
        f.set(state("pilot", "MINING"))
        f.settle()
        self.assertEqual(f.deck()["cur"], "mine")
        self.assertEqual(f.sent, [])

    def test_seats(self):
        f = self.fake()
        f.set(state("gunner", "TURRET"))
        f.settle()
        d = f.deck()
        self.assertEqual((d["cur"], d["now"]), ("gunner", "gunner"))
        self.assertEqual(d["tabs"][0], "gunner")
        f.set(state("gunner", "COMBAT"))
        f.settle()
        self.assertEqual(f.deck()["cur"], "gunner")           # guns is the pilot's sub-tab only
        f.set(state("gunner", "MINING"))
        f.settle()
        d = f.deck()
        self.assertEqual((d["cur"], d["host"]), ("mine", "gunner"))
        self.assertEqual(d["tabs"][0], "gunner")              # the same page under the gunner's row
        f.set(state("crew", "SCANNING"))
        f.settle()
        d = f.deck()
        self.assertEqual((d["cur"], d["host"], d["tabs"][0]), ("scan", "ship", "ship"))
        f.set(state("foot", "INACTIVE"))
        f.settle()
        d = f.deck()
        self.assertEqual((d["cur"], d["tabs"]), ("foot", []))
        # sub-tab pages are not on the strip; their hosts are
        for name in ("GUNS", "MSL", "QT", "MINE", "SALV", "SCAN"):
            self.assertNotIn(name, d["strip"])
        self.assertIn("PILOT", d["strip"])
        self.assertEqual(f.sent, [])

    def test_older_decks_keep_their_pages(self):
        old = {"v": 2, "cur": "pilot", "follow": True, "layers": ["pad"], "pages": [
            {"id": "pilot", "name": "MINE PILOT", "act": "pilot", "ship": "", "cols": 4,
             "buttons": [{"a": "v_lights", "label": "My lights"}, {"a": "v_flightready", "label": "Go"}]},
            {"id": "mine", "name": "ROCKS", "act": "mining", "ship": "", "cols": 3, "buttons": [{"a": "v_set_mining_mode", "label": "Mine"}]},
            {"id": "p123", "name": "MY PAGE", "act": "", "ship": "", "cols": 3, "buttons": [{"a": "v_starmap", "label": "Map"}]}]}
        f = self.fake(deck=old)
        d = f.ev("() => DECK")
        self.assertEqual(d["v"], 3)
        self.assertEqual(d["layers"], ["pad"])
        pages = {p["id"]: p for p in d["pages"]}
        self.assertEqual([b["label"] for b in pages["pilot"]["buttons"]], ["My lights", "Go"])
        self.assertEqual(pages["pilot"]["name"], "MINE PILOT")
        self.assertEqual(pages["pilot"]["tabs"], ["guns", "msl", "qt", "scan", "mine", "salv"])
        self.assertEqual(pages["mine"]["name"], "ROCKS")                     # kept as it was, now a sub-tab
        self.assertEqual(pages["p123"]["buttons"][0]["a"], "v_starmap")
        for pid in ("guns", "msl", "qt", "ship", "gunner", "foot"):
            self.assertIn(pid, pages)
        self.assertEqual([p["id"] for p in d["pages"]][:3], ["pilot", "mine", "p123"])  # her order first
        # saved as v3; a host whose sub-tabs she cleared stays cleared after a reload
        f.ev("() => { DECK.pages.find(p => p.id === 'pilot').tabs = []; saveDeck(); }")
        f.page.reload()
        f.page.wait_for_function("ACTIONS.length > 0")
        self.assertEqual(f.ev("() => DECK.pages.find(p => p.id === 'pilot').tabs"), [])
        # a v1 deck ("role" for "act")
        g = self.fake(deck={"pages": [{"id": "pilot", "name": "P", "role": "pilot", "buttons": [{"a": "v_lights"}]}]})
        p = g.ev("() => DECK.pages.find(p => p.id === 'pilot')")
        self.assertEqual((p["act"], p["buttons"][0]["a"]), ("pilot", "v_lights"))
        self.assertTrue(p["tabs"])

    def test_the_sub_tab_row_fits(self):
        import sct_fit
        for name, w, h in sct_fit.SIZES + [("thor-full", 538, 468)]:
            f = self.fake(w, h)
            f.set(state("pilot", "FLIGHT"))
            f.settle(900)
            for pid in f.deck()["tabs"]:
                f.tap_tab(pid)
                f.page.wait_for_timeout(80)
                self.assertFalse(f.ev(sct_fit.SUBROW_SPILL), "%s %s" % (name, pid))
                self.assertEqual(f.ev(sct_fit.PROBE), [], "%s %s" % (name, pid))
                row = f.ev("() => document.querySelector('#subtabs').getBoundingClientRect().height")
                self.assertLessEqual(row, 70, name)                     # two rows at most
            self.assertEqual(f.sent, [])


if __name__ == "__main__":
    unittest.main()
