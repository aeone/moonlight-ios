# WoW Forever companion helper (T3)

Read-only. Tails WoW Forever's `Logs/General.log`, reassembles the WCB1 documents DS Forever's
add-ons write there, and serves the **web companion** (the DS Forever-replacement bottom-screen UI)
for Instruments mode in the iOS fork — and for any browser. Writes nothing to the game folder.

## What the helper serves

| route | what |
|---|---|
| `/` | the companion page (`web/` next to the script): tabs **Map · Bags · Char · Acts · Quest · Info · Party · Social · Macro · Chat** (strip scrolls sideways; layout is responsive 340-700 px) |
| `/state.json` | merged snapshot: map (rich `collectMap` + the fast position tick with the movement trail `tr`), group-member dots (`grp`, converted world→map), `player`, `bags`, `equipped`, `actionbar` (`hud` layout + `hudS` state merged), `equipped` (slots list) + `equippedInfo`, `char` (who/stats/rep/skills/currency/sets/xp; the big `sx`/`str`/`grid` parts are dropped), quests (with id, desc, dist, rewards, turn-in, objectives) + `questMaps`, party + `partyInfo`, auras (with icons), chat (last 250 lines), `social` (parts `friends`/`guild`/`group`/... from WowCompanionSocial) + `socialAges`, dungeon |
| `/health` | JSON: log path, per-document age, `gameLive` / `loggedOut` — the app can show "helper not reachable / game not running / not logged in" instead of a blank pane |
| `/raw/<type>.json` | last raw document of a type (`full`, `character` incl. the deep `sx` stats tree, `pos`, `mapart`, `social` (merged parts), …) |
| `/icon/<fileDataID>.jpg` | spell/item icon (404 if unknown); the page falls back to a letter tile |
| `/packs/` | JSON list of the companion packs the helper has: `{"packs": [{id, title, game, version, draft, path}]}` |
| `/packs/<id>.json` | one companion pack as on disk (404 for an unknown id); `health.features` has `packs` when this works |
| `/xiv/state`, `/xiv/hotbars`, `/xiv/tree`, `POST /xiv/do` | FFXIV: passed on to the Anim Menu plugin on this PC's 127.0.0.1:18090 (only those routes; `/do` needs `X-Sys` + the helper key, the helper adds `X-Panel`; 503 JSON when the plugin is not running). `--xiv off` turns it off; `health.features` has `xiv` when on. Details: `companion-packs/SCHEMA.md`, "The FFXIV pass-through" |

The page's tabs, their order and labels, the fixed switches, texts and the action-bar tap come from
the WoW companion pack (`companion-packs/packs/wow.json`, format in `companion-packs/SCHEMA.md`). The
page fetches `packs/wow.json` from the helper with each `/health` poll and falls back to its bundled
copy `web/pack-wow.js`, so an older helper without `/packs/` still gets the full page. The helper
looks for packs in `companion-packs/packs/` next to `wow_helper.py`, then in the repo's
`../companion-packs/packs/`; `--packs DIR` puts another folder first. After editing a pack:
`python3 companion-packs/validate.py && python3 companion-packs/bundle.py` (the tests fail if the
bundled copy is stale).

Part-documents are merged: `full` per key and `full.actionbar` per `hud`/`hudS`; `character` per
`c` part. Live/logout state: a fresh `beat` (in-fight heartbeat) or fresh auras = live; a newest
`bye` with stale auras = logged out (the page dims itself and says so).

## On Freyia

Deploy the **whole `wow-helper/` folder** to `C:\Users\Ryielle\wow_helper\` (the page reads `web/`
from next to the script; a fallback page warns when `web/` is missing) and set the scheduled task
"WoW companion helper" action to `pythonw.exe C:\Users\Ryielle\wow_helper\wow_helper.py` — one-time
path change from the old one-file `C:\Users\Ryielle\wow_helper.py`. Firewall rule
"WoW companion helper 8744" (LocalSubnet, 100.64.0.0/10, 10.0.0.0/8). Address on Nyra:
`http://100.117.150.48:8744/`. The helper appends to `wow_helper.log` next to the script.

Companion packs: also copy the repo's **`companion-packs/` folder** into the helper folder, as
`C:\Users\Ryielle\wow_helper\companion-packs\` (so `companion-packs\packs\wow.json` sits next to
`wow_helper.py`). Without it `/packs/` lists nothing and the page uses its bundled copy.

Restart: kill python processes whose command line contains `wow_helper.py`, then
`Start-ScheduledTask -TaskName "WoW companion helper"` (ssh freyia is PowerShell, no `&`).

## Bridge contract (P2, not wired in the app yet)

Action-bar cells that carry a TapPad cell id are clickable and call
`window.bridge.tap(JSON.stringify({t:"castCell", row:<layerKey>, p:<pos>, cell:<cellId>, id:<spellId>, k:<kind>}))`
— the page never clicks the game itself; the app resolves cell → stream pixel (spec 4.2). Without
a bridge the taps are inert.

## Tabs

- **Bags**: Slots | Type switch (remembered in localStorage `wc.bagsort`; Type groups by `itype`, sorted by quality then name). Tapping an item shows ilvl, type, flags, stats and tip lines; equippable items (`equip` INVTYPE_*) are compared with the equipped item(s) of the matching slot(s) (rings/trinkets with both, one-hand weapons with main and off hand) with per-stat deltas and an ilvl delta, or 'nothing equipped'. Tapping an equipped item on Char shows its stats and tip.
- **Char / Acts / Info**: icon grids with quality borders and stack counts, tap an item for detail; actions show cooldown sweep, key label, usable/range tint.
- **Quest**: below 600 px a drill-down (zone list, quests in the zone, quest detail) with a Back button and a Quests > Zone > Quest breadcrumb; at 600 px and wider a side-by-side master/detail. `window.wcBack()` goes one level back (for a native back button).
- **Party**: members with class colour, level, role, power type, dead/offline; buffs cast on you by others. Says "not in a group" when alone.
- **Social**: Friends (incl. Battle.net) and Guild, online first, offline behind a toggle. Needs WowCompanionSocial; otherwise says to enable it and /reload.
- **Macro**: macro cells of the action-bar layers (tappable, same bridge contract) and keybound macro slots. Macro names exist only for hud cells; slots and bodies are not sent, which needs an add-on change.
- **Chat**: sub-tabs All / Whisper / Party (party+raid) / Guild (guild+officer) / Chan (channel, say, yell, emote, npc) / System (everything else, incl. unknown `ch`) / Combat (placeholder: not available from the add-ons). Sticks to the bottom unless scrolled up; "jump to latest" button.

## Testing offline (no WoW needed)

```
python3 tests/make_testlog.py /tmp/wc-test      # synthetic WCB1 log incl. social, whisper/party/guild chat, party, rich quests
python3 wow_helper.py --wow /tmp/wc-test --port 8755 --bind 127.0.0.1
python3 tests/ticker.py /tmp/wc-test            # optional: simulates walking + live hudS
```

## Not yet on the wire

Current HP/power are permanently secret on this client (not sent by the add-ons). Real map ART
tiles (`mapart` fileDataIDs → BLP extraction, DS Forever's CascLib route) and spell icons (icon
fileDataIDs) are future asset pipelines — the Map tab is a coordinate map and the Actions tab is
text-based until then. The panes need the add-ons enabled (spec 4.5 / P0).
