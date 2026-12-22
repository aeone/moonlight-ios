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
| `GET /sct/` | the touch page (`web/sct.html`): Flight, Mission, Deck, Me and All tabs, from 340 px to the Thor's 1080 px |
| `GET /sct/state.json` | `state()` |
| `GET /sct/actions` | `{actions: [...]}` (`?fresh` asks the game again) |
| `GET /sct/health` | `health()` |
| `POST /sct/action` | `{name, hold_ms?}` → `trigger()`. Needs `X-Sys: 1`, and `X-Helper-Key` when a key is set |

The page polls `state.json` every 200 ms (every 2 s when hidden). It lights each button from
telemetry (gear, lights, power, shields, doors, limiter, operator mode and the rest) and dims buttons
the game isn't offering. When there is no connection it dims itself and says why. It sends the key
from `window.HELPER_KEY`, or from `?key=` given once, which it then remembers.

- **Flight**: gauges for speed, boost and G; radar altitude, vertical speed, air density; shields
  per face (1, 2 or 4), heading, hull, hydrogen and quantum fuel; the ten annunciator lamps, the
  nine power switches and the IFCS settings; the weapon preset, each weapon's state and the decoy
  and noise counts. The proto has no ammo counts and no power levels, only on/off.
- **Mission**: the tracked contract (title, giver, current objective, objectives done of total,
  time left), quantum travel (state, destination, ETA, distance, spool, calibration, fuel), the
  location path with jurisdiction, armistice and CrimeStat, and the seat. The proto gives only
  the current objective, not the full list.
- **Deck**: pages of buttons, Stream Deck style, kept in the phone's `localStorage`
  (`sct.deck.v1`), never on the PC. Edit adds buttons from the game's action list, renames,
  reorders and removes them, and sets a hold time for holdable actions. A page can be tied to a
  seat role or a ship; "Follow seat" only changes which page is shown, never sends anything.
  Every button is one action. Self-destruct, eject and emergency exit are on no default page and
  take two taps to add.
- **Alerts**: a short flash at the screen edge (three pulses, under 3 Hz; a still glow with
  reduced motion) when a warning starts: incoming missile, hit, shields down, a shield face down,
  hull, oxygen or health low, downed, a major annunciator, CrimeStat up, hydrogen low (quantum
  fuel, proximity and boost critical are off by default). No sound or vibration. The gear button
  in the bar turns each one on or off (`sct.alerts.v1`). Alerts only light; they never send.

## Licence rules this follows (SDK LICENSE, `proto/SDK-LICENSE.txt`)

- §4: one tap sends one action. Telemetry only lights buttons; it never triggers anything. No
  macros, no automation. Self-destruct, eject and emergency exit are left off the default pages.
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
downed) to see the alert flashes.

Tests, from `wow-helper/`: `python -m unittest discover -s tests`. Without grpc the telemetry
tests skip and only the page checks run (`test_sct_page.py`); for all of them:
`PYTHONDONTWRITEBYTECODE=1 uv run --no-project --with grpcio --with protobuf python -m unittest discover -s tests`.

## Regenerating the stubs

`_pb/` is generated from `proto/sc/game/telemetry/v1/*.proto` (SDK 5.0.0,
github.com/cig-oss/starcitizen-sdk). It was generated with grpcio-tools 1.48.2, so it works with
protobuf 3.20 or newer:

```
python -m grpc_tools.protoc -Iproto --python_out=_gen --grpc_python_out=_gen proto/sc/game/telemetry/v1/*.proto
```

Then copy the three files from `_gen/sc/game/telemetry/v1/` into `_pb/`, and change
`from sc.game.telemetry.v1 import` to `from . import`. That keeps clear of trover's own `sc.py`.
