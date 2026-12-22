# Deploying Moonlight Fork to Nyra (iPhone Duo)

App: "Moonlight Fork", bundle id `me.ryizo.MoonlightFork` (separate from Ryi's Moonlight; same
pairing/settings are NOT shared). Branch `main` (since 2026-12-22: laptop-upside-down and wow-companion-full together). Team H24M236ZZH (paid), wildcard
profile "iOS Team Provisioning Profile: *" includes Nyra (UDID 00008160-000A28912E980036); it
lasts to 2027-11-26.

All iOS builds go through valkyrie's slot script, never a bare xcodebuild:
`~/Build/lifestream/RGA8-dock_moshi-like-companion-app-for-herdr/app/slot.sh <name> xcodebuild ...`
Never quit or restart Xcode.

## 1. Build and sign (valkyrie)

Build clone: `~/Build/rgc2/laptop` (the fork on `main`, fetched from GitHub's copy, which follows
git.int.ryi.ai within about 2 minutes). Update it:

    ssh valkyrie 'cd ~/Build/rgc2/laptop && git checkout Limelight/Limelight-Info.plist && git pull --ff-only'

Then set the display name locally (not committed; upstream's is `${PRODUCT_NAME}`, which would
read "Moonlight"): in `Limelight/Limelight-Info.plist` change `CFBundleDisplayName` to
`Moonlight Fork`. Do not override PRODUCT_NAME on the command line: it breaks the
`libmoonlight-common.a` link.

Signing fails over plain ssh (`errSecInternalComponent`, the login keychain is locked to ssh), so
the build must run in a GUI Terminal on valkyrie:

    ssh valkyrie 'rm -f ~/Build/rgc2-ota/DONE ~/Build/rgc2-ota/FAIL; osascript -e "tell application \"Terminal\" to do script \"~/Build/rgc2-ota/build.sh; exit\""'

`~/Build/rgc2-ota/build.sh` (on valkyrie) runs slot.sh with:

    xcodebuild -project Moonlight.xcodeproj -scheme Moonlight -configuration Release \
      -destination "generic/platform=iOS" -derivedDataPath ~/Build/DerivedData/rgc2-dev \
      -allowProvisioningUpdates DEVELOPMENT_TEAM=H24M236ZZH \
      PRODUCT_BUNDLE_IDENTIFIER=me.ryizo.MoonlightFork build

then verifies `codesign`, copies `Moonlight.app` to `~/Build/rgc2-ota/pkg/Payload/`, zips it to
`~/Build/rgc2-ota/MoonlightFork.ipa`, and writes the commit to `DONE` (or touches `FAIL`).
Logs: `~/Build/rgc2-ota/log.txt`, `xcb.txt`. Takes a few minutes; poll for DONE/FAIL.

## 2a. Direct install (Nyra on the home network)

    ssh valkyrie 'xcrun devicectl device install app --device 00008160-000A28912E980036 \
      ~/Build/rgc2-ota/pkg/Payload/Moonlight.app'

`xcrun devicectl list devices` should show Nyra "available (paired)". No taps needed; it
upgrades in place and keeps pairing.

## 2b. Over-the-air install (Nyra away from home)

Served from lute over the tailnet; Ryi taps Install in Safari on Nyra (Tailscale on).

Files in `~/.local/state/ryider/ota-rgc2/` on lute:
- `MoonlightFork.ipa`: `scp valkyrie:Build/rgc2-ota/MoonlightFork.ipa` there (copy to a `.new`
  name and `mv`, so a half-copied file is never served).
- `manifest.plist`: one item, software-package url
  `https://lute.dragon-mermaid.ts.net:8454/MoonlightFork.ipa`, bundle-identifier
  `me.ryizo.MoonlightFork`, title "Moonlight Fork".
- `index.html`: a page with the link
  `itms-services://?action=download-manifest&url=https://lute.dragon-mermaid.ts.net:8454/manifest.plist`
- `serve.py`: `http.server` on 127.0.0.1:18798 with content types `.plist` text/xml, `.ipa`
  application/octet-stream, `.html` text/html.

Start (local port must be free: 8798 is taken by another uvicorn service, check with `ss -ltn`):

    D=~/.local/state/ryider/ota-rgc2
    setsid nohup python3 $D/serve.py $D >$D/serve.log 2>&1 &
    tailscale serve --https=8454 --bg http://127.0.0.1:18798
    curl -s -o /dev/null -w "%{http_code}\n" https://lute.dragon-mermaid.ts.net:8454/manifest.plist   # 200

Page: `https://lute.dragon-mermaid.ts.net:8454/`. Ask Ryi via Ryider `ask` (a sign-off: "Ryi taps
Install on Nyra"). First launch may need Settings > General > VPN & Device Management > trust.
`serve.log` shows `GET /MoonlightFork.ipa` when she installs.

The python server is a plain background process: it does not survive a lute reboot.

Take it down when done:

    tailscale serve --https=8454 off
    pkill -f 'ota-rgc2/serve.py'

(Bump `bundle-version` in manifest.plist only if iOS refuses to replace an existing install.)

## Sunshine: give the new device permissions

Moonlight Fork has its own bundle id, so Sunshine sees it as a new paired client and gives it
limited permissions by default. With limited permissions the stream shows but keyboard/mouse
input is ignored (the laptop keyboard and trackpad then appear dead, though the app sends the
input). After pairing: Sunshine web UI > Device Management > the Moonlight Fork device > grant
the keyboard and mouse (or full) permissions.

## Debugging on the device

With Nyra on the home network, run the app with its console attached (shows `Log()` output):

    ssh valkyrie 'xcrun devicectl device process launch --device 00008160-000A28912E980036 \
      --terminate-existing --console me.ryizo.MoonlightFork'

(Needs the device unlocked. `build.sh` removes the old Moonlight.app first, so a failed build
can't be packaged as a stale one; check `log.txt` for `BUILD SUCCEEDED` and the `DONE` commit.
Keep valkyrie's disk from filling: a full disk fails builds.)

## Rebuilding the valkyrie clone

`~/Build/rgc2/laptop` can disappear (it once lived in `~/Build/wt`, which other work cleans when the disk is full). Re-create it:

    mkdir -p ~/Build/rgc2 && cd ~/Build/rgc2 && git clone --branch main --recurse-submodules --shallow-submodules --depth 1 git@github.com:aeone/moonlight-ios.git laptop

then re-apply the display-name edit in `Limelight/Limelight-Info.plist` (`CFBundleDisplayName` = `Moonlight Fork`). If the build script's `DONE` file never appears, check the clone exists before assuming a slow build: `build.sh` fails silently when its `cd` fails.
