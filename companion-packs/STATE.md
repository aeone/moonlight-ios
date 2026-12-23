# Live state packs bind to

Each game's helper keeps its own field names; packs bind to them by path (SCHEMA.md). What is
common is a small header every game's state document starts with, so a renderer can draw "live /
waiting / logged out" and stale greying the same way for any game, plus stable meanings for the
fields below. A field is only renamed with a new pack schema; new fields may be added any time.

## Common header (every game)

| field | type | meaning |
|---|---|---|
| `game` | string | the pack's `game`: `wow`, `xiv` |
| `helper` | string | the helper's version |
| `live` | bool | the game is running, logged in and sending |
| `loggedOut` | bool | the game said goodbye (logged out or quit) |
| `ages` | {name: seconds} | how old each part of the state is; a renderer greys a part that is old |

## WoW: `GET /state.json` on the WoW helper (port 8744)

The helper builds this from the add-ons' messages (wow_helper.py, `snapshot()`). `game` and
`live` are new with packs (`live` is the same as the older `gameLive`, kept for the apps already
installed), as is `bags.used`.

| path | meaning | used by |
|---|---|---|
| `game`, `helper`, `live`, `loggedOut`, `ages.*` | header | status |
| `gameLive` | same as `live` (older name) | status |
| `player.name`, `.realm`, `.class`, `.level`, `.zone`, `.subzone`, `.money` (copper), `.hpMax`, `.powerMax` | the character | status, bags header, character |
| `map.mapID`, `.zone`, `.me` {x, y} (0–1), `.facing`, `.indoors`, `.inst`, `.fly`, `.corpse`, … | position and map pins | status, map |
| `mapAge`, `posAge` | seconds since the map / position update | status, map |
| `bags.free`, `.total`, `.used`, `.bags` [bag], `.items` [item] | bags | bags |
| `bagsAge` | seconds | bags |
| `equipped` [slot], `equippedInfo.ilvl`, `.ammo`, `.ammoNeeded` | equipment | character, bags compare |
| `char.st` (stats), `.cur` (currencies), `.who`, `.win` | the character window | character |
| `actionbar.slots`, `.page`, `.combat`, `.hud` | action-bar cells by layer | actions, macros |
| `buffs` [aura], `debuffs` [aura], `aurasAge` | auras | info |
| `party` [member], `partyInfo.grp` | the group | party |
| `quests` [quest], `questMaps`, `questFocus`, `questMax` | the quest log | quests |
| `chat` [line], `chatCan.guild`, `.party`, `.raid`, `.chans` | chat and where you can talk | chat |
| `social.friends`, `.guild`, `.group`, `socialAges` | friends and guild lists | social |

`GET /health` (mount `health`): `{"ok", "helper", "features": ["steam", "sc", "packs", "xiv", …]}`.
`packs` in `features` means the helper serves `/packs/`; `xiv`, that it passes `/xiv/...` on to Anim Menu.

The action-bar tap the WoW pack sends through the bridge is
`{"t": "castCell", "row", "p", "cell", "id", "k"}`, built from the tapped cell: `row` is the layer
key (`data.layers[].k`: `n`, `lt`, `rt`, `lr`, `fr`, `ho`, `sc`), `p` the bar page, `cell` the
position, `id` and `k` what is in it (`spell`, `item`, `macro`).

## FFXIV: Anim Menu plugin, `GET /state` on 127.0.0.1:18090

The plugin's own names (Panel.cs `State()`), as `xiv.json` binds them. When FFXIV is streamed from
Freyia the same documents come through the helper: `GET /xiv/state`, `/xiv/hotbars`, `/xiv/tree`
(SCHEMA.md, "The FFXIV pass-through"). `presets` (the preset names) is sent too.

| path | meaning |
|---|---|
| `cammy` | the Cammy plugin is loaded (free cam buttons) |
| `shortcuts` [{l, c}] | the user's shortcuts: label, command |
| `favs` [{l, s, a}], `recent` [{l, s, a}] | starred and recent animations: label, sub, alias (`play <a>`) |
| `gear` [{n, l, j}], `gearNow` | gear sets: number, name, job; the current one |
| `ui` [{g, l, id}] | the game's main-menu windows: category, label, id |
| `city`, `saved` | City Quiet on; how many settings differ from yours |
| `settings` [{n, l, v, min, max}] | the performance settings the panel can step |
| `fps` | game frames per second |
| `plugins` [{n, on, dev}] | Dalamud plugins |
| `GET /hotbars` → `bars` [{b, slots [{s, n, t}]}] | hotbars and their slots |

The FFXIV header (`game`, `live`, `ages`) is not sent by Anim Menu today: a renderer can treat
"`/state` answered" as live until it is.
