# Bottom-screen companion UI: spec for Moonlight iOS (Nyra) and Moonlight Android (AYN Thor)

Status: draft, 2026-12-17. Node RGC2 (tasks T1 laptop view, T3 WoW companion, T5 Thor, T4 external display).
Audience: an agent implementing this. Read "What exists" and "Gotchas" first.

## 1. Goal

One Moonlight build per platform where the stream fills the top half of a two-part device and the
**bottom half is a companion surface** for the game being streamed, so a separate companion app
(DS Forever on the Thor) is not needed. Same panes, same data, same look on both platforms.

- iOS: iPhone Duo "Nyra" (UDID 00008160-000A28912E980036), fork `aeone/moonlight-ios`, branch `feat/laptop-upside-down`, bundle `me.ryizo.MoonlightFork`.
- Android: AYN Thor (second physical screen under the main one). Fork of moonlight-android: not started (T5 is tests only).
- Host: Freyia (Windows, Apollo/Sunshine, already paired). Tailscale 100.117.150.48, LAN 10.11.1.104.

## 2. What exists (iOS, done and on Nyra)

Bottom half has a mode row (`UISegmentedControl` with custom SVG icons, `SVGIcon`):

| mode | pane | notes |
|---|---|---|
| 0 | keyboard + trackpad | `LaptopKeyboardView`, `TrackpadView`; shift toggles, long press holds modifiers, double-tap-hold drags |
| 1 | gamepad | |
| 2 | deck (buttons) | |
| 3 | Instruments | `InstrumentsView`: WKWebView of `http://<streamhost>:8743/` (Star Citizen telemetry deck), gear = change address |
| 4 | WoW companion | same `InstrumentsView` class, `http://<streamhost>:8744/` (key `WowCompanionURL`), falls back to 100.117.150.48 |
| 5 | zoom + minimap | `ZoomView`; 2nd display layer fed from the decoder |

**Companion only** (not a tab: a layout that works with every tab). The eye button at the top right,
beside the rotation lock, hides the stream on the phone and gives the companion the whole screen:
one pane over the safe area (about twice its usual height in portrait, the full screen in landscape).
Half folded, it puts a pane on each side of the fold instead, as when the stream is on an external
screen. The stream stays connected and keeps its resolution and bitrate, so keys, gamepad, WoW, the
Star Citizen page and its input bridge all still go through it; audio is unchanged. While hidden the
stream's video layer is given no frames (`+[VideoDecoderRenderer setPresenting:]`; the zoom tab's
minimap still gets them), so nothing is decoded or drawn for it; showing it again asks the host for a
full frame. Picture in picture doesn't start by itself while it is on. Tap the eye (yellow while on)
again to show the stream. Settings tab > Stream > "Start with the stream hidden" (`CompanionOnlyAtStart`)
starts each stream this way. An external screen keeps showing the stream (or its copy, below).

**External screen** (iOS 27: a `UISceneAccessory` the stream screen registers; `ExternalSceneDelegate`
in `SceneDelegate.m`). Two ways, chosen in Settings tab > External screen or with the button left of the
eye (shown only while a screen is connected; yellow when the phone shows the stream too), key
`ExternalDisplayPhoneShowsStream`:
- *The phone is the companion* (the default, and how it always worked): the stream view moves to the
  external screen, and the phone is all companion. Unfolded, a second pane takes the stream's place
  above the bottom one (the eye gives one pane the whole phone, as in companion only); half folded, a
  pane on each side of the fold; the full keyboard tab can take the whole phone.
- *The phone shows the stream too*: the phone keeps the stream as with no screen (touch input, zoom,
  laptop view, companion only all as usual), and the external screen shows a copy, a second display
  layer fed the same frames (`+[VideoDecoderRenderer setScreenMirrorLayer:]`, fitted to the screen with
  the video's shape). Hiding the stream with the eye hides it on the phone only.
The external screen's root controller keeps whatever is on it the size of that screen, including when
the screen is laid out after the stream arrives.

WoW helper: `wow-helper/wow_helper.py`, runs on Freyia (`C:\Users\Ryielle\wow_helper.py`, scheduled task
"WoW companion helper", firewall rule "WoW companion helper 8744", port 8744, binds 0.0.0.0).
It tails `D:\Games\World of Warcraft\_forever_\Logs\General.log`, reassembles `WCB1` multi-part lines
into JSON documents and serves:

- `/` the companion page — since 2026-12-17 a **DS Forever-replacement web companion** served from
  `wow-helper/web/` (index.html/app.js/style.css): tabs **Map · Bags · Character · Actions · Quests ·
  Info · Chat**. Map = coordinate radar (player arrow with true facing, movement trail from the sample
  ring, quest pins with distance, POIs, flight nodes, user waypoint, corpse/ghost, group dots via the
  zone rect); Bags = per-bag grids with quality colours, stacks, quest/locked/bind marks, money;
  Character = who-line + 19-slot equipment grid + stats/currency from the `character` document;
  Actions = `hud` layout × `hudS` state (usable/mana/range/charge/cooldown sweeps, GCD + cast bars)
  with tap cells calling the bridge contract (4.2); Quests/Info/Chat as before. The page dims and
  labels itself when stale or logged out.
- `/state.json` merged snapshot (all of the above in one fetch; `full` part-documents merged per key,
  `character` per `c` part, `hud`/`hudS` merged), `/raw/<type>.json` last raw document of a type.
- `/health` JSON: log path, per-document age, `gameLive`/`loggedOut` — the app can show a clear
  error instead of a blank pane (4.1.6 done on the helper side).
- `loggedOut` means the add-on's "bye" is the newest document and buffs are stale (>60 s).

## 3. Architecture to keep

```
WoW add-ons --(WCB1 lines in General.log)--> helper on host --(HTTP JSON + HTML page)--> WebView in the app
                                                                       ^                        |
                                              taps -> native bridge --+-- absolute mouse click through Moonlight
```

- **Content is web**, served by the host, so the same pane works on iOS, Android and a browser, and
  changes ship without app builds. The native app is only a shell: layout, WebView, the input bridge.
- The address is **the stream host's address** (strip the stream port: see Gotchas), configurable
  per pane via the gear, fallback to a stored address.
- Native-only things (cannot be web): keyboard/trackpad/gamepad panes, zoom/minimap (needs the video layer), input bridge.

## 4. Work items

### 4.1 Helper hardening (shared, both platforms)
1. Run as a proper service that survives logoff/reboot; log to a file; `/health` endpoint with log path, last-document age per type, WoW running or not.
2. Optional shared token (query or header) because it listens on 0.0.0.0; accepted only from Tailscale/LAN (firewall already limits).
3. Handle a log that rotates or restarts (already truncates); never read more than the tail on start (file is ~1 GB).
4. Page: responsive for a half-screen (≈ 669x475 pt on Nyra, Thor bottom screen size to be measured); dim and label itself when data is stale.
5. Expose what the add-ons publish beyond today's Info/Bags/Chat: pad (tap grid), actionbar (`full.actionbar.hudS`), equipment, character, spells, map art/pins, calendar, social, professions, pvp, group finder: one page tab per area, built from `/raw/<type>.json`. Order by usefulness: Bags, Chat, Quests, Party/Auras, Map, Action bar, then the rest.
6. A `/health` page the app can open to show "helper not reachable / game not running / not logged in" instead of a blank pane.

### 4.2 Input bridge (the main new feature)
DS Forever clicks invisible button cells that `TapPad.lua` places over the game window and publishes as the `pad` document (position and size per cell id). The companion taps a cell, the app sends a mouse click at that pixel.

1. Helper: serve the `pad` document (currently `/raw/pad.json`, `null` when the add-on is off). Confirm its coordinate space (game window pixels vs UI scale) by reading `TapPad.lua`; document it in this file.
2. Page: buttons call `window.bridge.tap(cellId)`; the page never sends clicks itself.
3. iOS: `WKScriptMessageHandler` named `bridge`; resolve cell → stream pixel → absolute mouse move + click through the existing Moonlight mouse path (`LiSendMousePositionEvent` / click). Needs the stream's source resolution to scale. Zoom state must not break the mapping (touches on the stream are unmapped while zoomed; bridge clicks must map to video pixels regardless).
4. Android: `addJavascriptInterface` with the same `tap(cellId)`; same mapping with Moonlight's absolute mouse API.
5. Acceptance: tapping a bag slot / spell cell in the page performs the same action as clicking the cell in-game; works while the stream is zoomed or not.

### 4.3 iOS polish
- Bottom panes for Star Citizen (port 8743 exists) and WoW use one `InstrumentsView`; keep, but add a pane picker so the 4th/5th mode buttons can be reassigned (settings).
- Keyboard/trackpad: pending Ryi's feedback on sizing, PiP, icons, zoom, modifiers.
- Verify: unfolded orientation (all four), half-folded (upside-down portrait only).
- App-side `/health` check before loading a page, to show a clear error.

### 4.4 Android (AYN Thor) port
Not started. Steps:
1. Fork `moonlight-android` (`git@github.com:aeone/…`, name TBD). Reuse nothing of the iOS code; reuse the helper, pages and bridge contract.
2. Bottom screen: the Thor's second display. Decide between (a) a `Presentation`/second-display `Activity` launched on the secondary `Display`, (b) a bottom-half layout on a single activity if the OS merges the screens. Measure first: `DisplayManager.getDisplays()`, sizes, density, touch routing per display.
3. Panes: WebView (same URLs), on-screen keyboard/trackpad/gamepad panes mirroring iOS, zoom/minimap (decoder surface mirror; may be optional on Android since the top screen is large).
4. Input bridge via `addJavascriptInterface` (4.2).
5. Build/install from valkyrie or lute: define the procedure (the iOS procedure is in Gotchas). T5 holds Thor tests; ask Ryi for adb access.
6. Replace the DS Forever app on the Thor once the web panes cover its daily use (bags, chat, quests, party, action bar); keep DS Forever installed until parity is confirmed.

### 4.5 WoW add-on configuration (needs Ryi's decision)
Ryi disabled all DS Forever add-ons because they hid default UI (bags etc.). No add-on, no data. Data ownership (from reading the sources):

| data | add-on |
|---|---|
| pos, chat, bags (`full.bags`), actionbar (`full.actionbar`), pad | `WowCompanion` (core) |
| auras | `WowCompanionCharacter` |
| party | `WowCompanionSpells` (PadMap) |
| quests | `WowCompanionQuests` (optional `QuestieDB`) |
| bye (logout) | `WowCompanionHub` |

Hub is the big UI mover (player/target/action bars/minimap/chat/tracker/bag bar/micro menu via alpha+scale); core also hides the minimap, dims chat and reads bag frames. Plan: enable core + Character + Spells + Quests, keep Hub off, check what still hides bags; if the core's bag code is the culprit, add a "data only / don't touch UI" saved-variable switch to the add-on (the add-on source is in `~/lifestream/_projects/ds-forever/companion/app/src/main/assets/companion/addons/`; the Ryi fork is the one to patch). Open: does the add-on suite still write documents with Hub off (pos/auras/party/quests do not depend on it; Quests' tracker hiding does).

## 5. Phases

1. **P0 (now)**: bring the data back (4.5) and confirm the iOS WoW pane shows live Info/Bags/Chat.
2. **P1**: helper hardening + /health + more tabs (4.1), iOS pane polish.
3. **P2**: input bridge on iOS (4.2), read-only → bags and action bar taps.
4. **P3**: Android measurement + fork + WebView panes (4.4), bridge on Android.
5. **P4**: replace DS Forever on the Thor; retire redundant panes.

## 6. Gotchas learned (do not repeat)

- The stream host string in the app includes the stream port (`10.11.1.104:47989`). Strip it before adding 8743/8744 (fixed in `InstrumentsView`).
- Installing over a running iOS app does not restart it: force-quit and relaunch before judging a build.
- Helper restarts clear its state: position stays empty until the character moves; the add-on writes bags/auras on changes only.
- Add-on documents arrive in parts: the `full` document must be merged by key (`bags`, `actionbar`, …), not replaced.
- Logged-out detection: do not trust "bye" alone (old ones sit in the replayed log tail); also require stale auras.
- Build host valkyrie (macOS): `~/Build/wt/rgc2-laptop` gets swept; re-clone with `git clone -b feat/laptop-upside-down git@github.com:aeone/moonlight-ios.git`, then `git submodule update --init --recursive` (without submodules the build fails on `moonlight-common` sources), then re-apply the display name "Moonlight Fork" in `Limelight/Limelight-Info.plist`, then `~/Build/rgc2-ota/build.sh` (needs ≥15 GB disk; writes DONE or FAIL; install `~/Build/rgc2-ota/pkg/Payload/Moonlight.app` with `xcrun devicectl device install app --device 00008160-000A28912E980036 …`). If the clone is missing the script exits without FAIL.
- Helper on Freyia: `ssh freyia` is PowerShell (no `&`); scheduled task "WoW companion helper" runs `pythonw.exe C:\Users\Ryielle\wow_helper.py`; restart by killing python processes whose command line contains `wow_helper.py` then `Start-ScheduledTask`.
- Do not trust screenshots of an old build: if a debug line is missing, the old process is still running.

## 7. Open questions for Ryi

1. Which add-ons may be enabled (4.5)? Is a data-only mode for the core add-on acceptable?
2. Thor: adb access and device model details (second-screen size and how Android exposes it).
3. Is the bridge allowed to click while the game window is not focused (hosts using Apollo virtual display)?
4. Keep Star Citizen (8743) as a separate pane or fold both games into one picker?
5. Auth: is the helper on Tailscale-only acceptable without a token?
