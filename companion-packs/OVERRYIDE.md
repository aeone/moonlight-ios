# Companion packs in Overryide (for RGC9's agent)

RGC2 (the Moonlight fork and the WoW helper) now draws its WoW companion from a pack,
`packs/wow.json`, described in SCHEMA.md. The idea is that Overryide's Game tab can do the same, so
a game's companion is written once and drawn natively by PanelService and as a web page by the
RGC2 apps. Nothing in Overryide has changed; this note says what adopting it would take. Phase 1
is the format and the WoW page; whether and when Overryide adopts it is yours and Ryi's call.

## What a native renderer implements

Small on purpose: a pack is pages of sections of widgets, all of which PanelService already draws
in its own way (the `Board` grid of tiles).

1. Parse the pack (org.json is enough). Ignore `$comment`. Skip a pack with `draft: true` unless
   told otherwise, and a page or view it does not know (draw a one-line "cannot show X yet").
   Skip any page, section or widget whose `only` does not list `overryide` (SCHEMA.md, "For some
   renderers only"); without `only`, draw it.
2. Pages become Game sub-tabs, in order, with `label` (the `GSUBS` list today).
3. Sections, top to bottom, on the 7 × 6 board:
   - `grid`: its `items` then, if `repeat`, one widget per element of `state[each]` (up to `max`),
     filling cells left to right; `title` is the group label (`b.group(...)` today).
   - `row`: one line across the board.
   - `view`: your own code, by name (`xiv.hotbars`, `xiv.mainmenu`, `xiv.anims`,
     `xiv.favourites`), with its `params`.
4. Widgets: `button` (tile: label, sub, tone → ACT / ON / WARN / FAV / FOLDER / CARD; `on` lights it,
   `enabled` false makes it a CARD with no click), `readout` (`fact(...)`), `text` (`label(...)`),
   `segmented` (a row of `centred` chips), `stepper` (your `stepper(...)`), `bar`.
5. Paths and templates (SCHEMA.md, "bindings"): split on `.`, walk the JSONObject / JSONArray;
   `{path}` in strings; `.x` for the repeated element. About 40 lines of Java.
6. Actions:
   - `helper` → `http("POST", "/" + path, body)` (your `run(cmd)` is exactly `helper` with
     `path: "do"`: POST /do with X-Panel: 1 and the command as the body);
   - `page` → `enterGameSub(page)`;
   - `ui` → your prefs / fields;
   - `device` → your own code by `op`: `fastCore` (Thor.placer, lit and worded from your `placer`
     pref, as the Fast core tile is now), `copyLogs` (Thor.copyDalamudLogs). Hide a device button
     whose `op` you do not know;
   - `key` and `bridge`: not needed for FFXIV through Anim Menu (they are how the Moonlight fork
     reaches a streamed game); ignore them, or map `key` to Thor key injection later.
7. Long-press pinning stays yours (renderer-specific); a tile's pin key can be its action body.

## Where the pack comes from

- Bundled: copy `packs/xiv.json` into the APK (assets/) at build time; that is the offline copy
  and the one used when FFXIV runs on the Thor itself (state from `state.local`,
  `http://127.0.0.1:18090/`).
- Live, when the game is streamed from Freyia: the helper there serves
  `http://<freyia>:8744/packs/xiv.json` (`/packs/` lists what it has). Use it when it answers and
  its `version` differs from the bundled one; keep the bundled copy otherwise.
- The live state when streamed: Anim Menu listens on Freyia's 127.0.0.1, which the Thor cannot
  reach, so the helper passes `/xiv/state`, `/xiv/hotbars`, `/xiv/tree` and `POST /xiv/do` on to it
  (`state.base: "xiv/"`; SCHEMA.md, "The FFXIV pass-through"). Reads are open; `/xiv/do` wants
  `X-Sys: 1` and `X-Helper-Key` (the "Freyia helper key"), not `X-Panel`, which the helper adds. A
  `503 {"xiv": "down"}` means the plugin is not running there; `health.features` has `xiv` when the
  helper passes it on.

## xiv.json (`packs/xiv.json`)

Written from PanelService.java's Game tab (`GSUBS`) and checked against Anim Menu's Panel.cs (the
commands `/do` accepts and the `/state` fields); it validates and is no longer a draft. No renderer
draws it yet: the RGC2 web page has no `xiv.*` views, and Overryide has not adopted packs.

| page | content |
|---|---|
| Dashboard | Quick: Stop, Hide HUD, Show HUD, Free cam (enabled: `cammy`), Group pose, Anim menu, Outfits (page); Shortcuts: repeat over `shortcuts` (`{.c}` as the command); view `xiv.favourites` (your pins, then `favs`) |
| Actions | view `xiv.hotbars` (GET /hotbars, one bar at a time, tap = `hotbar <b> <s>`) |
| UI | view `xiv.mainmenu` (`state.ui` categories then windows, paged; tap = `main <id>`; Log Out / Exit Game warn) |
| Anim | view `xiv.anims` (GET /tree browse, Top / Back / ★ Favs; tap = `play <a>`, hold = `fav <a>`) |
| Outfits | grid repeating `gear`: `/gearset change <n>`, lit when `.n` equals `gearNow` |
| Performance | Presets City / Raid / Chill, City Quiet (on: `city`, with `actionOn` to turn it off), Restore mine, List, Fast core (`only: ["overryide"]`, `do: device`, `op: fastCore`); Game fps; steppers repeating `settings` (`/anim cfg <n> <value>`) |
| Settings | Game & camera (Anim Menu, Cammy, Cam slower / faster, System config, Character config, HUD layout); Dalamud (Plugins, settings, log, Dev menu, Copy logs (`only: ["overryide"]`, `op: copyLogs`)); `plugins` as readouts |

Left out: the "XIV ▾" game picker, which becomes the list of packs.

## Decided (Ryi, 2026-12-23)

- Streaming FFXIV from Freyia: yes, the Freyia helper passes Anim Menu through under `/xiv/`, with
  the helper's action auth on `POST /xiv/do` (above, and SCHEMA.md).
- Device-only buttons: yes, in the pack, as `only: ["overryide"]` with `do: "device"`; other
  renderers skip them. Fast core and Copy logs are back in xiv.json that way.

## Open questions

- Should Anim Menu send the common header (`game`, `live`, `ages`, STATE.md)?
- Pins: keep them per device (as now) or let a pack carry default favourites?
