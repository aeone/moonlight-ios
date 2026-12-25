# sctelemetry: Star Citizen's Game Telemetry API, for trover's second screen

A Python module that talks to the official Game Telemetry service in Star Citizen Alpha 5.0 (the
API behind CIG's Telemetry StarDeck). It reads the live telemetry stream and sends the game's
actions. It also has a touch page for the phone's bottom screen. It runs on the PC that runs the
game (Freyia), either inside trover's helper (see `../WIRING.md`) or on its own.

## How it reaches the game

- The game hosts a gRPC service, `sc.game.telemetry.v1.GameTelemetryService`, on `127.0.0.1:2942`.
  It is off by default. Turn it on in Options > Comms, FOIP, VR & Head Tracking: **Game Telemetry**
  for readouts, plus **Game Telemetry Actions** for buttons. Keep the server on "Local Only": the
  phone reaches the helper over the tailnet and never reaches the game itself.
- Every call carries `authorization: Bearer <passphrase>`. The game writes the passphrase to
  `<channel>/USER/Client/0/Profiles/default/attributes.xml` (`GameTelemetryPassphrase`). The module
  reads it from the newest profile on each connect, so a regenerated passphrase is picked up when it
  reconnects. It never logs the passphrase or returns it from any route: `/sct/health` names only the
  file it came from. `--passphrase-file` (or `SCT_PASSPHRASE_FILE`) points at a file instead.
- It reconnects on its own (backoff from 1 s to 30 s), and gives a plain reason when it can't
  connect: game not running, telemetry off, wrong passphrase, too many tries.

## Interface

```python
import sctelemetry as sct
sct.start({"address": "127.0.0.1:2942"})   # optional keys: roots=[...], passphrase_file=...
sct.state()           # latest frame, as a dict (below)
sct.actions()         # [{name, category, holdable}] from ListTriggerableActions, cached 60 s
sct.trigger("v_lights")              # -> {ok, status, message}
sct.trigger("v_invoke_ping", 1000)   # hold_ms (0-10000), holdable actions only
sct.health()          # {connected, code, error, passphrase_from, frame_age_ms, game_state, ...}

# HTTP glue for a host server (trover's helper, or __main__.py):
sct.get(path)         # -> (bytes, content_type) or None, for GET /sct/...
sct.post(path, args)  # -> dict or None, for POST /sct/action {name, hold_ms}
```

`state()` returns `{connected, error, code, age_ms, seq, game, vehicle?, weapons?, actor?, turret?,
events}`. The sub-objects use the proto's field names (`vehicle.state.flight.instruments.speed`,
`actor.vitals.oxygen`, ...). Enum values stay in full (`VEHICLE_MASTER_MODE_SCM`). `events` holds the
last 20 events as `{n, t, type}`, where `n` counts up so the page can tell a new event from an old one.
`game_time_ms` is the frame's game clock (for a contract's time left). Contract details come once
per revision and are filled back in; they are dropped when no contract is tracked.

`trigger` statuses: `ok`, `unknown_action`, `map_inactive` (not in this seat), `rate_limited` (same
action within 200 ms, or a hold still running), `failed` (actions off in the game), `hold_not_allowed`,
`filtered` (menu or cutscene). The module checks the name against the game's list and checks hold
rules before it sends anything.

## Routes

| route | what |
|---|---|
| `GET /sct/` | the touch page (`web/sct.html`): Flight, Mission, Deck, Me and All tabs; no view scrolls, from the 375x330 pane beside the stream up |
| `GET /sct/state.json` | `state()` |
| `GET /sct/actions` | `{actions: [...]}` (`?fresh` asks the game again) |
| `GET /sct/health` | `health()` |
| `POST /sct/action` | `{name, hold_ms?}` → `trigger()`. Needs `X-Sys: 1`, and `X-Helper-Key` when a key is set |
| `POST /sys/input` | the helper's own route (`wow_helper.py` with `sysinput.py`, not this package): `{events: [...], release?}` for the trackpad layers. Same headers. 404 where there is no backend (not Windows) |

The page polls `state.json` every 200 ms (every 2 s when hidden). It lights each button from
telemetry (gear, lights, power, shields, doors, limiter, operator mode and the rest) and dims buttons
the game isn't offering. When there is no connection it dims itself and says why. It sends the key
from `window.HELPER_KEY`, or from `?key=` given once, which it then remembers.

- **Nothing scrolls**: each view is packed into pages that fit the screen. When a view has more
  than one page, a strip of page buttons down the right edge picks one (it mirrors the hold rail on
  the left; past what fits, its ▲ and ▼ move along the list). The deck's pages and its EDIT button
  are always on the strip. A grid of buttons too big for one page (an All category, a deck page, a
  hold layer) is cut into pages of as many buttons as fit, numbered 1/3, 2/3. Gauges and readouts
  scale with the screen; no text is smaller than 11 px. Picking a page only changes what is shown.
- **Flight**: gauges for speed, boost and G; altitude, radar altitude, vertical speed, air density; shields
  per face (1, 2 or 4), heading, hull, hydrogen and quantum fuel; the ten annunciator lamps, the
  nine power switches and the IFCS settings; the weapon preset, each weapon's state and the decoy
  and noise counts. The proto has no ammo counts and no power levels, only on/off.
  FPS and frame time come from `game.debug`, which the game sends only with
  `server.game.telemetry.debug.displayinfo=1` in `user.cfg`; without it the readout says "off"
  and the Mission tab says how to turn it on.
- **Readout styles**: speed, altitude, radar altitude, vertical speed, G, boost, hydrogen,
  quantum fuel, hull, shields and FPS can each show as the plain number, a 60 s history graph or
  a tape (a sliding scale with a bar for where the value is heading over the next 3 s). Tap a
  readout to cycle, or set each in the gear panel's Readouts list (`sct.ro.v1`). The history is
  kept in memory only, for the last 60 s.
- **Mission**: the tracked contract (title, giver, current objective, objectives done of total,
  time left), quantum travel (state, destination, ETA, distance, spool, calibration, fuel), the
  pilot's name, the location path with jurisdiction, armistice and CrimeStat, and the seat; a
  Game card with FPS, frame, thread and GPU times, VRAM, ping, packet loss and the server's frame
  rate and shard. The proto gives only the current objective, not the full list.
- **Deck**: pages of buttons, Stream Deck style, kept in the phone's `localStorage`
  (`sct.deck.v1`, now `{v: 3, pages, cur, host, follow, layers}`; a saved older deck keeps its
  pages and buttons and gains the new defaults it lacks, and its PILOT, SHIP and WEP pages gain
  their mode sub-tabs), never on the PC. Edit adds buttons from the game's action list,
  renames, reorders and removes them, and sets a hold time for holdable actions. Every button is
  one action. Self-destruct, eject and emergency exit are on no default page and layer, and take
  two taps to add.
- **Following what you're doing**: each page can "show for" an activity: pilot seat (PILOT), crew
  seat (SHIP), gunner seat (WEP), on foot or EVA (SELF), mining (MINE), salvage (SALV) or scanning
  (SCAN); IFCS is by hand only. With "Follow what I'm doing" on, the deck shows the page for the
  current activity (a ship-specific page first; a gunner with no WEP page falls back to crew, then
  pilot) once it has held for 1 s. A page picked by hand stays until the activity changes. It
  waits while the game menu is open, while dead or downed, and while the data is stale. It only
  changes which page is shown; it never sends anything.
- **Mode sub-tabs**: the game's operator modes are mutually exclusive, so a seat's page has a row
  of sub-tabs above its buttons, one per mode, each its own page of buttons that starts with the
  game's switch to that mode (`v_set_guns_mode` and so on). PILOT: PILOT (flight), GUNS, MSL
  (missiles), QT (quantum), SCAN, MINE, SALV. SHIP: SHIP, SCAN, MINE, SALV. WEP: WEP (turret),
  MINE, SALV, SCAN. The sub-tab for the mode in `actor.state.operator_mode` is marked with a
  green dot, and with following on it is shown once the mode has held for 1 s; one picked by hand
  stays until the mode changes, with the same waits as page following. A mode with no sub-tab on
  the seat's page shows a page of its own for that mode if there is one that is nobody's sub-tab
  (so a gunner in guns mode stays on WEP). Sub-tab pages are reached from their row, not the
  strip. The editor's MODES card picks a page's sub-tabs (up to 8). Picking a sub-tab only changes
  what is shown.
- **Hold layers**: buttons down the left edge (configured in the Deck editor's Hold layers card:
  which, and in what order). Hold one with a thumb and a layer covers the page; let go and the
  page is as it was. Emotes and PIT list the game's emote and player-choice actions, one tap one
  action. Trackpad: one finger moves the mouse (with acceleration), a tap clicks, two fingers
  scroll, a two-finger tap right-clicks. Interact holds F on the PC while the layer is up, with the
  trackpad, to point at an interaction and tap it. Input goes through `window.RGC2Input` (the
  Moonlight app's stream, while one runs) or else `POST /sys/input`, batched once per frame. F is
  let go on lifting, pointercancel, losing the pointer, blur, pagehide and the page being hidden;
  the helper also lets go of anything held 30 s without a refresh (the page refreshes every 5 s
  while held).
- **Banners and the dead tint**: ENTERED / LEFT a place (from the location path, held 0.5 s),
  ARRIVED when a quantum jump ends; the screen tints red with DEAD or DOWNED until respawn,
  health returns, or 30 s. No blinking with reduced motion.
- **Stale**: when no new frame has come for 5 s the page goes grey with a STALE pill, and
  history, banners and page following stop until it is fresh again.
- **Alerts**: a short flash at the screen edge (three pulses, under 3 Hz; a still glow with
  reduced motion) when a warning starts: incoming missile, hit, shields down, a shield face down,
  hull, oxygen or health low, downed, a major annunciator, CrimeStat up, hydrogen low (quantum
  fuel, proximity and boost critical are off by default). No sound or vibration. The gear button
  in the bar turns each one on or off (`sct.alerts.v1`). Alerts only light; they never send.

## Licence rules this follows (SDK LICENSE, `proto/SDK-LICENSE.txt`)

- §4: one tap sends one action. Telemetry only lights buttons; it never triggers anything. No
  macros, no automation. Self-destruct, eject and emergency exit are left off the default pages
  and every layer. Page following and banners are display only. Holding F while a layer is held
  is a held key, not a sequence.
- §5: telemetry stays on Ryi's own devices: the PC, and the phone over her tailnet. Nothing is
  stored, logged or sent to any other server.

## Run on its own

```
python -m sctelemetry --port 8745 [--bind 0.0.0.0] [--game 127.0.0.1:2942] [--key-file helper.key]
```

Needs `grpcio` and `protobuf` 3.20 or newer (Freyia has grpcio 1.51.3 and protobuf 3.20.1).

## Without the game

`python tests/mock_game.py --port 2942 --passphrase test123` (from `wow-helper/`) stands in for the
game: a Cutlass Black with actions that change its state, the same auth, rate limit, hold and menu
rules. `--demo` adds a 40 s loop of warnings (missile, hit, a shield face down, low oxygen,
downed) to see the alert flashes, and a 120 s loop through the activities: flying, a quantum jump
that arrives at ArcCorp, mining, salvage, scanning, the crew and gunner seats, on foot, EVA, a
death and respawn, with place changes for the banners. `--debug` sends `game.debug` frame stats
(`--demo` turns it on), and `--seat pilot|crew|gunner|foot|eva` sets the starting seat.

Tests, from `wow-helper/`: `python -m unittest discover -s tests`. Without grpc the telemetry
tests skip and only the page checks run (`test_sct_page.py`); for all of them:
`PYTHONDONTWRITEBYTECODE=1 uv run --no-project --with grpcio --with protobuf python -m unittest discover -s tests`.
`tests/test_sct_fit.py` also needs playwright and its Chromium (add `--with playwright`): it opens
the page against the demo mock at the Thor (538x425, 468x500), the iPhone companion (402x780,
874x360) and the pane beside the stream (375x330), and checks that no view, strip page, deck page
or sub-tab (also in edit mode) or hold layer scrolls or has text under 11 px. `tests/test_sct_modes.py`
needs only playwright: it runs the page on made-up telemetry (`tests/sct_fake.py`) and checks the
sub-tab following, the hand pick, deck migration and that the sub-tab row fits. To see it, with the mock and helper running:
`uv run --no-project --with playwright python tests/sct_fit.py http://127.0.0.1:8745/sct/ --out /tmp/sct-fit`
saves a screenshot of each.

## Regenerating the stubs

`_pb/` is generated from `proto/sc/game/telemetry/v1/*.proto` (SDK 5.0.0,
github.com/cig-oss/starcitizen-sdk). It was generated with grpcio-tools 1.48.2, so it works with
protobuf 3.20 or newer:

```
python -m grpc_tools.protoc -Iproto --python_out=_gen --grpc_python_out=_gen proto/sc/game/telemetry/v1/*.proto
```

Then copy the three files from `_gen/sc/game/telemetry/v1/` into `_pb/`, and change
`from sc.game.telemetry.v1 import` to `from . import`. That keeps clear of trover's own `sc.py`.
