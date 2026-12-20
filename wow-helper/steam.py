"""Steam games for the helper: the installed games, their cover art, and launching one in Big Picture.

Reads Steam's own files (libraryfolders.vdf, appmanifest_*.acf, appcache/librarycache) and changes
nothing in them. Only a game this module lists can be launched: the page names it by app id, and the
id must be one of the installed games, so nothing else can be started through here.

  games()          [{id, name, played, size}] most recently played first
  cover(id)        (bytes, content type) of the game's portrait cover, or its header; None if none
  launch(id)       opens Big Picture, then starts the game
"""
import glob, os, re, subprocess, threading, time

STEAM_DEFAULT = r'C:\Program Files (x86)\Steam'
# Steam's own tools and runtimes, not games
NOT_GAMES = {228980, 1070560, 1391110, 1628350, 1493710, 1826330, 250820, 1007}
NOT_GAME_NAME = re.compile(r'redistributable|steamworks|proton|steam linux runtime|dedicated server|soundtrack|sdk\b|steamvr|\bdriver\b', re.I)
KV = re.compile(r'"([^"]*)"\s+"((?:[^"\\]|\\.)*)"')

_cache = {"at": 0, "games": [], "paths": {}}
_lock = threading.Lock()

def steam_dir():
    try:
        import winreg
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, r'Software\Valve\Steam') as k:
            return os.path.normpath(winreg.QueryValueEx(k, 'SteamPath')[0])
    except Exception:
        return STEAM_DEFAULT

def libraries(steam):
    libs = [steam]
    try:
        text = open(os.path.join(steam, 'steamapps', 'libraryfolders.vdf'), encoding='utf-8', errors='replace').read()
        for k, v in KV.findall(text):
            if k == 'path':
                libs.append(v.replace('\\\\', '\\'))
    except OSError:
        pass
    seen, out = set(), []
    for p in libs:
        n = os.path.normcase(os.path.normpath(p))
        if n not in seen:
            seen.add(n); out.append(p)
    return out

def manifest(path):
    try:
        text = open(path, encoding='utf-8', errors='replace').read()
    except OSError:
        return None
    d = {}
    for k, v in KV.findall(text):
        d.setdefault(k, v)   # the first of each: the app's own keys come before nested blocks
    return d

def scan():
    steam = steam_dir()
    games = []
    for lib in libraries(steam):
        for f in glob.glob(os.path.join(lib, 'steamapps', 'appmanifest_*.acf')):
            m = manifest(f)
            if not m or not m.get('appid', '').isdigit():
                continue
            gid = int(m['appid'])
            name = m.get('name', '').strip()
            flags = int(m.get('StateFlags', '0') or 0)
            if gid in NOT_GAMES or not name or NOT_GAME_NAME.search(name) or not flags & 4:
                continue    # not a game, or not fully installed
            games.append({"id": gid, "name": name,
                          "played": int(m.get('LastPlayed', '0') or 0),
                          "size": int(m.get('SizeOnDisk', '0') or 0)})
    games.sort(key=lambda g: (-g["played"], g["name"].lower()))
    return steam, games

def games(max_age=60):
    with _lock:
        if time.time() - _cache["at"] > max_age:
            steam, gs = scan()
            _cache.update(at=time.time(), games=gs, steam=steam)
        return list(_cache["games"])

def known(gid):
    return any(g["id"] == gid for g in games())

def cover(gid):
    if not known(gid):
        return None
    base = os.path.join(_cache.get("steam") or steam_dir(), 'appcache', 'librarycache')
    for name in ('library_600x900.jpg', 'library_600x900_2x.jpg', 'header.jpg', 'library_header.jpg'):
        # Newer Steam keeps them in a folder per game (sometimes one level deeper); older Steam flat
        hits = glob.glob(os.path.join(base, str(gid), name)) + glob.glob(os.path.join(base, str(gid), '*', name)) \
            + glob.glob(os.path.join(base, '%d_%s' % (gid, name)))
        for h in hits:
            try:
                return open(h, 'rb').read(), 'image/jpeg'
            except OSError:
                pass
    return None

def _open(uri):
    os.startfile(uri)   # hands the steam:// link to the running Steam client

def big_picture():
    _open('steam://open/bigpicture')
    return True

def launch(gid):
    if not known(gid):
        return False
    def go():
        _open('steam://open/bigpicture')
        time.sleep(2)   # let Big Picture come up first, so the game opens over it
        _open('steam://rungameid/%d' % gid)
    threading.Thread(target=go, daemon=True).start()
    return True
