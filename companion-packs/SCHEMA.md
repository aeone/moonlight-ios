# Companion packs, schema 1

A pack is one JSON file that says what a game's companion shows: its pages (tabs), what is on each
page, what each control does and which live-state field each readout shows. Each app draws a pack
with its own renderer: the WoW web page (wow-helper/web/app.js, inside the Thor and iPhone apps) and,
later, Overryide's native Java panel. The pack is the single source of truth for the parts every
renderer must agree on; drawing is each renderer's business.

Files:

- `packs/<id>.json`: one pack per game. The file name is the pack's `id`.
- `schema.json`: the same rules as a JSON Schema (2020-12), for editors and other tools.
- `validate.py`: checks every pack (stdlib, no installs): `python3 companion-packs/validate.py [file…]`.
- `bundle.py`: writes the WoW page's offline copy, `wow-helper/web/pack-wow.js`.
  `python3 companion-packs/bundle.py --check` fails when that copy is stale.
- `STATE.md`: the live-state shape packs bind to. `OVERRYIDE.md`: notes for a native renderer.

After editing a pack: `python3 companion-packs/validate.py && python3 companion-packs/bundle.py`.

## Where a renderer gets the pack

1. Live, from the helper on the machine that runs the game: `GET /packs/<id>.json` (port 8744 on
   Freyia; open to GET like every other helper page). `GET /packs/` lists the packs there:
   `{"packs": [{"id", "title", "game", "version", "draft", "path"}]}`.
2. Otherwise its bundled copy (shipped inside the app or page). A renderer keeps showing the last
   pack it had while the helper is away, and re-reads the live one now and then (the WoW page: with
   every `/health` poll, every 10 s). A changed pack is drawn at once; the open page stays open if
   it still exists.

`version` is free text that changes with each edit (the date and a counter: `2026-12-23.1`).
`draft: true` marks a pack no renderer should offer yet.

## The pack

```
{ "schema": 1, "id": "wow", "title": "WoW companion", "game": "wow", "version": "2026-12-23.1",
  "draft": false,                     // optional
  "state":  { … },                    // where live state comes from
  "grid":   {"cols": 7, "rows": 6},   // optional: the page grid, default 7 × 6
  "status": <section>,                // optional: a strip shown above every page
  "pages":  [<page>, …],              // in tab order
  "data":   { … } }                   // optional: free data for the pack's own views
```

Names (`id`, `game`, page ids) are lowercase `a-z 0-9 -`, up to 40 characters. Anything not listed
here is an error (a typo is caught, not ignored), except `"$comment"`, allowed on the pack, pages
and sections and ignored by renderers.

### state

```
"state": { "base": "", "local": null,
           "endpoints": [ {"mount": "", "path": "state.json", "everyMs": 1000},
                          {"mount": "health", "path": "health", "everyMs": 10000} ] }
```

- `base`: where on the stream host's helper the endpoints hang off (`""` for WoW, which the helper
  serves itself; `"xiv/"` for FFXIV, which the helper passes on to the Anim Menu plugin: see
  "The FFXIV pass-through" below).
- `local`: the base URL when the game runs on the same device (Overryide with FFXIV on Thor:
  `http://127.0.0.1:18090/`), or `null` when the game is only ever streamed.
- `endpoints`: JSON documents to poll. `mount` is the name bindings use for that document (`""`:
  the root, so `player.level`; `"health"`: `health.features`). `everyMs: 0` means fetch on demand
  (when a page that needs it opens).

### page

```
{ "id": "bags", "label": "Bags", "icon": "backpack", "overflow": "scroll", "grid": {…}, "sections": [<section>, …] }
```

- `label`: the tab's text, at most 14 characters.
- `icon`: a Material Symbols name (`map`, `bolt`). A renderer may ignore it.
- `overflow`: `"scroll"` (taller content scrolls) or `"page"` (must fit the grid; the validator
  counts rows). Default `"page"`.
- `only`: for some renderers only (below).

### section

Three kinds. Every kind may have `"if": <cond>` (drawn only when true) and `"only"` (below).

- `{"kind": "grid", "title"?, "cols"?, "rows"?, "items": [<widget>…], "repeat"?: <repeat>}`:
  widgets in cells, left to right, top to bottom; `cols` defaults to the pack grid's.
- `{"kind": "row", "items": [<widget>…]}`: one line of widgets (a header with a title, a switch
  and a readout; a note).
- `{"kind": "view", "view": "wow.bags", "rows"?, "controls"?: [...], "params"?: {…}}`: a block the
  renderer draws with its own code. See "Views" below.

`repeat` makes one widget per element of a list in the state:
`{"each": "shortcuts", "max": 14, "item": <widget>}`. Inside `item`, `.x` paths read the element.

`rows` is how many grid rows a section takes (for `overflow: "page"` checks and layout).

### widget

All widgets may have `"if": <cond>`, `"span": [cols, rows]` and `"only"` (below).

| `w` | fields | draws |
|---|---|---|
| `button` | `label`, `sub`?, `icon`?, `tone`?, `on`?, `enabled`?, `action`, `actionOn`? | a tile; `on` (a cond) lights it, and then `actionOn` runs instead of `action` if given; `enabled` false greys it and tapping does nothing |
| `readout` | `label`?, `bind`? + `format`?, or `text`?, `tone`? | a label and a value |
| `bar` | `label`?, `value`, `max` (paths), `color`? (`#rrggbb`) | a filled bar |
| `text` | `text`, `style`? (`plain`, `title`, `note`, `empty`, `hint`) | words |
| `segmented` | `ui`, `options` [{`v`, `label`}], `default`?, `persist`?, `style`? (`seg`, `subs`), `resetScroll`? | a one-of switch that sets UI value `ui` |
| `stepper` | `label`, `bind`, `min`?, `max`?, `action` | − value +; the action gets the new value as `.value` |

`tone`: `normal`, `on`, `warn`, `dim`, `fav`, `folder`. Each renderer picks its own colours.

A `segmented` switch's choice is a UI value: page-local state named by `ui` (a key: letters, digits,
`_`). `persist` names where to keep it across launches (the web page uses it as its localStorage
key, so the old page's saved choice is kept). `style: "subs"` draws it as the full-width sub-tab row
some pages have. A view reads UI values through its `params` (WoW's bags view: `"sortUi": "bagsort"`).

### bindings, templates, conditions

- A path is dot-separated: `player.money`, `bags.items.0.name`. The first part picks the document:
  a mount name (`health.features`), `ui.<key>` (a UI value), otherwise the root endpoint.
  `.name` reads the current repeated element; `.` is the element itself.
- A template is text with `{path}` or `{path|format}` inside: `"Bags {bags.used}/{bags.total}"`.
  A missing value is empty. Formats: `text`, `int` (thousands separators), `fixed1`, `pct` (0.5 →
  50%), `coords` (0.4512 → 45.1), `money` (copper → `12g 3s 4c`), `duration` (seconds → `1h 2m`),
  `onoff` (true → `on`, false → `off`; a missing value is still empty).
- In an action, a field that is exactly one `{path}` keeps the value's type (a number stays a
  number); other strings are templates.
- A cond is `"path"` (true when the value is truthy; an empty list is false), `"!path"`, or
  `{"bind": path, "eq": value}` (loose equality, so `"3"` equals `3`; `eq` may be a template).

### action

| `do` | fields | effect |
|---|---|---|
| `key` | `keys`, `holdMs`? | send a key chord into the game: `"M"`, `"ctrl+shift+F5"`, `"Escape"`, `"Num4"` |
| `helper` | `path`, `method`? (POST default), `body`? | call the helper; POSTs carry the helper's usual headers (WoW: `X-Sys: 1`, `X-Helper-Key`) |
| `bridge` | `tap` {`t`, …} | hand a message to the host app's bridge (WoW: `castCell`, which the app turns into the gamepad chord for that action-bar cell) |
| `page` | `page` | open another page of this pack |
| `ui` | `set` {key: value} | set UI values |
| `device` | `op`, `args`? {…} | something the device itself does, not the game (below) |

A `helper` action's `path` is relative to where the pack's state comes from: `state.local` when the
game runs on this device, otherwise the stream host's helper plus `state.base`. So XIV's
`{"do": "helper", "path": "do"}` is `POST http://127.0.0.1:18090/do` on the Thor with FFXIV there,
and `POST http://<freyia>:8744/xiv/do` when FFXIV is streamed from Freyia. Each target wants its
own headers: Anim Menu wants `X-Panel: 1`; the helper wants `X-Sys: 1` and, when it has a key,
`X-Helper-Key` (it adds `X-Panel` itself on the way through).

The validator checks that `page` actions name a page that exists, that `keys` is a chord it
understands, that templates have balanced braces and known formats, that a `segmented` `ui`
key is not used by two switches, and the `only` rules below.

### For some renderers only: `only` and `do: device`

`"only": [<renderer>, …]` on a page, a section (of any kind, also `status`) or a widget means only
those renderers draw it; every other renderer skips it and everything inside it, as if it were not
in the pack. Without `only`, every renderer draws it. The renderers:

| renderer | what |
|---|---|
| `web` | RGC2's companion page, `wow-helper/web/app.js` (in the Moonlight fork on the Thor and the iPhone, and any browser) |
| `overryide` | Overryide's native panel (PanelService) on the Thor |

`only` names renderers, not devices: the web page runs on the Thor too. A new renderer gets a name
here and in `schema.json` (`$defs.renderer`), so a typo in `only` is caught.

`{"do": "device", "op": "fastCore"}` is an action for the device the renderer runs on, not the game
(XIV: `fastCore`, Overryide's core placement for the game, Thor.placer; `copyLogs`, Dalamud's logs
to Download, Thor.copyDalamudLogs). `op` is a key the renderer knows; `args` is free data for it.
A device button's on/off look and its sub may come from the renderer's own settings (Fast core's
is Overryide's), not the game state. A renderer hides a widget whose `action` or `actionOn` is a
device action it does not handle, so a device button never shows as a dead tile.

The validator also checks:

- a `device` action sits inside something marked `only` (on the widget, its section or its page);
- an `only` list names no renderer twice, and an `only` inside another leaves at least one renderer
  (`["web"]` inside `["overryide"]` is drawn by no one);
- a `page` action goes to a page every renderer that draws the button also draws (a button for
  everyone that opens an Overryide-only page is an error: mark the button `only` too).

## Views

A view is a block too particular to describe with widgets: a map canvas, a bag grid with item
detail. The pack names it (`<game>.<name>`), says where it goes and how many rows it takes, gives it
`params` (fixed data the old code had built in: labels, sort orders, notes, what a tap sends) and
lists its `controls`: the names of the taps it handles, so a test can check none went missing. A
renderer that does not know a view draws a short "this companion page cannot show X yet" line
instead, so a pack can be ahead of a renderer without breaking it.

Fixed data shared by several views goes in the pack's `data` (WoW: `data.layers`, the action-bar
layer names).

## Renderer-specific (not in the pack)

These are each renderer's own code and stay out of the format on purpose:

- the status strip (`wow.status`): zone and coordinates, badges, live / waiting / logged out, the
  "not reachable" banner, dimming stale data;
- the map canvas (`wow.map`): tiles, pins, pan and zoom;
- the bag grid and item detail with compare-to-equipped (`wow.bags`);
- the character panel: equipment slots, stats, collections (`wow.character`);
- action-bar layers and cells with icons, cooldowns and charges (`wow.actions`, `wow.macros`);
- the quest drill-down: zones, quest, objectives, back (`wow.quests`);
- aura lists with dispel borders (`wow.auras`), party frames (`wow.party`), friends and guild lists
  (`wow.social`);
- the chat log: unread counts, channel colours, "stick to the bottom" scrolling (`wow.chat`);
- the look: palette, fonts, tile size, icons, light / dark;
- the host bridge: how `key` and `bridge` actions reach the game (the Moonlight fork's gamepad and
  keyboard injection; Overryide's own HTTP calls);
- persistence of UI values, scroll positions and long-press pins;
- gestures: long press, swipe between pages.

A view is the escape hatch, not the norm: when a view's content is a plain list of tiles, prefer a
`grid` with `repeat` (XIV's Outfits page is one).

## The FFXIV pass-through

The Anim Menu plugin listens only on its own PC's 127.0.0.1:18090. When FFXIV is streamed from
Freyia, the helper there (port 8744) passes `/xiv/...` on to it, so a renderer on another device
reaches the plugin with `state.base: "xiv/"`. Only the plugin's own routes go through:

| helper | plugin | auth |
|---|---|---|
| `GET /xiv/state` | `GET /state` | none (reads are open, like every helper page) |
| `GET /xiv/hotbars` | `GET /hotbars` | none |
| `GET /xiv/tree?path=&page=&size=` | `GET /tree` (only those three query keys go on) | none |
| `POST /xiv/do` (the command as the raw body, at most 1024 bytes) | `POST /do` with `X-Panel: 1` | `X-Sys: 1` and `X-Helper-Key` when the helper has a key, as for its other actions |

The plugin's answer comes back as it is (status, type, body: `/do` answers `ok` or why not, as
text). Any other `/xiv/` path is a 404 JSON naming the routes. A plugin that is not running or
answers too slowly (3 s) gives `503 {"ok": false, "xiv": "down", "error": "…"}`; a body over the
cap is a 413 and never reaches the plugin. `health.features` has `xiv` when the pass-through is on
(the default; `wow_helper.py --xiv off` turns it off, `--xiv 127.0.0.1:PORT` points it elsewhere on
the same PC).
