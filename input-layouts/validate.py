#!/usr/bin/env python3
"""Check input layouts against schema.json and the rules JSON Schema cannot say (SCHEMA.md).

  python3 input-layouts/validate.py              every layouts/*.json
  python3 input-layouts/validate.py FILE...      the files named

Standard library only. The JSON Schema part is companion-packs/validate.py's small interpreter.
Exit status 1 if any layout has a problem."""
import importlib.util
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SCHEMA_FILE = os.path.join(HERE, "schema.json")
LAYOUTS_DIR = os.path.join(HERE, "layouts")


def _packs_validator():
    # by path: both files are called validate.py
    spec = importlib.util.spec_from_file_location("companion_packs_validate",
                                                  os.path.join(ROOT, "companion-packs", "validate.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


schema_errors = _packs_validator().schema_errors

# The names SCHEMA.md lists. The apps keep their own copies (Limelight/Input/InputLayout.c,
# the Android app's InputLayout.java); wow-helper/tests/test_input_layouts.py checks the C one.
BUTTONS = ["a", "b", "x", "y", "up", "down", "left", "right", "lb", "rb", "lt", "rt", "ls", "rs",
           "start", "back", "guide", "paddle1", "paddle2", "paddle3", "paddle4", "touchpad", "misc"]
KEYS = {}
KEYS.update({chr(c): 0x41 + c - ord("a") for c in range(ord("a"), ord("z") + 1)})
KEYS.update({str(d): 0x30 + d for d in range(10)})
KEYS.update({f"f{i}": 0x6F + i for i in range(1, 13)})
KEYS.update({f"np_{d}": 0x60 + d for d in range(10)})
KEYS.update({
    "np_add": 0x6B, "np_subtract": 0x6D, "np_multiply": 0x6A, "np_divide": 0x6F, "np_period": 0x6E,
    "space": 0x20, "tab": 0x09, "enter": 0x0D, "escape": 0x1B, "backspace": 0x08,
    "up": 0x26, "down": 0x28, "left": 0x25, "right": 0x27,
    "home": 0x24, "end": 0x23, "pgup": 0x21, "pgdn": 0x22, "insert": 0x2D, "delete": 0x2E,
    "comma": 0xBC, "period": 0xBE, "slash": 0xBF, "semicolon": 0xBA, "apostrophe": 0xDE,
    "lbracket": 0xDB, "rbracket": 0xDD, "backslash": 0xDC, "minus": 0xBD, "equals": 0xBB, "grave": 0xC0,
    "capslock": 0x14, "pause": 0x13, "print": 0x2C, "scrolllock": 0x91,
    "lshift": 0xA0, "rshift": 0xA1, "lctrl": 0xA2, "rctrl": 0xA3, "lalt": 0xA4, "ralt": 0xA5,
    "lwin": 0x5B, "rwin": 0x5C,
})
MAX_KEYS = 4
DEVICES = ["thor", "iphone"]


def load_schema():
    with open(SCHEMA_FILE, encoding="utf-8") as fh:
        return json.load(fh)


def _binding_errors(where, b):
    errs = []
    if "pad" in b:
        parts = b["pad"].split("+")
        for p in parts:
            if p not in BUTTONS:
                errs.append(f"{where}.pad: {p!r} is not a button")
        if len(set(parts)) != len(parts):
            errs.append(f"{where}.pad: names a button twice")
    if "key" in b:
        parts = b["key"].split("+")
        for p in parts:
            if p not in KEYS:
                errs.append(f"{where}.key: {p!r} is not a key name")
        if len(parts) > MAX_KEYS:
            errs.append(f"{where}.key: at most {MAX_KEYS} keys at once")
        if len(set(parts)) != len(parts):
            errs.append(f"{where}.key: names a key twice")
    return errs


def _bindings(bs):
    return [(k, v) for k, v in (bs or {}).items() if k != "$comment"]


def semantic_errors(layout):
    """The rules SCHEMA.md states that the schema cannot."""
    errs = []
    for k, b in _bindings(layout.get("bindings")):
        errs += _binding_errors(f"bindings.{k}", b)
    devices = layout.get("devices", [])
    if len(set(devices)) != len(devices):
        errs.append("devices: names a device twice")
    layers = layout.get("layers", [])
    ids, holds = {}, {}
    for i, layer in enumerate(layers):
        where = f"layers[{i}]({layer.get('id')})"
        if layer["id"] in ids:
            errs.append(f"{where}: id {layer['id']!r} already used by layers[{ids[layer['id']]}]")
        ids.setdefault(layer["id"], i)
        h = layer["hold"]
        if h in holds:
            errs.append(f"{where}: {h} already holds layers[{holds[h]}]; a button holds one layer")
        holds.setdefault(h, i)
        for k, b in _bindings(layer.get("bindings")):
            errs += _binding_errors(f"{where}.bindings.{k}", b)
    for i, layer in enumerate(layers):
        where = f"layers[{i}]({layer.get('id')})"
        for k, _ in _bindings(layer.get("bindings")):
            if k in holds:
                errs.append(f"{where}.bindings.{k}: {k} holds a layer, so it is never pressed through one")
    for k, _ in _bindings(layout.get("bindings")):
        if k in holds:
            errs.append(f"bindings.{k}: {k} holds layer {layers[holds[k]]['id']!r}, so this binding never fires")
    return errs


def check_layout(layout, schema=None):
    schema = schema or load_schema()
    errs = schema_errors(layout, schema, schema, "layout")
    if not errs:
        errs = semantic_errors(layout)
    return errs


def check_file(path, schema=None):
    try:
        with open(path, encoding="utf-8") as fh:
            layout = json.load(fh)
    except (OSError, ValueError) as x:
        return [f"cannot read: {x}"]
    errs = check_layout(layout, schema)
    stem = os.path.splitext(os.path.basename(path))[0]
    if isinstance(layout, dict) and layout.get("id") != stem:
        errs.append(f"id {layout.get('id')!r} should match the file name {stem!r}")
    return errs


def layout_files():
    return sorted(os.path.join(LAYOUTS_DIR, f) for f in os.listdir(LAYOUTS_DIR) if f.endswith(".json"))


def main(argv):
    files = argv or layout_files()
    schema = load_schema()
    bad = 0
    for f in files:
        errs = check_file(f, schema)
        if errs:
            bad += 1
            print(f"{f}: {len(errs)} problem(s)")
            for x in errs:
                print("  " + x)
        else:
            print(f"{f}: ok")
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
