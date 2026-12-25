"""Checks that no view of the Star Citizen page scrolls, at the screens it is used on.

For each screen size it opens the page in headless Chromium, and for every view (Flight, Mission,
Deck, Me, All, Settings), every page of the right-hand strip, every mode sub-tab of a deck page, the deck
in edit mode and every hold layer (and each page of a layer's strip) it checks that the document
doesn't scroll either way, that the view (and the row of sub-tabs) doesn't spill out of its box, and
that no visible text is smaller than 11 px. With --out it
saves a screenshot of each.

Needs playwright (and its Chromium) and a running helper, e.g. against tests/mock_game.py --demo:
  uv run --no-project --with playwright python tests/sct_fit.py http://127.0.0.1:8745/sct/ --out /tmp/sct-fit
tests/test_sct_fit.py runs it against a mock (skipped without playwright and grpcio).
"""
import argparse
import os
import sys

# CSS px: Thor (AYN, the bottom screen) landscape and portrait; iPhone companion-only portrait and
# landscape; the iPhone pane beside the stream.
SIZES = [("thor-land", 538, 425), ("thor-port", 468, 500), ("iphone-port", 402, 780),
         ("iphone-land", 874, 360), ("iphone-pane", 375, 330)]
VIEWS = ["fly", "mis", "deck", "me", "all", "set"]

# What is wrong with the page as it is now: [] when it all fits.
PROBE = """() => {
  const bad = [], se = document.scrollingElement;
  if (se.scrollHeight > innerHeight + 0.5) bad.push('document scrolls down: ' + se.scrollHeight + ' > ' + innerHeight);
  if (se.scrollWidth > innerWidth + 0.5) bad.push('document scrolls across: ' + se.scrollWidth + ' > ' + innerWidth);
  const tab = document.querySelector('.tab.on');
  if (tab && (tab.scrollHeight > tab.clientHeight + 1 || tab.scrollWidth > tab.clientWidth + 1))
    bad.push('view spills: ' + tab.scrollHeight + 'x' + tab.scrollWidth + ' in ' + tab.clientHeight + 'x' + tab.clientWidth);
  const lay = document.querySelector('#layer.on .lbody > .keys');
  if (lay && (lay.scrollHeight > lay.clientHeight + 1)) bad.push('layer spills: ' + lay.scrollHeight + ' in ' + lay.clientHeight);
  const root = document.querySelector('#layer.on') || document.body;
  const walk = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  let small = 0, ex = '';
  for (let n = walk.nextNode(); n; n = walk.nextNode()) {
    const e = n.parentElement; if (!n.textContent.trim() || !e || e.closest('svg')) continue;
    if (!e.getClientRects().length) continue;
    const r = e.getBoundingClientRect(); if (r.width === 0 || r.bottom < 0 || r.top > innerHeight) continue;
    if (parseFloat(getComputedStyle(e).fontSize) < 11) { small++; ex = ex || (e.tagName + ' ' + n.textContent.trim().slice(0, 20)); }
  }
  if (small) bad.push(small + ' texts under 11 px, e.g. ' + ex);
  return bad;
}"""


# The strip's page buttons (not the arrows or EDIT), and a tap on one by its text (the page redraws
# its strip whenever it re-cuts the pages, so buttons are found afresh each time).
LABELS = """box => [...document.querySelectorAll(box + ' .sb:not(.tool)')].map(b => b.textContent).filter(t => t !== '\u25b2' && t !== '\u25bc')"""
TAP = """([box, text]) => { const b = [...document.querySelectorAll(box + ' .sb')].find(b => b.textContent === text && !b.disabled);
  if (b) b.click(); return !!b; }"""
# The deck page's mode sub-tabs (page ids, the host first), a tap on one, and whether the row of
# them spills: wider than the deck, or a label cut short.
SUBTABS = """() => [...document.querySelectorAll('#subtabs:not([hidden]) .st')].map(b => b.dataset.pid)"""
SUBTAP = """id => { const b = document.querySelector('#subtabs .st[data-pid="' + id + '"]'); if (b) b.click(); return !!b; }"""
SUBROW_SPILL = """() => { const r = document.querySelector('#subtabs:not([hidden])'); if (!r) return false;
  const W = r.getBoundingClientRect().right;
  return r.scrollWidth > r.clientWidth + 1 || [...r.children].some(b => b.scrollWidth > b.clientWidth + 1 || b.getBoundingClientRect().right > W + 1); }"""


def run(url, out=None, sizes=SIZES, log=print):
    """Returns a list of failures ("size view page: what"); saves screenshots to out if given."""
    from playwright.sync_api import sync_playwright
    fails = []
    shots = 0
    with sync_playwright() as p:
        browser = p.chromium.launch()
        for name, w, h in sizes:
            page = browser.new_page(viewport={"width": w, "height": h}, has_touch=True)
            page.add_init_script("localStorage.clear()")
            page.goto(url)
            page.wait_for_function("ACTIONS.length > 0 && document.querySelector('#all .gblk')", timeout=15000)
            page.wait_for_timeout(600)

            def check(what):
                nonlocal shots
                page.wait_for_timeout(120)
                for b in page.evaluate(PROBE):
                    fails.append("%s %s: %s" % (name, what, b))
                if out:
                    page.screenshot(path=os.path.join(out, "%s_%s.png" % (name, what.replace(" ", "_").replace("/", "-"))))
                    shots += 1

            def subtabs(what):
                """A deck page's mode sub-tabs, each tapped and checked, then back to the first."""
                tabs = page.evaluate(SUBTABS)
                for pid in tabs[1:]:
                    page.evaluate(SUBTAP, pid)
                    check("%s tab %s" % (what, pid))
                    if page.evaluate(SUBROW_SPILL):
                        fails.append("%s %s tab %s: the sub-tab row spills" % (name, what, pid))
                if len(tabs) > 1:
                    page.evaluate(SUBTAP, tabs[0])

            def strip_pages(view, box="#side"):
                """Every page on a strip: tap through them, with the arrows when there are more."""
                seen = set()
                while page.evaluate(TAP, [box, "\u25b2"]):          # start from the top
                    pass
                for _ in range(80):
                    todo = [t for t in page.evaluate(LABELS, box) if t not in seen]
                    if todo:
                        seen.add(todo[0])
                        page.evaluate(TAP, [box, todo[0]])
                        what = "%s %s" % (view, todo[0].replace("\n", " "))
                        check(what)
                        if view.startswith("deck"):
                            subtabs(what)
                    elif not page.evaluate(TAP, [box, "\u25bc"]):
                        break
                if not seen:
                    check(view)

            for v in VIEWS:
                page.evaluate("t => show(t)", v)
                strip_pages(v)
            # the deck while editing
            page.evaluate("show('deck')")
            page.evaluate("document.querySelector('#side .sb.tool').click()")
            strip_pages("deck-edit")
            page.evaluate("document.querySelector('#side .sb.tool').click()")
            # every hold layer, held open from its rail button
            for ly in page.evaluate("LAYER_IDS"):
                page.evaluate("id => { DECK.layers = LAYER_IDS.slice(); drawRail(); const b = document.querySelector('.rb[data-ly=' + id + ']'); openLayer(id, -1, b); }", ly)
                if page.evaluate(LABELS, "#layer .lside"):
                    strip_pages("layer " + ly, "#layer .lside")
                else:
                    check("layer " + ly)
                page.evaluate("closeLayer()")
            page.close()
            log("%s %dx%d checked" % (name, w, h))
        browser.close()
    return fails, shots


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("url")
    ap.add_argument("--out", help="folder for the screenshots")
    a = ap.parse_args()
    if a.out:
        os.makedirs(a.out, exist_ok=True)
    fails, shots = run(a.url, a.out)
    for f in fails:
        print("FAIL", f)
    print("%d problems, %d screenshots" % (len(fails), shots))
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
