#!/usr/bin/env python3
"""Check companion packs against schema.json and the rules JSON Schema cannot say (SCHEMA.md).

  python3 companion-packs/validate.py              every packs/*.json
  python3 companion-packs/validate.py FILE...      the files named

Standard library only (tools/check.sh runs it with the system python3): a small JSON Schema
interpreter for the keywords schema.json uses (type, const, enum, required, properties,
additionalProperties, items, minItems, maxItems, minLength, maxLength, pattern, minimum, maximum,
$ref to #/$defs/..., oneOf). Exit status 1 if any pack has a problem."""
import json
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
SCHEMA_FILE = os.path.join(HERE, "schema.json")
PACKS_DIR = os.path.join(HERE, "packs")

_TYPES = {
    "object": lambda v: isinstance(v, dict),
    "array": lambda v: isinstance(v, list),
    "string": lambda v: isinstance(v, str),
    "integer": lambda v: isinstance(v, int) and not isinstance(v, bool),
    "number": lambda v: isinstance(v, (int, float)) and not isinstance(v, bool),
    "boolean": lambda v: isinstance(v, bool),
    "null": lambda v: v is None,
}


def load_schema():
    with open(SCHEMA_FILE, encoding="utf-8") as fh:
        return json.load(fh)


def _resolve(root, ref):
    if not ref.startswith("#/"):
        raise ValueError("only local $ref is supported: " + ref)
    node = root
    for part in ref[2:].split("/"):
        node = node[part]
    return node


def schema_errors(value, schema, root, where="pack"):
    """Every way `value` breaks `schema`, as "where: what" strings (empty when it fits)."""
    if "$ref" in schema:
        return schema_errors(value, _resolve(root, schema["$ref"]), root, where)
    errs = []
    if "oneOf" in schema:
        results = [schema_errors(value, s, root, where) for s in schema["oneOf"]]
        ok = [r for r in results if not r]
        if len(ok) != 1:
            if not ok:
                # report the branch that came closest (fewest problems) so the message is useful
                best = min(results, key=len)
                errs.append(f"{where}: fits none of its allowed forms; nearest: " + "; ".join(best[:3]))
            else:
                errs.append(f"{where}: fits more than one of its allowed forms")
        return errs
    t = schema.get("type")
    if t is not None:
        ts = t if isinstance(t, list) else [t]
        if not any(_TYPES[x](value) for x in ts):
            return [f"{where}: should be {' or '.join(ts)}"]
    if "const" in schema and value != schema["const"]:
        errs.append(f"{where}: should be {json.dumps(schema['const'])}")
    if "enum" in schema and value not in schema["enum"]:
        errs.append(f"{where}: should be one of {', '.join(json.dumps(x) for x in schema['enum'])}")
    if isinstance(value, str):
        if len(value) < schema.get("minLength", 0):
            errs.append(f"{where}: too short")
        if "maxLength" in schema and len(value) > schema["maxLength"]:
            errs.append(f"{where}: longer than {schema['maxLength']} characters")
        if "pattern" in schema and not re.search(schema["pattern"], value):
            errs.append(f"{where}: {json.dumps(value)} does not match {schema['pattern']}")
    if _TYPES["number"](value):
        if "minimum" in schema and value < schema["minimum"]:
            errs.append(f"{where}: below {schema['minimum']}")
        if "maximum" in schema and value > schema["maximum"]:
            errs.append(f"{where}: above {schema['maximum']}")
    if isinstance(value, list):
        if len(value) < schema.get("minItems", 0):
            errs.append(f"{where}: needs at least {schema['minItems']} items")
        if "maxItems" in schema and len(value) > schema["maxItems"]:
            errs.append(f"{where}: at most {schema['maxItems']} items")
        if "items" in schema:
            for i, v in enumerate(value):
                errs += schema_errors(v, schema["items"], root, f"{where}[{i}]")
    if isinstance(value, dict):
        for k in schema.get("required", []):
            if k not in value:
                errs.append(f"{where}: missing {k}")
        props = schema.get("properties", {})
        for k, v in value.items():
            if k in props:
                errs += schema_errors(v, props[k], root, f"{where}.{k}")
            elif schema.get("additionalProperties") is False:
                errs.append(f"{where}: unknown field {k}")
    return errs


def _walk_sections(pack):
    """(where, section) for the status strip and every page's sections."""
    if "status" in pack:
        yield "status", pack["status"]
    for pi, page in enumerate(pack.get("pages", [])):
        for si, sec in enumerate(page.get("sections", [])):
            yield f"pages[{pi}]({page.get('id')}).sections[{si}]", sec


def _walk_widgets(pack):
    for where, sec in _walk_sections(pack):
        for wi, w in enumerate(sec.get("items", []) or []):
            yield f"{where}.items[{wi}]", w
        if isinstance(sec.get("repeat"), dict):
            yield f"{where}.repeat.item", sec["repeat"].get("item", {})


def _actions(x, where):
    """Every action object inside x (widgets' action/actionOn and views' params)."""
    if isinstance(x, dict):
        if isinstance(x.get("do"), str):
            yield where, x
        for k, v in x.items():
            yield from _actions(v, f"{where}.{k}")
    elif isinstance(x, list):
        for i, v in enumerate(x):
            yield from _actions(v, f"{where}[{i}]")


def _strings(x, where):
    if isinstance(x, str):
        yield where, x
    elif isinstance(x, dict):
        for k, v in x.items():
            if k != "$comment":
                yield from _strings(v, f"{where}.{k}")
    elif isinstance(x, list):
        for i, v in enumerate(x):
            yield from _strings(v, f"{where}[{i}]")


_BRACES = re.compile(r"\{([^{}]*)\}")
_PLACE = re.compile(r"^\s*(\.|\.?[A-Za-z0-9_$]+(\.[A-Za-z0-9_$]+)*)\s*(\|[a-z0-9]+)?$")
FORMATS = {"text", "int", "fixed1", "pct", "coords", "money", "duration"}


def semantic_errors(pack):
    """The rules SCHEMA.md states that the schema cannot."""
    errs = []
    pages = pack.get("pages", [])
    ids = [p.get("id") for p in pages]
    for i in sorted({i for i in ids if ids.count(i) > 1}):
        errs.append(f"pages: id {i!r} used more than once")
    ui_keys = {}
    for where, w in _walk_widgets(pack):
        if w.get("w") == "segmented":
            k = w.get("ui")
            if k in ui_keys:
                errs.append(f"{where}: ui key {k!r} already used at {ui_keys[k]}")
            ui_keys[k] = where
            vs = [o.get("v") for o in w.get("options", [])]
            if len(set(vs)) != len(vs):
                errs.append(f"{where}: two options with the same v")
            if "default" in w and w["default"] not in vs:
                errs.append(f"{where}: default {w['default']!r} is not one of its options")
    for where, a in _actions(pack.get("pages", []), "pages"):
        if a.get("do") == "page" and a.get("page") not in ids:
            errs.append(f"{where}: goes to page {a.get('page')!r}, which this pack does not have")
    for where, s in _strings({"pages": pack.get("pages", []), "status": pack.get("status")}, ""):
        if s.count("{") != s.count("}"):
            errs.append(f"{where}: unbalanced braces in {s!r}")
            continue
        for m in _BRACES.finditer(s):
            mm = _PLACE.match(m.group(1))
            if not mm:
                errs.append(f"{where}: {{{m.group(1)}}} is not a binding path")
            elif mm.group(3) and mm.group(3)[1:] not in FORMATS:
                errs.append(f"{where}: unknown format {mm.group(3)[1:]!r}")
    grid = pack.get("grid") or {}
    for pi, page in enumerate(pages):
        rows = (page.get("grid") or grid).get("rows")
        if page.get("overflow", "page") == "page" and rows:
            used = sum(s.get("rows", 1) for s in page.get("sections", []))
            if used > rows:
                errs.append(f"pages[{pi}]({page.get('id')}): sections take {used} rows, the page has {rows}"
                            " (split it, or set overflow: scroll)")
    return errs


def check_pack(pack, schema=None):
    schema = schema or load_schema()
    errs = schema_errors(pack, schema, schema)
    if not errs:
        errs = semantic_errors(pack)
    return errs


def check_file(path, schema=None):
    try:
        with open(path, encoding="utf-8") as fh:
            pack = json.load(fh)
    except (OSError, ValueError) as x:
        return [f"cannot read: {x}"]
    errs = check_pack(pack, schema)
    stem = os.path.splitext(os.path.basename(path))[0]
    if isinstance(pack, dict) and pack.get("id") != stem:
        errs.append(f"id {pack.get('id')!r} should match the file name {stem!r}")
    return errs


def pack_files():
    return sorted(os.path.join(PACKS_DIR, f) for f in os.listdir(PACKS_DIR) if f.endswith(".json"))


def main(argv):
    files = argv or pack_files()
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
