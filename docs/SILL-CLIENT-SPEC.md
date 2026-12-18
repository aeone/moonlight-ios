# Sill client spec: a minimal third-party iOS client for a Sill for Mac host

Source: the Sill repo (Apache-2.0) at commit 43765e5. Paths below are relative to that repo.
`SP/` = `Sources/StreamProtocol/`, `SH/` = `Sources/SillHost/`, `iOS/` = `iOSClient/`.
Line numbers are for that commit.

The goal is to link Sill's `StreamProtocol` package as is and to rewrite only the app layer.

---

## 0. TL;DR: the order of work

1. Browse `_sill._tcp` with TXT. Read `p` (the door) and `r` (the recognition tag).
2. Make a P-256 device key once, keep it in the Keychain, and build a self-signed cert from it each launch (`RemoteIdentity`).
3. If `p` is present and the Mac is not saved, pair:
   - TLS `sill-pair/1`, send one `PairRequest`, receive one `PairResult`.
   - Then a second connection with the code proof.
   - Save `{macID, fp_mac, name, recognitionKey}`.
4. Start the session: TLS 1.3 `sill/1`, pinned to `fp_mac`.
   - Send `hello` (23) first.
   - Then `viewport` (9).
   - Wait for the first `windowList` (2): that means you are admitted.
   - Then `selectSource {"desktop":{}}` (6).
5. Receive `parameterSets` (0) and then `frame` (1).
   - Build a `CMVideoFormatDescription` from the HEVC parameter sets.
   - Enqueue each frame as a `CMSampleBuffer` on an `AVSampleBufferDisplayLayer`.
6. Send `input` (8) as JSON `InputEvent`, with positions as 0…1 fractions of the video frame.
7. Send `ping` (10) every 250 ms and `clientStats` (12) once a second.
   - Ask for a keyframe (44) when the decoder needs one.
   - Treat 6 s with no bytes as a lost connection.

---

## 1. Discovery

- Bonjour service type `_sill._tcp`, domain `local.` (iOS/StreamClient.swift:589-593).
  - The client browses with `NWBrowser(for: .bonjourWithTXTRecord(...))` (iOS/StreamClient.swift:1504).
  - Info.plist needs `NSBonjourServices` = `_sill._tcp` and an `NSLocalNetworkUsageDescription`.
- The service name is the Mac's `localizedName`. The port is ephemeral, so never hard-code it: dial the Bonjour endpoint (SH/StreamServer.swift ~448-720, NWListener with no port).
- TXT keys:
  - `p`, the door (SP/Pairing.swift:185-218, `HomeDoorTXT`):
    - absent: plain TCP, no TLS, no pairing. This is the CLI `SillHost` without `--pairing`, or an old Sill.app.
    - `"0"`: TLS, any device admitted. This is Require pairing turned off.
    - `"1"`, a bare `p`, or any other value: TLS, paired devices only. This is the default.
    - Read it with `HomeDoorTXT.door(txt)` (used at iOS/StreamClient+Home.swift:326-337).
  - `r`, the recognition tag (SP/Pairing.swift:143-176, `RecognitionTag`):
    - It is base64url of 12 bytes: `nonce(6) || HMAC-SHA256(recognitionKey, "sill-tag-v1" || nonce)[0..<6]`.
    - It lets a device that holds a saved Mac's `recognitionKey` recognise that Mac under any name.
    - It is optional for a minimal client: you can match a saved Mac by Bonjour name and then rely on the TLS pin.
- The Mac admits home connections only from loopback, its own networks and AWDL: never through a VPN or from the internet (SH/DoorPolicy.swift).
  - Remote access ("away") uses a separate door on port 7455 and the `MacInfo` addresses. It is out of scope for a minimal client.
- Peer-to-peer (AWDL) is opt-in through `params.includePeerToPeer`. The Sill app sets it only for "Direct" rows.

## 2. Transport

### TLS (every Sill.app door; RemoteTLS.swift)

- TLS 1.3 only. Both sides present a self-signed P-256 leaf certificate. Session tickets and resumption are off (SP/RemoteTLS.swift).
- ALPN: the client offers exactly one protocol.
  - `sill/1` for a session (`RemoteTLS.sessionALPN`).
  - `sill-pair/1` for pairing.
  - SNI is `"sill"`.
- Trust: the verify block pins `SHA-256(SubjectPublicKeyInfo DER)` of the peer's leaf certificate and never evaluates the `SecTrust` chain (SP/RemoteTLS.swift:331-388).
  - `RemoteTLS.options(identity:role:verify:queue:)` takes a closure `(Data?) -> Bool` that receives the peer fingerprint. A nil fingerprint means a non-P-256 key, which you must reject.
  - The iOS wrapper is `DeviceTLS.options/home` (iOS/StreamClient+Home.swift:20-80). It is about 40 lines; copy it.
- TCP:
  - noDelay.
  - keepalive 5/2/3.
  - Remote dials only: connectionDropTime 15 s and a dial timeout of 10 s (SP/RemoteTLS.swift:400-410).
- Parameters: `serviceClass = .interactiveVideo`, plus `includePeerToPeer` (SP/RemoteTLS.swift:415-429). Use `RemoteTLS.parameters(tls:tcp:peerToPeer:)`.
- Helpers after `.ready` (SP/RemoteTLS.swift:432-442):
  - `RemoteTLS.peerFingerprint(connection)` gives `fp_mac`.
  - `RemoteTLS.negotiatedALPN`.
- TLS statuses (see `RemoteTLS.status(of:)`):
  - -9808: your pin refused their key.
  - -9825: the Mac refused your certificate (not paired).
  - -9838: ALPN not offered.
  - -9836: not TLS.
- A pin failure against a Bonjour endpoint does not move the connection to `.failed`. It cycles back to `.preparing`, so hook `onPinRefused` in the verify block (iOS/StreamClient+Home.swift:22-30).

### Plain door

- When there is no `p`: `NWParameters(tls: nil, tcp:)` with noDelay and `.interactiveVideo` (iOS/StreamClient+Home.swift:58-68).
- Release builds of Sill's own app refuse to dial a plain door (they show "Update Sill"; DiscoveryPolicy.homeDial, iOS/DiscoveryPolicy.swift:1081-1092). It is only useful against the CLI host.

### Framing (SP/StreamMessage.swift)

Each message has a 14-byte big-endian header followed by the payload (lines 4, 149, 195-214):

| offset | size | field |
|---|---|---|
| 0 | 1 | kind (`StreamMessage.Kind`) |
| 1 | 8 | timestamp: `Double.bitPattern` as a UInt64 (host wall clock, seconds since 1970; the device may send 0 or its own clock) |
| 9 | 1 | isKeyframe (1 = true; frames only) |
| 10 | 4 | payloadLength, UInt32 |

- Use `StreamMessage.encode(...)` and `StreamMessage.Header` from the package rather than hand-rolling the header.
- Unknown kinds decode as `.unknown` (255). Skip the payload and carry on.
- Payload caps (SP/StreamMessage.swift:154-181):

| cap | size |
|---|---|
| device → host | 1 MiB |
| pairing | 4096 B |
| frame | 32 MiB |
| other host messages | 4 MiB |
| clipboard | 12 MiB |

  - A host header over the cap: close the connection (`maxHostPayload(for:)`).
  - A device message over the cap: the host drops you.
- Reading: `iOS/MessageReader.swift` (154 lines; imports only Foundation, Network and StreamProtocol) reads the header and then the payload in pieces, so liveness counts bytes. Reuse it verbatim.

### Message kinds

All JSON payloads use a plain `JSONEncoder`/`JSONDecoder` (`Wire`, SP/Switcher.swift:270-277).

| # | name | dir | payload |
|---|---|---|---|
| 0 | parameterSets | H→D | binary `ParameterSets` (see section 5) |
| 1 | frame | H→D | one HEVC access unit, length-prefixed NALs; header isKeyframe |
| 2 | windowList | H→D | JSON `WindowList` |
| 3 | thumbnail | H→D | u32 BE windowID + JPEG |
| 4 | appIcon | H→D | u16 BE length + UTF-8 bundleID + PNG |
| 5 | appList | H→D | JSON `[AppInfo]` |
| 6 | selectSource | D→H | JSON `StreamSource` |
| 7 | launchApp | D→H | JSON `LaunchApp {bundleID}` |
| 8 | input | D→H | JSON `InputEvent` |
| 9 | viewport | D→H | JSON `Viewport` |
| 10 | ping | D→H | 8 bytes, the device clock as a Double BE (echoed back) |
| 11 | pong | H→D | the same 8 bytes |
| 12 | clientStats | D→H | JSON `ClientStats`, about once a second |
| 13 | tick | H→D | empty (keeps a still stream alive) |
| 14 | cursorShape | H→D | 4 Float32 BE (hotX, hotY, w, h in Mac points) + PNG |
| 15 | windowCommand | D→H | JSON `WindowCommand {id, action}` |
| 16 | hostSettings | H→D | JSON `HostSettingsState` |
| 17 | changeSettings | D→H | JSON `HostSettingsChange` (absolute values) |
| 18 | macInfo | H→D | JSON `SignedMacInfo` |
| 19 | pairRequest | D→H | JSON `PairRequest` (pairing connection only) |
| 20 | pairResult | H→D | JSON `PairResult`; then the host closes |
| 21 | pairingWanted | D→H | empty: "show your pairing code"; home door, at most once per 30 s |
| 22 | goodbye | H→D | JSON `Goodbye` |
| 23 | hello | D→H | JSON `Hello` |
| 24-27 | macMenu / pressMenuItem / macPointer / fetchMenu | | menu bar mirror (optional) |
| 28 | gesture | D→H | JSON `TrackpadGesture` (if `gestures >= 1`) |
| 32 / 34 / 49 | clipboard / fileChunk / fileTransfer | | optional |
| 43 | audio | H→D | AAC-ELD (only if hello lists `"aac-eld"`; SillAudio decodes it) |
| 44 | keyframeRequest | D→H | empty |
| 45 | pen | D→H | optional (Pencil) |
| 47 | nextDisplay | D→H | empty; only if `desktopDisplays >= 2` |
| 50 | cursorKind | H→D | optional |

Kind numbers are from SP/StreamMessage.swift:5-138.

## 3. Pairing

### What the host requires by default

- Sill.app always runs a TLS home door.
- "Require pairing" defaults to **on**. When the stored setting is missing, unreadable or unsigned, it reads as on (SH/RemoteAccess.swift:292-305 `storedRequirePairing()`). The default TXT is therefore `p=1`.
- Door policy (SH/DoorPolicy.swift):
  - `trusts()` (lines 69-79): `sill/1` is admitted only for a paired device key, or for any P-256 key when Require pairing is off. `sill-pair/1` is always admitted at home. A non-P-256 key is never admitted.
  - After the gate (lines 130-143): an unpaired key while pairing is required receives `goodbye {"reason":"pairingRequired"}`.

### Can a device connect without pairing?

Yes, in two cases only:

1. The user turns **Require pairing off** in Sill's Devices pane (SillMenuBar/DevicesPane.swift:126-145; the Mac warns that any device on the network can see and control it). TXT `p=0`.
   - You still need TLS 1.3, a client certificate (any self-signed P-256 key) and ALPN `sill/1`.
   - Accept any P-256 key on the first connection, then pin the `fp_mac` you saw for reconnects (trust on first use). This is what Sill's own client does: `HomeTrust.open(seen:)`, iOS/DiscoveryPolicy.swift:1207-1240.
2. The host is the **CLI `SillHost` without `--pairing`**: plain TCP, no `p` key, no TLS at all.

Otherwise you must pair.

### Device identity (needed in every TLS mode)

- `RemoteKey` generate, export and import (SP/RemoteIdentity.swift:397-426).
- `SelfSignedCertificate.make` (lines 333-363).
- `RemoteIdentity(privateKey:)` builds the `sec_identity_t` (lines 367-393).
- `iOS/DeviceIdentity.swift` keeps the key in the Keychain with these attributes:
  - tag `me.saffer.sill.device-key`; use your own tag.
  - `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`.
  - It is a software key, and the certificate is rebuilt each launch: the pin is the key, not the certificate.
  - It imports only Foundation, Security and StreamProtocol, so it is reusable verbatim if you change the tag.

### Pairing protocol (SP/Pairing.swift, SP/Remote.swift:112-206)

A pairing connection is TLS with ALPN `sill-pair/1`. It carries **exactly one** `pairRequest` (19), which must be at most 4096 bytes and arrive within 10 s. The host answers with one `pairResult` (20) and then closes (SP/StreamMessage.swift:36-38).

The proof material is defined in SP/Pairing.swift:70-136:

```
fp_device, fp_mac = SHA-256(SPKI) of each side, taken from THIS TLS session
typed code:  K = PBKDF2-HMAC-SHA256(password = 12 ASCII digits,
                                    salt = "sill-pair-v1" || fp_mac,
                                    rounds = 600000, dkLen = 32)
QR link:     K = the link's 16-byte secret `s`
proof_D = HMAC-SHA256(K, "sill-pair-v1 device" || 0x00 || fp_device || fp_mac)
proof_M = HMAC-SHA256(K, "sill-pair-v1 mac"    || 0x00 || fp_mac    || fp_device)
```

- Do not reimplement this: call `PairingProof`.
- `PairingCode` (SP/Pairing.swift:14-68) validates the 12 digits, whose last digit is a Damm check digit. Use it to reject typos before you spend 600k PBKDF2 rounds.

`PairRequest` (SP/Remote.swift:112-146):

```
{"v":1, "method":"ask"|"code"|"qr"|"cancel", "proof":"<b64url proof_D or empty>",
 "name":"<device name>", "model":"<optional>", "cable":<optional>}
```

- Any `v` other than 1 is answered "closed" (SH/DoorPolicy.swift:180-185).

`PairResult` (SP/Remote.swift:149-206):

```
{ok, proof (b64url proof_M), macID, name, recognitionKey (b64url, 32 bytes),
 reason, triesLeft, retryAfter, method, message}
```

`reason` is one of: `code`, `closed`, `expired`, `stopped`, `busy`, `shown`, `openOnMac`, `locked`.

### Minimum pairing flow (typed code)

1. Load or create the device identity.
2. **Ask.** Open a TLS `sill-pair/1` connection with any P-256 key accepted. Send `{"v":1,"method":"ask","proof":"","name":...}`. Possible answers (SH/DoorPolicy.swift:663-700):
   - `reason:"shown"`: the Mac opened its pairing window with a 12-digit code.
   - `"openOnMac"`: the user must open Sill > Pair on the Mac (asked from the Mac itself, or too often).
   - `"locked"`: the Mac is locked.
   - `ok:true, method:"cable"`: paired at once over USB link-local IPv6. You can ignore this case.
3. The user types the code. Validate it with `PairingCode`.
4. **Code.** Open a **new** `sill-pair/1` connection to the same Mac. Read `fp_mac` from that session with `RemoteTLS.peerFingerprint`.
   - Compute K and proof_D. Run PBKDF2 off the main thread: 600k rounds take a noticeable time.
   - Send `{"v":1,"method":"code","proof":b64url(proof_D),"name":...}`.
5. On `ok:true`, check that `proof` equals proof_M with a constant-time compare. If it does not match, abort: the other end is not the Mac.
   - On `reason:"code"`, use `triesLeft` and `retryAfter` before trying again.
6. Persist `{macID, fingerprint = b64url(fp_mac), name, recognitionKey}`. `iOS/SavedMacs.swift` (`SavedMac`, Foundation + StreamProtocol) stores them as JSON in UserDefaults.
7. Dial the session (`sill/1`) pinned to `fp_mac`.

### Alternatives

- **QR link** (SP/Pairing.swift:220-307): `PairLink.parse` reads `sill://pair?v=1&m=<macID>&k=<fp b64url>&s=<secret>&n=&p=&a=`.
  - Pin `k`, set K = `s`, and send `method:"qr"`.
  - This skips the PBKDF2 step and the typing.
- **`pairingWanted` (21)**: sent on an already-open session (an open door) to ask the Mac to show its code.
- `MacID` = Crockford base32 of the first 10 bytes of `fp_mac`, 16 characters (SP/RemoteIdentity.swift:305-328). You can derive it to check `PairResult.macID`.

## 4. Session handshake

Order, as Sill's client does it (iOS/StreamClient.swift:2130-2200, 2354-2380):

1. Create the `NWConnection` with the session parameters (`sill/1`, pinned).
2. Send **`hello` (23) immediately**, before `.start()`/`.ready`. Network.framework queues it, so it is the first message inside TLS.
   - `Hello` (SP/Compatibility.swift:375-405) has all fields optional: `{appVersion, build, protocol: 1, device, audio: ["aac-eld"]?, offConsoleView?, files?}`.
   - `SillProtocol.current = 1` (SP/Compatibility.swift:302-304).
3. On `.ready`, start reading (MessageReader) and start the pings.
   - Over TLS, `.ready` does **not** mean admitted: with TLS 1.3 the client is ready before the Mac has judged its certificate.
   - Treat the session as connected at the **first `windowList` (2)** (iOS/StreamClient+Home.swift `homeSessionReady`; StreamClient.swift `awaitFirstList`).
4. Send `viewport` (9) as soon as you know your view size (section 5).
5. On the first `windowList`:
   - Optionally send `fetchMenu {}` to subscribe to the menu bar.
   - If `active` is `{"none":{}}`, send `selectSource {"desktop":{}}` (iOS/StreamClient.swift:4666-4950, select at 4028).
   - `StreamSource` JSON is `{"desktop":{}}` or `{"window":{"_0":<id>}}` (synthesized Codable, SP/Switcher.swift).

### Version floor and device gate

- The host's `minimumDeviceVersion = "0"` (SH/DeviceGate.swift:21), so every device is admitted, even one that sends no hello.
- The 2 s first-message deadline (line 24) applies only if a future host raises the floor. Send the hello anyway.
- A refusal arrives as `goodbye {"reason":"update","minimumVersion":...,"reconnect":false}` (SH/DeviceGate.swift:56-59).

### Goodbye (22) (SP/Remote.swift:211-240)

```
{reason, message?, minimumVersion?, reconnect?}
```

- Reasons: `removed`, `remoteOff`, `internetOff`, `quit`, `busy`, `pairingRequired`, `update`, `restarting`.
- Show `message`. Reconnect only if `reconnect == true` (for example `restarting`).
- On `removed`, forget the pairing.
- On `pairingRequired`, run the pairing flow.

### Liveness

- Device: send `ping` (10) every 0.25 s (iOS/StreamClient.swift:1165). The RTT is now minus the echoed Double.
  - Declare the connection lost after 6 s with no bytes received, or 4 × the worst recent RTT if that is longer (iOS/StreamClient.swift:1146, 5031-5036).
- Host:
  - drops a home client that stops draining for 4 s (8 s grace after admission);
  - drops a remote client after 8 s of silence (SH/StreamServer.swift:1380-1395).

## 5. Video

- Codec: HEVC (H.265), hardware-encoded on the Mac. There is no H.264 fallback.
- `parameterSets` (0), parsed with `ParameterSets` (SP/StreamMessage.swift:217-255):
  - Layout: `nalUnitHeaderLength u8, count u8, count × (u16 BE length, bytes)`. The sets are VPS, SPS and PPS.
  - The host re-sends them before every keyframe. Rebuild the format description only when the bytes change, which means a new source or a resize.
- `frame` (1): one access unit, already in hvcC/AVCC form, with NALs prefixed by `nalUnitHeaderLength`-byte (normally 4) big-endian lengths. There are **no Annex-B start codes**, so no conversion is needed for VideoToolbox.
  - `isKeyframe` is in the header.

Decode path, as in iOS/HEVCDisplayView.swift:298-430:

```
CMVideoFormatDescriptionCreateFromHEVCParameterSets(sets, sizes, nalUnitHeaderLength) -> desc
  on a new desc: flushAndRemoveImage(), waitingForKeyframe = true
per frame: drop until the first keyframe after a new desc;
  CMBlockBuffer(copy of the data) -> CMSampleBufferCreateReady(desc, 1 sample, timing all .invalid)
  attachment kCMSampleAttachmentKey_DisplayImmediately = true
  AVSampleBufferDisplayLayer.enqueue(sample)
```

- Watch `AVSampleBufferDisplayLayerFailedToDecode` and `requiresFlushToResumeDecoding`. On either, flush and send `keyframeRequest` (44).
  - The host honours a keyframe request at most once a second per connection.
  - Sill's client re-asks after 4 s, at least 2 s apart (iOS/KeyframeRecovery.swift, Foundation only).
- For Moonlight: you can also feed these frames to a `VTDecompressionSession` with the same format description.
  - Moonlight's own decoder expects Annex-B from `moonlight-common-c`, so plug in at the `CMSampleBuffer` level, not at the Moonlight-common level.

### Viewport (9) (SP/Viewport.swift)

```
{width, height,                  // the device view in points (1…16384 each)
 scale?,                         // 0.25…4; nil = leave the Mac window's size alone
 localCursor?,                   // true = the client draws the pointer, the Mac leaves the cursor out of the video
 fps?,                           // 60 or 120
 room?,
 screen? {pixelWidth, pixelHeight, scale, phone?}}
```

- Out-of-range values make the host refuse the **whole** message (SP/Viewport.swift:331-409). Clamp with `ViewportBounds.held(v)` (iOS/StreamClient+Viewport.swift:21-44).
- In window mode the Mac resizes the streamed window to fit. With `virtualDisplay` (host setting) the Desktop is a virtual display sized to the viewport.
- Re-send the viewport on rotation, fold or unfold (for the laptop view), or a size change. Debounce rapid changes.
- The video resolution is whatever the parameter sets say. Map the touch coordinates to the **video rect** inside your view, not to the view itself.

### clientStats (12) (SP/Viewport.swift:420-459)

- `{fps, frameAgeMs, rttMs, device, ...}` once a second. It feeds the host's pacing, so send it.

## 6. Input (SP/Input.swift; kind 8, JSON)

- Every position is a 0…1 fraction of the **streamed video frame**. Synthesized Codable gives externally-tagged JSON with `_0` for unlabeled associated values:

```
{"pointer":{"_0":"move","x":0.5,"y":0.5}}        // move | leftDown | leftUp | rightDown | rightUp
{"scroll":{"x":0.5,"y":0.5,"dx":0.0,"dy":-0.02}} // deltas as fractions of the frame, natural sign
{"scrollGesture":{"_0":"began","x":..,"y":..}}   // began | ended | momentumBegan | momentumEnded
{"text":{"_0":"hello"}}                          // typed text (soft keyboard / IME)
{"key":{"hidUsage":4,"down":true,"modifiers":0}} // USB HID usage page 7; modifiers = UIKeyModifierFlags raw bits
{"magnify":...}, {"rotate":...}                  // only if windowList.pinch >= 1
```

- Generate these JSON shapes by encoding `InputEvent` from the package. Do not hand-write them.
- There is no relative-mouse event. A trackpad mode keeps its own virtual pointer position and sends absolute `move` fractions.
- `UIPress.key.keyCode.rawValue` is the HID usage, and `modifierFlags.rawValue` is the modifier field. The values match `CGEventFlags` bits.
- ISO keys 0x32 and 0x64 need `windowList.keyRepeat >= 2` (SP/ISOKeys.swift).
- Coalesce pointer moves to one every 8 ms. Flush a pending move before any other input so that clicks land at the right place (iOS/StreamClient.swift:4210-4262).
- `TrackpadGesture {gesture: swipeUp|swipeDown|swipeLeft|swipeRight|pinch|spread, fingers?}` goes as kind 28, only when `gestures >= 1` (SP/Gesture.swift).
- Pointer feedback:
  - `macPointer` (26) `{x, y, inside, seen}`.
  - `cursorShape` (14).
  - `cursorKind` (50).
  - These are needed only if you draw your own cursor (`localCursor: true`). Otherwise leave `localCursor` false and the cursor is baked into the video.

## 7. Control features (all optional for a minimal client)

- **WindowList** (SP/Switcher.swift) `{macName, windows:[WindowInfo{id,title,appName,bundleID,width,height}], active, ...}` carries the capability flags:
  - `protocol`, `gestures`, `pinch`, `clipboard`, `keyRepeat`
  - `desktopDisplays`, `desktopDisplay`, `desktopDisplayNames`, `desktopVirtual`
  - `locked`, `offConsole`, `files`, `pencil`, `hostVersion`
  - Gate features on these flags.
- Pick a window with `selectSource {"window":{"_0":id}}`. Thumbnails (3) and app icons (4) come unrequested.
- `launchApp` (7) `{bundleID}`; `windowCommand` (15) `{id, action: close|minimize|fullScreen}`.
- `nextDisplay` (47) cycles the Desktop's displays.
- Host settings:
  - `hostSettings` (16) gives `{settings: {maxFPS, bitrate, captureScale, prioritizeSpeed, virtualDisplay, ...}, stream: {width, height, fps, mbps, onVirtualDisplay}, ...}`.
  - Change them with `changeSettings` (17) and absolute values (SP/HostSettings.swift).
- Mac menu bar: `fetchMenu` (27) / `macMenu` (24) / `pressMenuItem` (25), with tokens strictly increasing per connection (SP/MacMenu.swift).
- Audio: list `"aac-eld"` in `hello.audio`, then decode kind 43 with the `SillAudio` product.
- `macInfo` (18), `SignedMacInfo`: the Mac's addresses for remote access. You can ignore it.

## 8. Consuming the package; which files to reuse

### Package.swift

- swift-tools 5.9, platforms macOS 14 and **iOS 17**.
- Library products:
  - `StreamProtocol`: no dependencies. Foundation, Network, Security, CryptoKit, CommonCrypto; all on iOS.
  - `SillAudio`: AudioToolbox.
- `SillHostCore` is `package`-access with no product, so it is not visible to apps.
- Add the package by local path or git URL in Xcode or SPM and `import StreamProtocol`. No changes are needed.
- From Objective-C: the types are Swift structs and enums, not `@objc`. Write a thin Swift adapter class (`@objc` facade) that owns the connection and exposes callbacks such as `onFrame(Data, Bool)`, `onParameterSets`, and `sendInput...`. Moonlight-iOS already mixes Swift, so this is straightforward.
- Raising the app's deployment target to iOS 17 is required.

### iOSClient files

**Reusable verbatim** (no SwiftUI, no app state):

| File | Imports | Notes |
|---|---|---|
| `MessageReader.swift` | Network, StreamProtocol | the framed reader |
| `DeviceIdentity.swift` | Security, StreamProtocol | change the Keychain tag; it references `DeviceKeyPolicy` from SavedMacs.swift |
| `SavedMacs.swift` | StreamProtocol | `SavedMac` and `DeviceKeyPolicy`, pure |
| `KeyframeRecovery.swift` | Foundation | |
| `DiscoveryPolicy.swift` | Foundation | pure rules; large; take only `HomeTrust`/`pin`/`homeDial` if you want them |

**Copy the small pieces:**

- `DeviceTLS` (iOS/StreamClient+Home.swift:20-80): pure Network code.
- `HEVCDisplayView.apply/enqueue` (iOS/HEVCDisplayView.swift:298-430). The file imports SwiftUI for a representable wrapper, but the UIView part is UIKit and AVFoundation. Strip the cursor and Picture in Picture parts.
- `SessionLink.swift` (Foundation, Network) is reusable, but it exists for connection hand-over between routes. A minimal client can send directly.

**Must be rewritten:**

- `StreamClient*.swift` (about 6k+ lines). It is an `ObservableObject` wired to SwiftUI state, Bonjour rows, remote dial, recording, clipboard and files, and it imports UIKit.
- Every SwiftUI view, including `InputOverlay`, `PairingOverlay`, `TrackpadView`, `StreamScreen` and `ContentView`. Files importing SwiftUI: ClipboardChip, AddMacCard, AppIconPicker, FileChip, HEVCDisplayView, DuoPostureReader, CodeScanner, MacMenuHub, FilePickers, InputOverlay, HostSettingsPanel, FullScreen, PairingOverlay, RecordingLight, MacMenuButton, TourOverlay, PortraitStreamScreen, ContentView, TrackpadView, SillApp, StreamScreen.
- Put the gesture-to-`InputEvent` mapping (from InputOverlay and TrackpadView) on top of Moonlight's existing touch and keyboard handlers.

## 9. Pitfalls

1. **TLS `.ready` is not admission.** Wait for the first `windowList`. An unpaired device on `p=1` either fails the handshake (-9825) or is told `goodbye pairingRequired`.
2. **The hello must go first.** Send it at connection creation, not at `.ready`, or another queued send can overtake it.
3. **Pin failures loop silently** in `.preparing` on Bonjour endpoints. Catch them in the verify block.
4. **Fingerprints come from the live TLS session**, both for the proofs and for `fp_mac`. Never take them from TXT or from user input. The QR `k` is a pin to check against, not a substitute.
5. **One message per pairing connection.** Ask and code are two connections. The host closes after the `PairResult`.
6. **PBKDF2 at 600k rounds** blocks for a while. Run it off the main thread, and validate the Damm check digit first.
7. **A viewport out of range is dropped whole**, so clamp it. **Coordinates are video-frame fractions**: account for letterboxing and, in a foldable laptop view, for which half shows the video.
8. **Parameter sets repeat with every keyframe.** Recreating the format description on each repeat makes the picture flicker.
9. **Frames are length-prefixed (hvcC), not Annex-B**, and HEVC only. Moonlight's pipeline assumes Annex-B H.264/HEVC from moonlight-common-c.
10. **The JSON is synthesized Codable.** Enums with associated values use `{"case":{"_0":...}}`. Always encode with the package types.
11. **Keyframe requests are rate-limited** on the host (1 per second). Do not spam them.
12. **The Mac's home door rejects VPN and internet sources.** Testing over Tailscale needs the remote (away) door and is not covered here.
13. **The device key must survive.** If it is lost (for example a restore from backup, since the key is `ThisDeviceOnly`), every pairing is void and the Mac answers `pairingRequired` or `removed`.
14. **Plain TCP is only the CLI host.** A shipping Sill.app always uses TLS, and its own client refuses plain doors in Release builds.
15. **Licence.** Apache-2.0: keep the NOTICE and licence text when you vendor any iOSClient file.
