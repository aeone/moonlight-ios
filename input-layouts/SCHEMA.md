# Input layouts

An input layout remaps the pad in the Moonlight client, before pad input goes into the stream:
the host (Apollo on Freyia) only ever sees the result. It is the Steam Input idea, done on the
phone or the Thor, so it works for any game and any host.

Phase 1 (this): button to button, button to keyboard key or mouse button, hold layers, and a
per-device choice. Later phases are sketched under "Kept for later"; nothing below them is built.

- `layouts/*.json`: the layouts. Each app ships them bundled: the iOS app as the `layouts` folder
  in its bundle (an Xcode folder reference to this folder), the Android app as
  `app/src/main/assets/input-layouts/` (a copy: copy a layout there when it changes).
- `schema.json`: the JSON Schema. `validate.py` checks it and the rules below that a schema
  cannot say: `python3 input-layouts/validate.py` (every layout) or `... FILE...`.
- `tests/test_engine.c`: the iOS mapping step's tests. `wow-helper/tests/test_input_layouts.py`
  builds and runs them, and checks every layout, so `tools/check.sh` covers both.

## A layout

```json
{
  "schema": 1,
  "id": "example",
  "title": "Example: A/B swapped, LB for hotkeys",
  "version": "2026-12-25.1",
  "devices": ["thor"],
  "bindings": {
    "a": {"pad": "b"},
    "back": {"key": "m"},
    "rs": {"mouse": "left"},
    "guide": {"none": true}
  },
  "layers": [
    {"id": "hotkeys", "label": "Hotkeys", "hold": "lb",
     "bindings": {"a": {"key": "1"}, "up": {"key": "lctrl+1"}, "rt": {"mouse": "left"}}}
  ]
}
```

| Field | | |
|---|---|---|
| `schema` | required | `1` |
| `id` | required | lowercase words joined by hyphens, at most 40; the file is `<id>.json` |
| `title` | required | what the setting shows, at most 60 |
| `version` | required | free text; a date like `2026-12-25.1` is the habit |
| `devices` | optional | `"thor"`, `"iphone"` or both. Left out: every device. A layout offered on a device lists it here or leaves the field out |
| `draft` | optional | `true` hides the layout from both apps |
| `bindings` | optional | the base layer: button name to binding. A button not named passes through as itself |
| `layers` | optional | at most 8 hold layers, below |
| `$comment` | optional | anywhere a note is wanted |

### Buttons

`a b x y`, `up down left right`, `lb rb`, `lt rt` (the triggers), `ls rs` (stick clicks),
`start back guide`, `paddle1`…`paddle4`, `touchpad`, `misc`. The sticks themselves pass through
unchanged in phase 1.

### Bindings

Each binding is an object with exactly one of:

- `{"pad": "b"}`: press another button instead. `"lb+rb"` presses several at once. A trigger
  named here is pressed fully.
- `{"key": "f"}`: a key on the host's keyboard. `"lctrl+f"` holds Ctrl as well (up to 4 keys,
  pressed in order, let go in reverse). Names: `a`…`z`, `0`…`9`, `f1`…`f12`, `np_0`…`np_9`,
  `np_add np_subtract np_multiply np_divide np_period`, `space tab enter escape backspace`,
  `up down left right home end pgup pgdn insert delete`,
  `comma period slash semicolon apostrophe lbracket rbracket backslash minus equals grave`,
  `capslock pause print scrolllock`, `lshift rshift lctrl rctrl lalt ralt lwin rwin`
  (the Star Citizen bridge's names, plus the Windows keys).
- `{"mouse": "left"}`: a mouse button: `left middle right x1 x2`.
- `{"none": true}`: the button does nothing.

### Layers

`{"id": "hotkeys", "label": "Hotkeys", "hold": "lb", "bindings": {...}}`: while `hold` is held,
the layer's bindings replace the base's. A button the layer does not name keeps its base binding.
`label` (at most 24) is for a later on-screen hint; `id` is unique in the layout.

Rules `validate.py` checks: names are real; a button holds at most one layer; a hold button is
not bound in the base or in any layer (it is never pressed through one); no name twice in a
`pad` or `key` combo; no device twice.

## How a layout acts

The same in both apps (iOS `Limelight/Input/InputLayout.c`, Android
`com.limelight.binding.input.layout.InputLayout`; keep the two in step):

- **No layout chosen: input passes through unchanged**, bit for bit.
- A hold button sends nothing itself. While held, its layer is on; with two held, the one pressed
  last wins, and letting it go goes back to the other.
- A button does what the layer on *at the moment it was pressed* says, until it is let go: let go
  of the hold first and the button still lets go of the key it pressed. A hold and a button
  pressed in the same instant count as the hold first.
- Two buttons on one key: the key goes down with the first and up with the last.
- Triggers: a trigger counts as pressed from 64 of 255. Where the layer on leaves it unbound, it
  stays analog (the raw value goes through). Bound, it is digital: 255 when it is pressed as a
  pad button, else 0. A trigger that holds a layer sends nothing.
- Choosing another layout (or none) lets go of every key and mouse button the old one held. So
  does the end of the stream.
- Per controller: each controller number keeps its own state.

## Choosing a layout

One setting per app, holding the layout's `id` (empty: none):

- **iOS**: the companion's Settings tab, "Input layout", lists the bundled layouts for `iphone`
  plus "Off". Stored in NSUserDefaults `InputLayout`; it applies at once, mid-stream too.
- **Android (Thor)**: Settings, gamepad section, "Input layout" (preference `input_layout`),
  listing the bundled layouts for `thor` plus "Off". It applies from the next stream.

## Kept for later

Not built, and not accepted by schema 1 (a layout using them would fail validation, so they can
be added without old layouts meaning something else). The intended shapes:

- **Tap versus hold**: `{"tap": <binding>, "hold": <binding>, "ms": 200}` as a binding.
- **Turbo**: `"turbo": 15` (presses a second) beside `pad`/`key`/`mouse`.
- **Chords**: a top-level `"chords": [{"buttons": "lb+rb", "do": <binding>}]`.
- **Toggle layers**: `"toggle": "back"` on a layer, beside or instead of `hold`.
- **Sticks**: `"sticks": {"left": {"as": "wasd" | "mouse" | "dpad" | "swap"}}`.
- **Gyro**: `"gyro": {"as": "mouse" | "rs", "while": <button>}`.
- **Radial menus**: `"radial": [{"stick": "rs", "while": <button>, "items": [<binding>...]}]`.

Each of these changes `schema` to 2 only if it changes what schema 1 fields mean; adding a new
field does not.
