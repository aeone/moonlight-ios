"""The Star Citizen page in headless Chromium with made-up telemetry, no helper or game needed.

playwright's routing serves web/sct.html at http://sct.test/sct/, and answers state.json with
whatever state the test has set (a new frame each poll) and actions with the game's action list as
the mock game offers it. POST /sct/action is answered ok and counted, so a test can check that
telemetry never sends anything. Used by tests/test_sct_modes.py and to take the layout screenshots:
  uv run --no-project --with playwright python tests/sct_fake.py --out /tmp/sct-modes
"""
import argparse
import json
import os
import re

HERE = os.path.dirname(os.path.abspath(__file__))
PAGE = os.path.join(HERE, "..", "sctelemetry", "web", "sct.html")
URL = "http://sct.test/sct/"


def action_list():
    """The mock game's actions (as ListTriggerableActions gives them), read without importing grpc."""
    with open(os.path.join(HERE, "mock_game.py"), encoding="utf-8") as f:
        src = f.read()
    block = src[src.index("ACTIONS = ["):src.index("OPMODE = {")]
    out = [{"name": n, "category": c, "holdable": h == "True"}
           for n, c, h in re.findall(r'\("([\w.\-]+)", "([\w]+)", (True|False)\)', block)]
    emotes = re.search(r'for e in \(\s*((?:"[^"]*"\s*)+)\)', block)
    if emotes:
        for e in "".join(re.findall(r'"([^"]*)"', emotes.group(1))).split():
            out.append({"name": "emote_" + e, "category": "player_emotes", "holdable": False})
    return out


def state(seat="pilot", op="FLIGHT", ship="DRAK_Cutlass_Black", menu=False):
    """A frame as sctelemetry.state() gives it: seat pilot|crew|gunner|foot|eva, op an ActorOperatorMode."""
    loco = {"foot": "ON_FOOT", "eva": "EVA"}.get(seat, "SEATED")
    st = {"locomotion": "ACTOR_LOCOMOTION_STATE_" + loco, "operator_mode": "ACTOR_OPERATOR_MODE_" + op}
    if loco == "SEATED":
        st["crew_role"] = "ACTOR_CREW_ROLE_" + seat.upper()
    s = {"connected": True, "error": None, "age_ms": 40, "game": {"state": "in_game", "menu_open": menu},
         "actor": {"state": st, "vitals": {"health": {"current": 92, "max": 100},
                                           "oxygen": {"current": 98, "max": 100}}}, "events": []}
    if loco == "SEATED":
        s["vehicle"] = {"state": {"name": ship.replace("_", " "), "class_name": ship, "master_mode": {"mode": "VEHICLE_MASTER_MODE_SCM"}}}
    return s


class Fake:
    """One page on a fake helper. f.set(state(...)) changes what the next polls return."""

    def __init__(self, browser, w, h, deck=None):
        self.cur = state()
        self.seq = 0
        self.sent = []
        self.page = browser.new_page(viewport={"width": w, "height": h}, has_touch=True)
        with open(PAGE, encoding="utf-8") as f:
            html = f.read()
        acts = json.dumps({"actions": action_list()})
        init = "localStorage.clear();"
        if deck is not None:
            init += "localStorage.setItem('sct.deck.v1', %s);" % json.dumps(json.dumps(deck))
        self.page.add_init_script("if (!sessionStorage.getItem('fake')) { sessionStorage.setItem('fake', 1); %s }" % init)

        def handle(route):
            u = route.request.url.split("?")[0]
            if u.endswith("/state.json"):
                self.seq += 1
                body = dict(self.cur, seq=self.seq)
                return route.fulfill(status=200, content_type="application/json", body=json.dumps(body))
            if u.endswith("/actions"):
                return route.fulfill(status=200, content_type="application/json", body=acts)
            if u.endswith("/action"):
                self.sent.append(route.request.post_data)
                return route.fulfill(status=200, content_type="application/json", body='{"ok": true, "status": "ok"}')
            if u.endswith("/sct/") or u.endswith("/sct"):
                return route.fulfill(status=200, content_type="text/html; charset=utf-8", body=html)
            return route.fulfill(status=404, body="")
        self.page.route("http://sct.test/**", handle)
        self.page.goto(URL)
        self.page.wait_for_function("ACTIONS.length > 0", timeout=15000)

    def set(self, s):
        self.cur = s

    def settle(self, ms=1600):
        """Long enough for the 1 s hold-off and a few polls."""
        self.page.wait_for_timeout(ms)

    def ev(self, js, arg=None):
        return self.page.evaluate(js, arg)

    def deck(self):
        """What the deck shows: the page id, its host, the sub-tabs (shown, game's mode) and strip."""
        return self.ev("""() => ({ cur: DECK.cur, host: DECK.host,
          tabs: [...document.querySelectorAll('#subtabs:not([hidden]) .st')].map(b => b.dataset.pid),
          on: (document.querySelector('#subtabs:not([hidden]) .st.on') || {}).dataset?.pid || null,
          now: (document.querySelector('#subtabs:not([hidden]) .st.now') || {}).dataset?.pid || null,
          strip: [...document.querySelectorAll('#side .sb:not(.tool)')].map(b => b.textContent),
          keys: [...document.querySelectorAll('#deckgrid .key:not(.off)')].map(k => k.dataset.a) })""")

    def tap_tab(self, pid):
        return self.ev("id => { const b = document.querySelector('#subtabs .st[data-pid=\"' + id + '\"]'); if (b) b.click(); return !!b; }", pid)

    def close(self):
        self.page.close()


SHOTS = [("pilot-flight", "pilot", "FLIGHT"), ("pilot-guns", "pilot", "COMBAT"), ("pilot-missile", "pilot", "MISSILE"),
         ("pilot-qt", "pilot", "QUANTUM_NAVIGATION"), ("pilot-mining", "pilot", "MINING"), ("crew-scan", "crew", "SCANNING"),
         ("gunner-turret", "gunner", "TURRET"), ("foot", "foot", "INACTIVE")]
SIZES = [("thor-land", 538, 425), ("thor-full", 538, 468), ("thor-port", 468, 500), ("iphone-port", 402, 780),
         ("iphone-land", 874, 360), ("iphone-pane", 375, 330)]


def main():
    from playwright.sync_api import sync_playwright
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    with sync_playwright() as p:
        b = p.chromium.launch()
        for name, w, h in SIZES:
            f = Fake(b, w, h)
            f.ev("show('deck')")
            for shot, seat, op in SHOTS:
                f.set(state(seat, op))
                f.settle()
                f.page.screenshot(path=os.path.join(a.out, "%s_%s.png" % (name, shot)))
            f.set(state("pilot", "COMBAT"))
            f.settle()
            f.ev("document.querySelector('#side .sb.tool').click()")
            f.page.wait_for_timeout(200)
            f.page.screenshot(path=os.path.join(a.out, "%s_edit.png" % name))
            f.close()
        b.close()


if __name__ == "__main__":
    main()
