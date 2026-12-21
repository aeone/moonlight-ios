"""Find the telemetry passphrase without the player copying it.

Order: an explicit file (one line, the passphrase), then the game's own profile, which is where the
game saves the passphrase it makes: <channel>/USER/Client/*/Profiles/default/attributes.xml,
<Attr name="GameTelemetryPassphrase" value="..."/> (the same place StarDeck reads). The newest
profile wins. The value is used in place: callers get it, nothing here prints or logs it.
"""
import glob
import os
import xml.etree.ElementTree as ET
from collections import namedtuple

Found = namedtuple("Found", "value source")   # source: a file path, never the value

ATTRIBUTE = "GameTelemetryPassphrase"
DEFAULT_ROOTS = [
    r"C:\Program Files\Roberts Space Industries\StarCitizen",
    r"D:\Games\Roberts Space Industries\StarCitizen",
    r"E:\Games\Roberts Space Industries\StarCitizen",   # Freyia
]
CHANNELS = ("LIVE", "PTU", "EPTU", "HOTFIX", "TECH-PREVIEW")


def valid(v):
    return bool(v) and len(v) <= 128 and v == v.strip() and all(32 <= ord(c) < 127 for c in v)


def from_xml(text):
    try:
        root = ET.fromstring(text)
    except ET.ParseError:
        return None
    for el in root.iter("Attr"):
        if el.get("name") == ATTRIBUTE:
            v = el.get("value")
            return v if valid(v) else None
    return None


def profiles(roots=None):
    """Every channel's default profiles under the roots, newest first."""
    files = []
    for root in roots or DEFAULT_ROOTS:
        chans = [root] if os.path.isdir(os.path.join(root, "USER")) else [os.path.join(root, c) for c in CHANNELS]
        for ch in chans:
            files += glob.glob(os.path.join(ch, "USER", "Client", "*", "Profiles", "default", "attributes.xml"))
    files = [f for f in set(files) if os.path.isfile(f)]
    files.sort(key=lambda f: os.path.getmtime(f), reverse=True)
    return files


def find(roots=None, passphrase_file=None):
    if passphrase_file and os.path.isfile(passphrase_file):
        try:
            with open(passphrase_file, encoding="utf-8") as fh:
                v = fh.read().strip()
            if valid(v):
                return Found(v, passphrase_file)
        except OSError:
            pass
    for f in profiles(roots):
        try:
            with open(f, encoding="utf-8", errors="replace") as fh:
                v = from_xml(fh.read())
        except OSError:
            continue
        if v:
            return Found(v, f)
    return None
