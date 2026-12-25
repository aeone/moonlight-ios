# Half-folded laptop view (design)

Goal: when iPhone Duo is half folded, show the full stream on the top half and a full-size keyboard plus trackpad on the bottom half.

## Findings in the code (after merging PR #730)
- No posture or hinge code exists. #730 only re-lays out on size change (`StreamFrameViewController viewDidLayoutSubviews` resizes `_streamView` to the view bounds).
- Keyboard input already has a path: `LiSendKeyboardEvent`/`LiSendKeyboardEvent2` with Windows VK codes (`StreamView.m`, `KeyboardSupport.m`). The system keyboard (`KeyboardInputField`) is not full-size or modifier-capable, so the laptop view needs its own key view.
- Trackpad: `RelativeTouchHandler` already turns touches into relative mouse moves, taps into clicks and two-finger drags into scroll. The built trackpad view sends mouse events directly instead (simpler than binding the handler to a second view).

## Design
1. `LaptopLayoutController`: owns two containers inside `StreamFrameViewController`.
   - Top: the existing `_streamView`, aspect-fit to the top half (letterboxed, never cropped), on-screen controls hidden.
   - Bottom: `LaptopKeyboardView` (full QWERTY incl. number row, Esc, Tab, Ctrl/Alt/Shift/Win/Cmd as sticky modifiers, arrows, F-keys on a long press) next to `TrackpadView`.
   - Split: keyboard on the left ~70%, trackpad on the right ~30% in landscape-style halves; in the other orientation the trackpad sits under the keyboard. Decide after trying on a real screen.
2. Entering the mode: in `viewDidLayoutSubviews`, if the posture is half-folded, switch layout; otherwise restore the normal full-screen layout. A manual toggle (setting + on-stream gesture) is the fallback so the view works on any iPhone/iPad and for testing in the simulator.
3. Keys: `LaptopKeyboardView` sends down on touch-down and up on touch-up (hold works, repeat is the host's), sticky modifiers latch for one key; double-tap latches (caps-lock style).
4. Trackpad: drag moves, tap clicks, two-finger tap right-clicks, two-finger drag scrolls, tap-and-drag drags; reuses existing sensitivity setting.

## Open question (needs the SDK, not Ryi)
How the app detects "half folded". I don't know a public iOS API for hinge angle and won't guess its name. Check the iOS 27.1 SDK headers on valkyrie (UIKit/UIScene/UIWindowScene for a fold or posture property; otherwise infer from the window size and safe area while folded) before writing `LaptopLayoutController`. Until then the manual toggle is the way in.

## Plan
1. Check SDK for posture API (valkyrie, read-only grep of the Xcode SDK headers).
2. Build the layout and views behind the manual toggle; test in the simulator via a build slot (`slot.sh`).
3. Wire the posture trigger. Ask Ryi before installing on Nyra.

## Roadmap (Ryi, 2026-12-15)

End goal: one Moonlight build where, on iOS, a half-folded phone puts one of these in the bottom half:
controller, keyboard + trackpad, WoW companion display, or Star Citizen companion display.
With an external display connected, the whole phone screen can be the companion while the stream goes to the external display (the default), or the phone can keep the stream and the external display shows a copy (Settings tab > External screen; see BOTTOM-SCREEN-SPEC.md).
Also a build for the AYN Thor (Android, dual screen), with the companion on the lower display.

Done on iOS (feat/laptop-view): keyboard + trackpad (UK layout, scroll, middle click), gamepad, deck (macro keys, proof of concept),
instruments (web page of the host's telemetry app; Star Citizen via SC Telemetry Deck, live build 4.10.3).

Open:
1. WoW companion (WoW Forever on Freyia): add-on writes JSON lines with `C_Log.LogMessage` into `Logs/General.log`
   (block-buffered ~48 KiB, so the add-on pads to force a flush; the file is emptied at every client launch);
   a Freyia helper tails the log and serves a web page; Instruments mode shows it. Pattern and code from
   DS Forever (github.com/Jreese702/DS-Forever, GPL-3.0). Not yet checked: whether retail has `C_Log.LogMessage`; Blizzard's
   add-on policy text (free, open source, no ads) says nothing on external programs reading the log.
2. External display: stream to the external screen, phone screen becomes the companion (iOS scene / UIScreen handling).
3. AYN Thor: a different codebase (moonlight-android); DS Forever is the model for the lower-screen companion.
4. Deck: editable buttons and pages; Star Citizen keybinds are placeholders.
