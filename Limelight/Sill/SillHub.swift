// Sill for Mac hosts in Moonlight Fork: finding them, pairing, and opening a session.
// The protocol is Sill's (https://github.com/Saffsanity/sill, Apache-2.0), linked unchanged as the
// StreamProtocol package (ThirdParty/SillStreamProtocol). Parts below follow Sill's iOSClient
// (DeviceIdentity.swift, DeviceTLS in StreamClient+Home.swift); see docs/SILL-CLIENT-SPEC.md.
// Callbacks to Objective-C always arrive on the main queue.

import Foundation
import Network
import Security
import CryptoKit
import UIKit
import StreamProtocol

// MARK: - Device identity

/// This device's P-256 key in the Keychain, under Moonlight Fork's own tag (not Sill's app's), and the
/// certificate made from it at each launch. The pin a Mac keeps is the key.
enum SillDeviceIdentity {
    static let tag = Data("me.ryizo.moonlightfork.sill-device-key".utf8)
    private static let lock = NSLock()
    private static var cached: RemoteIdentity?

    private static func query() -> [String: Any] {
        [kSecClass as String: kSecClassKey,
         kSecAttrApplicationTag as String: tag,
         kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
         kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
         kSecMatchLimit as String: kSecMatchLimitOne]
    }

    struct Failure: Error, CustomStringConvertible { let description: String }

    static func loadOrCreate() throws -> RemoteIdentity {
        lock.lock(); defer { lock.unlock() }
        if let cached { return cached }
        var q = query()
        q[kSecReturnRef as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &item)
        let key: SecKey
        if status == errSecSuccess, let item, CFGetTypeID(item) == SecKeyGetTypeID() {
            key = item as! SecKey
        } else if status == errSecItemNotFound {
            let attrs: [String: Any] = [
                kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
                kSecAttrKeySizeInBits as String: 256,
                kSecPrivateKeyAttrs as String: [
                    kSecAttrIsPermanent as String: true,
                    kSecAttrApplicationTag as String: tag,
                    kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                ] as [String: Any],
            ]
            var error: Unmanaged<CFError>?
            guard let made = SecKeyCreateRandomKey(attrs as CFDictionary, &error) else {
                throw Failure(description: "No device key could be made (\(error.map { "\($0.takeRetainedValue())" } ?? "?"))")
            }
            key = made
        } else {
            throw Failure(description: "The Keychain didn't answer (\(status)). Unlock the phone and try again.")
        }
        guard let id = RemoteIdentity(privateKey: key) else { throw Failure(description: "The device key couldn't make a certificate") }
        cached = id
        return id
    }
}

// MARK: - Saved Macs

/// A Mac this device paired with: what a session pins and how the Mac is recognised on the network.
struct SillSavedMac: Codable {
    var macID: String
    var name: String            // the Mac's name as its pairing gave it
    var bonjourName: String     // the Bonjour name it was paired under
    var fingerprint: String     // base64url SHA-256 of the Mac's key (the pin)
    var recognitionKey: String? // base64url; resolves the TXT `r` tag
    /// For waking it (Wake on LAN): the hardware address of its network port ("aa:bb:cc:dd:ee:ff"), typed in by
    /// the person (Sill doesn't advertise it and iOS can't look it up), and its last IPv4 address on the LAN.
    var wakeAddress: String?
    var lastIP: String?
    /// The Mac's device on the wake helper (SillWakeHelper), and its name there.
    var helperDevice: String?
    var helperDeviceName: String?
}

enum SillSavedMacs {
    private static let key = "SillSavedMacs"
    static func load() -> [SillSavedMac] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([SillSavedMac].self, from: data) else { return [] }
        return list
    }
    static func save(_ list: [SillSavedMac]) {
        UserDefaults.standard.set(try? JSONEncoder().encode(list), forKey: key)
    }
}

// MARK: - What Objective-C sees

/// One Sill Mac on the host list.
@objc(SillMac) public final class SillMac: NSObject {
    @objc public let name: String          // Bonjour name, also the key the hub's calls take
    @objc public let paired: Bool
    @objc public let online: Bool
    /// "plain", "open" (pairing not required) or "pairing" (paired devices only); "" when offline.
    @objc public let door: String
    init(name: String, paired: Bool, online: Bool, door: String) {
        self.name = name; self.paired = paired; self.online = online; self.door = door
    }
}

@objc(SillHub) public final class SillHub: NSObject {
    @objc public static let shared = SillHub()

    /// Runs on the main queue whenever `macs` changes.
    @objc public var onChange: (() -> Void)?

    private let queue = DispatchQueue(label: "sill.hub")
    private var browser: NWBrowser?
    /// Looks over Direct Wireless (AWDL) too. Run only while a paired Mac isn't on the network: AWDL
    /// makes the radio hop channels, which makes a network session stutter (as Sill's app does).
    private var nearbyBrowser: NWBrowser?
    typealias Row = (endpoint: NWEndpoint, door: HomeDoorTXT.Door, tag: String?, peerToPeer: Bool)
    /// Main queue only: what each browser lists, by Bonjour name.
    private var network: [String: Row] = [:]
    private var nearby: [String: Row] = [:]
    /// A Mac on the network is reached there; one seen only nearby, over Direct Wireless.
    private var found: [String: Row] { nearby.merging(network) { _, net in net } }

    /// Whether to look for paired Macs over Direct Wireless when they aren't on the network.
    @objc public static var nearbyAllowed: Bool {
        get { UserDefaults.standard.object(forKey: "SillNearby") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "SillNearby"); DispatchQueue.main.async { shared.considerNearby() } }
    }
    private var saved = SillSavedMacs.load()

    private static func main(_ block: @escaping () -> Void) { DispatchQueue.main.async(execute: block) }

    // MARK: Discovery

    @objc public func start() {
        guard browser == nil else { return }
        browser = makeBrowser(peerToPeer: false)
        // Give the network a moment to list the Macs before looking nearby
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.considerNearby() }
    }

    /// Starts the nearby browser when a paired Mac isn't on the network, stops it when all are (or
    /// a session is open: it then only costs the session smoothness). Main queue.
    func considerNearby() {
        let missing = saved.contains { mac in !network.keys.contains { savedMac(forBonjourName: $0)?.macID == mac.macID } }
        let want = browser != nil && Self.nearbyAllowed && missing && !sessionOpen
        if want, nearbyBrowser == nil {
            NSLog("Sill: looking for Macs over Direct Wireless")
            nearbyBrowser = makeBrowser(peerToPeer: true)
        } else if !want, let b = nearbyBrowser {
            b.cancel()
            nearbyBrowser = nil
            nearby = [:]
            onChange?()
        }
    }

    /// Set by a session while it runs.
    var sessionOpen = false { didSet { considerNearby() } }

    private func makeBrowser(peerToPeer: Bool) -> NWBrowser {
        let params = NWParameters()
        params.includePeerToPeer = peerToPeer
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: "_sill._tcp", domain: "local."), using: params)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            var next: [String: Row] = [:]
            for r in results {
                guard case .service(let name, _, _, _) = r.endpoint else { continue }
                var door = HomeDoorTXT.Door.plain
                var tag: String?
                if case .bonjour(let txt) = r.metadata {
                    door = HomeDoorTXT.door(txt)
                    if case .string(let t)? = txt.getEntry(for: "r") { tag = t }
                }
                next[name] = (r.endpoint, door, tag, peerToPeer)
            }
            SillHub.main {
                guard let self else { return }
                if peerToPeer {
                    // The nearby browser lists network Macs too: keep only the ones it alone sees
                    self.nearby = next
                } else {
                    self.network = next
                    self.considerNearby()
                }
                self.onChange?()
            }
        }
        b.stateUpdateHandler = { state in
            if case .failed(let error) = state { NSLog("Sill: \(peerToPeer ? "nearby " : "")browser failed: \(error)") }
        }
        b.start(queue: queue)
        return b
    }

    @objc public func stop() {
        browser?.cancel()
        browser = nil
        considerNearby()
    }

    /// Whether a Mac on the list is reached over Direct Wireless (seen only nearby).
    @objc public func isNearby(_ name: String) -> Bool { network[name] == nil && nearby[name] != nil }

    /// The saved Mac a Bonjour row is: by its recognition tag when it carries one we can resolve,
    /// else by the name it was paired under.
    private func savedMac(forBonjourName name: String) -> SillSavedMac? {
        if let tag = found[name]?.tag {
            for mac in saved {
                if let k = mac.recognitionKey.flatMap(Base64URL.decode), RecognitionTag.matches(tag, recognitionKey: k) { return mac }
            }
        }
        return saved.first { $0.bonjourName == name }
    }

    /// Every Mac to show: those found now, then saved ones not seen (offline). Main queue.
    @objc public var macs: [SillMac] {
        var list: [SillMac] = []
        var shown = Set<String>()
        for (name, row) in found.sorted(by: { $0.key < $1.key }) {
            let mac = savedMac(forBonjourName: name)
            if let mac { shown.insert(mac.macID) }
            let door: String
            switch row.door { case .plain: door = "plain"; case .open: door = "open"; case .pairingRequired: door = "pairing" }
            list.append(SillMac(name: name, paired: mac != nil, online: true, door: door))
        }
        for mac in saved where !shown.contains(mac.macID) {
            list.append(SillMac(name: mac.bonjourName, paired: true, online: false, door: ""))
        }
        return list
    }

    // MARK: Waking a sleeping Mac (Wake on LAN)

    /// The wake address saved for this Mac, or nil.
    @objc public func wakeAddress(_ name: String) -> String? { savedMac(forBonjourName: name)?.wakeAddress }

    /// Saves (or clears, with "") the Mac's hardware address; false when it isn't one.
    @objc public func setWakeAddress(_ text: String, for name: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.isEmpty || SillWake.bytes(trimmed) != nil else { return false }
        updateSaved(name) { $0.wakeAddress = trimmed.isEmpty ? nil : SillWake.normalised(trimmed) }
        return true
    }

    /// The LAN address a session reached the Mac at, kept for the next wake.
    func remember(ip: String, for name: String) {
        DispatchQueue.main.async { self.updateSaved(name) { $0.lastIP = ip } }
    }

    private func updateSaved(_ name: String, _ change: (inout SillSavedMac) -> Void) {
        guard let mac = savedMac(forBonjourName: name), let i = saved.firstIndex(where: { $0.macID == mac.macID }) else { return }
        change(&saved[i])
        SillSavedMacs.save(saved)
    }

    /// The Mac's device on the wake helper, by its name there, or nil.
    @objc public func helperDeviceName(_ name: String) -> String? {
        guard let mac = savedMac(forBonjourName: name), mac.helperDevice != nil else { return nil }
        return mac.helperDeviceName ?? "a device"
    }

    /// Wakes this Mac through the wake helper's device (nil: not through the helper).
    @objc public func setHelperDevice(_ device: SillWakeHelperDevice?, for name: String) {
        updateSaved(name) { $0.helperDevice = device?.id; $0.helperDeviceName = device?.name }
    }

    /// Whether this phone has any way to wake the Mac.
    @objc public func canWake(_ name: String) -> Bool {
        guard let mac = savedMac(forBonjourName: name) else { return false }
        return mac.wakeAddress != nil || (mac.helperDevice != nil && SillWakeHelper.shared.signedIn)
    }

    /// Wakes the Mac every way this phone can: its magic packet (three times, a second apart) and the wake helper.
    /// False when there is no way.
    @objc @discardableResult public func wake(_ name: String) -> Bool {
        guard let mac = savedMac(forBonjourName: name) else { return false }
        var any = false
        if let device = mac.helperDevice, SillWakeHelper.shared.signedIn {
            SillWakeHelper.shared.wake(device: device)
            any = true
        }
        if let address = mac.wakeAddress, let bytes = SillWake.bytes(address) {
            let ip = mac.lastIP
            DispatchQueue.global(qos: .userInitiated).async {
                for i in 0..<3 {
                    if i > 0 { Thread.sleep(forTimeInterval: 1) }
                    SillWake.send(bytes, lastIP: ip)
                }
            }
            any = true
        }
        return any
    }

    /// Waits on the main queue until the Mac is on the network (true) or `seconds` pass (false).
    @objc public func waitOnline(_ name: String, seconds: Double, completion: @escaping (Bool) -> Void) {
        let deadline = Date().addingTimeInterval(seconds)
        func look() {
            if found[name] != nil { completion(true); return }
            if Date() >= deadline { completion(false); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { look() }
        }
        look()
    }

    @objc public func forget(_ name: String) {
        if let mac = savedMac(forBonjourName: name) { saved.removeAll { $0.macID == mac.macID } }
        else { saved.removeAll { $0.bonjourName == name } }
        SillSavedMacs.save(saved)
        onChange?()
    }

    private var deviceName: String { UIDevice.current.name }
    private var deviceModel: String {
        var info = utsname(); uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    // MARK: Pairing

    /// Asks the Mac to pair. `completion(reason, message)`: reason "paired" (it paired at once),
    /// "shown" (the Mac shows a 12-digit code now), "openOnMac", "locked", "error", or the Mac's
    /// other reasons; message is text to show.
    @objc public func askToPair(_ name: String, completion: @escaping (String, String) -> Void) {
        guard let row = found[name] else { completion("error", "\(name) isn't on the network right now."); return }
        let request = PairRequest(method: PairRequest.ask, proof: "", name: deviceName, model: deviceModel)
        pairCall(endpoint: row.endpoint, peerToPeer: row.peerToPeer, build: { _, _ in request }) { result in
            switch result {
            case .failure(let error): completion("error", error.description)
            case .success(let (answer, fpMac, _)):
                if answer.ok {
                    // Paired with no code (Sill does this only over a USB cable).
                    self.store(answer, fpMac: fpMac, bonjourName: name)
                    completion("paired", "Paired with \(answer.name ?? name).")
                } else {
                    let reason = answer.reason ?? "closed"
                    completion(reason, Self.words(for: answer, mac: name))
                }
            }
        }
    }

    /// Sends the 12-digit code the Mac shows. `completion(ok, message)`.
    @objc public func submitCode(_ input: String, mac name: String, completion: @escaping (Bool, String) -> Void) {
        let code: String
        switch PairingCode.check(input) {
        case .success(let c): code = c
        case .failure(.length): completion(false, "A code has 12 digits."); return
        case .failure(.typo): completion(false, "That code has a typo. Check it against the Mac."); return
        }
        guard let row = found[name] else { completion(false, "\(name) isn't on the network right now."); return }
        var key: SymmetricKeyBox?
        let deviceName = self.deviceName, deviceModel = self.deviceModel
        pairCall(endpoint: row.endpoint, peerToPeer: row.peerToPeer, build: { fpMac, fpDevice in
            // 600,000 PBKDF2 rounds: this closure runs off the main queue.
            guard let k = PairingProof.codeKey(code: code, macFingerprint: fpMac) else { return nil }
            key = SymmetricKeyBox(k)
            let proof = PairingProof.deviceProof(key: k, deviceFingerprint: fpDevice, macFingerprint: fpMac)
            return PairRequest(method: PairRequest.code, proof: Base64URL.encode(proof), name: deviceName, model: deviceModel)
        }) { result in
            switch result {
            case .failure(let error): completion(false, error.description)
            case .success(let (answer, fpMac, fpDevice)):
                guard answer.ok else { completion(false, Self.words(for: answer, mac: name)); return }
                guard let k = key?.key, let proof = answer.proof.flatMap(Base64URL.decode),
                      PairingProof.isValidMacProof(proof, key: k, macFingerprint: fpMac, deviceFingerprint: fpDevice) else {
                    completion(false, "The Mac's answer didn't prove it saw the code. Nothing was saved.")
                    return
                }
                self.store(answer, fpMac: fpMac, bonjourName: name)
                completion(true, "Paired with \(answer.name ?? name).")
            }
        }
    }

    private final class SymmetricKeyBox { let key: SymmetricKey; init(_ k: SymmetricKey) { key = k } }

    private func store(_ answer: PairResult, fpMac: Data, bonjourName: String) {
        let mac = SillSavedMac(macID: answer.macID ?? MacID.make(fingerprint: fpMac), name: answer.name ?? bonjourName,
                               bonjourName: bonjourName, fingerprint: Base64URL.encode(fpMac), recognitionKey: answer.recognitionKey)
        saved.removeAll { $0.macID == mac.macID || $0.bonjourName == bonjourName }
        saved.append(mac)
        SillSavedMacs.save(saved)
        onChange?()
    }

    private static func words(for answer: PairResult, mac: String) -> String {
        if let text = answer.unknownReasonMessage { return text }
        switch answer.reason {
        case PairResult.shown?: return "\(mac) is showing a pairing code."
        case PairResult.openOnMac?: return "On \(mac), open Sill's menu and choose Pair iPhone or iPad…, then type the code it shows."
        case PairResult.locked?: return "\(mac) is locked. Unlock it and try again."
        case PairResult.code?:
            let left = answer.triesLeft.map { " \($0) tries left." } ?? ""
            return "That code didn't match.\(left)"
        case PairResult.expired?: return "The code expired. Ask again for a new one."
        case PairResult.busy?:
            let wait = answer.retryAfter.map { " Try again in \(Int($0.rounded(.up))) s." } ?? ""
            return "\(mac) is busy.\(wait)"
        case PairResult.stopped?: return "Pairing was stopped on \(mac)."
        default: return "\(mac) closed the pairing. Open Pair iPhone or iPad… on the Mac and try again."
        }
    }

    struct CallError: Error, CustomStringConvertible { let description: String }

    /// One pairing connection: TLS `sill-pair/1`, any P-256 key accepted, one PairRequest out and one
    /// PairResult back. `build` gets (fp_mac, fp_device) from the live TLS session and runs on the
    /// hub's queue. The result arrives on the main queue with both fingerprints.
    private func pairCall(endpoint: NWEndpoint, peerToPeer: Bool = false, build: @escaping (Data, Data) -> PairRequest?,
                          completion: @escaping (Result<(PairResult, Data, Data), CallError>) -> Void) {
        let identity: RemoteIdentity
        do { identity = try SillDeviceIdentity.loadOrCreate() }
        catch { completion(.failure(CallError(description: "\(error)"))); return }
        let params = Self.tlsParameters(identity: identity, alpn: RemoteTLS.pairingALPN, pin: nil, queue: queue,
                                        connectTimeout: RemoteTLS.dialTimeout, peerToPeer: peerToPeer)
        let connection = NWConnection(to: endpoint, using: params)
        var done = false
        var reader: MessageReader?
        let finish: (Result<(PairResult, Data, Data), CallError>) -> Void = { result in
            guard !done else { return }
            done = true
            reader = nil
            connection.cancel()
            SillHub.main { completion(result) }
        }
        connection.stateUpdateHandler = { [queue] state in
            switch state {
            case .ready:
                guard let fpMac = RemoteTLS.peerFingerprint(connection) else { finish(.failure(CallError(description: "The Mac's key isn't P-256."))); return }
                queue.async {
                    guard let request = build(fpMac, identity.fingerprint) else { finish(.failure(CallError(description: "The proof couldn't be made."))); return }
                    let message = StreamMessage(kind: .pairRequest, timestamp: Date().timeIntervalSince1970, isKeyframe: false, payload: Wire.encode(request))
                    connection.send(content: message.serialized(), completion: .contentProcessed { _ in })
                    reader = MessageReader(connection: connection, stillReads: { !done }, onBytes: { _ in },
                        onMessage: { header, payload in
                            guard header.kind == .pairResult else { return }
                            guard let answer = Wire.decode(PairResult.self, from: payload) else {
                                finish(.failure(CallError(description: "The Mac's answer couldn't be read."))); return
                            }
                            finish(.success((answer, fpMac, identity.fingerprint)))
                        },
                        onEnd: { _ in finish(.failure(CallError(description: "The Mac closed the connection without an answer."))) })
                    reader?.start()
                }
            case .failed(let error), .waiting(let error):
                finish(.failure(CallError(description: Self.describe(error))))
            default: break
            }
        }
        connection.start(queue: queue)
        // 600k PBKDF2 rounds plus the Mac's own check: allow time.
        queue.asyncAfter(deadline: .now() + 40) { finish(.failure(CallError(description: "The Mac didn't answer in time."))) }
    }

    // MARK: Session (step 1: a check that the Mac admits us)

    /// Opens a session to a paired Mac, waits for its first window list and closes again.
    /// `completion(ok, message)`.
    /// A session connection to a Mac (`sill/1`, pinned to its saved key; plain TCP on a plain door),
    /// not started, with the hello already queued so it goes first (spec §4). Main queue.
    func sessionConnection(_ name: String, queue: DispatchQueue, onPinRefused: @escaping () -> Void) -> Result<NWConnection, CallError> {
        guard let row = found[name] else { return .failure(CallError(description: "\(name) isn't on the network right now.")) }
        let pin = savedMac(forBonjourName: name).flatMap { Base64URL.decode($0.fingerprint) }
        if pin == nil && row.door == .pairingRequired { return .failure(CallError(description: "\(name) isn't paired yet.")) }
        let params: NWParameters
        if row.door == .plain {
            let tcp = NWProtocolTCP.Options(); tcp.noDelay = true
            params = NWParameters(tls: nil, tcp: tcp)
            params.includePeerToPeer = row.peerToPeer
        } else {
            let identity: RemoteIdentity
            do { identity = try SillDeviceIdentity.loadOrCreate() }
            catch { return .failure(CallError(description: "\(error)")) }
            params = Self.tlsParameters(identity: identity, alpn: RemoteTLS.sessionALPN, pin: pin, queue: queue,
                                        connectTimeout: RemoteTLS.dialTimeout, peerToPeer: row.peerToPeer, onPinRefused: onPinRefused)
        }
        params.serviceClass = .interactiveVideo
        let connection = NWConnection(to: row.endpoint, using: params)
        let hello = Hello(appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
                          protocol: SillProtocol.current, device: deviceModel)
        Self.send(.hello, Wire.encode(hello), on: connection)
        return .success(connection)
    }

    static let pinRefusedText = "answered with a different key than when it was paired. Forget it and pair again."

    @objc public func checkSession(_ name: String, completion: @escaping (Bool, String) -> Void) {
        var done = false
        var reader: MessageReader?
        var connection: NWConnection?
        let finish: (Bool, String) -> Void = { ok, text in
            guard !done else { return }
            done = true
            reader = nil
            connection?.cancel()
            SillHub.main { completion(ok, text) }
        }
        switch sessionConnection(name, queue: queue, onPinRefused: { finish(false, "\(name) \(SillHub.pinRefusedText)") }) {
        case .failure(let e): completion(false, e.description); return
        case .success(let c): connection = c
        }
        guard let connection else { return }
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                let screen = UIScreen.main.bounds.size
                Self.send(.viewport, Wire.encode(Viewport(width: Double(screen.width), height: Double(screen.height / 2), scale: nil)), on: connection)
                reader = MessageReader(connection: connection, stillReads: { !done }, onBytes: { _ in },
                    onMessage: { header, payload in
                        switch header.kind {
                        case .windowList:
                            guard let list = Wire.decode(WindowList.self, from: payload) else { finish(false, "The window list couldn't be read."); return }
                            let version = list.hostVersion.map { ", Sill \($0)" } ?? ""
                            finish(true, "Connected to \(list.macName)\(version): \(list.windows.count) windows open.")
                        case .goodbye:
                            let bye = Wire.decode(Goodbye.self, from: payload)
                            if bye?.reason == "pairingRequired" || bye?.reason == "removed" { SillHub.main { self?.forget(name) } }
                            finish(false, "\(name) said goodbye: \(bye?.message ?? bye?.reason ?? "no reason").")
                        default: break
                        }
                    },
                    onEnd: { end in finish(false, "\(name) closed the connection before admitting this device (\(end)).") })
                reader?.start()
            case .failed(let error), .waiting(let error):
                finish(false, Self.describe(error))
            default: break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 15) { finish(false, "\(name) didn't admit this device in time.") }
    }

    static func send(_ kind: StreamMessageKind, _ payload: Data, on connection: NWConnection) {
        let message = StreamMessage(kind: kind, timestamp: Date().timeIntervalSince1970, isKeyframe: false, payload: payload)
        connection.send(content: message.serialized(), completion: .contentProcessed { _ in })
    }

    // MARK: TLS (as Sill's DeviceTLS)

    static func tlsParameters(identity: RemoteIdentity, alpn: String, pin: Data?, queue: DispatchQueue,
                              connectTimeout: Int? = nil, peerToPeer: Bool = false, onPinRefused: (() -> Void)? = nil) -> NWParameters {
        let tls = RemoteTLS.options(identity: identity.tls, role: .client(alpn: alpn), verify: { fp in
            guard let pin else { return fp != nil }
            guard fp == pin else { onPinRefused?(); return false }
            return true
        }, queue: queue)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        if let connectTimeout { tcp.connectionTimeout = connectTimeout }
        return RemoteTLS.parameters(tls: tls, tcp: tcp, peerToPeer: peerToPeer)
    }

    static func describe(_ error: NWError) -> String {
        switch RemoteTLS.status(of: error) ?? 0 {
        case -9825: return "The Mac refused this device's certificate: it isn't paired (or was removed on the Mac)."
        case -9808: return "The Mac's key didn't match the one saved when pairing."
        case -9838: return "The Mac doesn't speak this Sill protocol."
        case -9836: return "The Mac's door isn't TLS."
        default: return "Connection failed: \(error)"
        }
    }
}

// MARK: - Wake on LAN

/// A magic packet (6 bytes of 0xFF, then the hardware address 16 times) sent over UDP to the Mac's last LAN address
/// (its Wi-Fi keeps answering for it while it sleeps, with Wake for network access on), that address's /24 broadcast
/// and the network's broadcast, on ports 9 and 7. Broadcasts may need an entitlement iOS hasn't given this app; they
/// fail quietly then, and the unicast still goes.
enum SillWake {
    static func bytes(_ text: String) -> [UInt8]? {
        let parts = text.split(whereSeparator: { $0 == ":" || $0 == "-" })
        let hex: [Substring]
        if parts.count == 6 { hex = parts }
        else if parts.count == 1, text.count == 12 {
            hex = stride(from: 0, to: 12, by: 2).map { i in
                let a = text.index(text.startIndex, offsetBy: i)
                return text[a..<text.index(a, offsetBy: 2)]
            }
        } else { return nil }
        let out = hex.compactMap { $0.count <= 2 ? UInt8($0, radix: 16) : nil }
        return out.count == 6 ? out : nil
    }

    static func normalised(_ text: String) -> String {
        (bytes(text) ?? []).map { String(format: "%02x", $0) }.joined(separator: ":")
    }

    static func send(_ mac: [UInt8], lastIP: String?) {
        let packet = [UInt8](repeating: 0xFF, count: 6) + Array([[UInt8]](repeating: mac, count: 16).joined())
        var targets = ["255.255.255.255"]
        if let ip = lastIP {
            targets.insert(ip, at: 0)
            let quad = ip.split(separator: ".")
            if quad.count == 4 { targets.insert(quad[0..<3].joined(separator: ".") + ".255", at: 1) }
        }
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
        for target in targets {
            for port: UInt16 in [9, 7] {
                var addr = sockaddr_in()
                addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = port.bigEndian
                guard inet_pton(AF_INET, target, &addr.sin_addr) == 1 else { continue }
                _ = packet.withUnsafeBytes { buf in
                    withUnsafePointer(to: &addr) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                            sendto(fd, buf.baseAddress, buf.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Wake Helper (UpSnap)

/// One device an UpSnap server knows.
@objc public final class SillWakeHelperDevice: NSObject {
    @objc public let id: String
    @objc public let name: String
    @objc public let detail: String
    init(id: String, name: String, detail: String) { self.id = id; self.name = name; self.detail = detail }
}

/// An UpSnap server (https://github.com/seriousm4x/UpSnap) on the Mac's home network sends the magic packet for this
/// phone: it can broadcast there, which iOS won't let this app do, and over Tailscale it can be reached from anywhere.
/// Signed in once with an UpSnap user (best one allowed to wake only the Macs it needs); the address and user are kept
/// in the app's settings, the password in the Keychain. UpSnap is PocketBase: `auth-with-password` gives a token,
/// `GET /api/upsnap/wake/{id}` with it wakes a device.
@objc public final class SillWakeHelper: NSObject {
    @objc public static let shared = SillWakeHelper()
    private static let urlKey = "SillWakeHelperURL"
    private static let userKey = "SillWakeHelperUser"
    private static let collectionKey = "SillWakeHelperCollection"
    private static let service = "Moonlight Fork Wake Helper"
    private var token: String?

    @objc public var url: String? { UserDefaults.standard.string(forKey: Self.urlKey) }
    @objc public var user: String? { UserDefaults.standard.string(forKey: Self.userKey) }
    @objc public var signedIn: Bool { url != nil && user != nil && password != nil }

    /// "wol.example.ts.net" or "https://wol.example.ts.net/" → "https://wol.example.ts.net"
    static func normalisedURL(_ text: String) -> String {
        var s = text.trimmingCharacters(in: .whitespaces)
        if !s.contains("://") { s = "https://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    /// Signs in to the helper and keeps it; `completion` gets nil, or what went wrong, on the main queue.
    @objc public func signIn(url: String, user: String, password: String, completion: @escaping (String?) -> Void) {
        let base = Self.normalisedURL(url)
        let who = user.trimmingCharacters(in: .whitespaces)
        authenticate(base: base, user: who, password: password, collections: ["users", "_superusers"]) { error in
            if error == nil {
                UserDefaults.standard.set(base, forKey: Self.urlKey)
                UserDefaults.standard.set(who, forKey: Self.userKey)
                Self.savePassword(password, user: who)
            }
            DispatchQueue.main.async { completion(error) }
        }
    }

    @objc public func signOut() {
        if let user { Self.savePassword(nil, user: user) }
        UserDefaults.standard.removeObject(forKey: Self.urlKey)
        UserDefaults.standard.removeObject(forKey: Self.userKey)
        UserDefaults.standard.removeObject(forKey: Self.collectionKey)
        token = nil
    }

    /// The devices this user may see, by name; on the main queue.
    @objc public func devices(_ completion: @escaping ([SillWakeHelperDevice]?, String?) -> Void) {
        call("/api/collections/devices/records?perPage=200&sort=name", timeout: 15) { data, error in
            var list: [SillWakeHelperDevice]?
            var problem = error
            if let data {
                if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let items = json["items"] as? [[String: Any]] {
                    list = items.compactMap { item in
                        guard let id = item["id"] as? String else { return nil }
                        let parts = [item["ip"] as? String, item["mac"] as? String].compactMap { $0 }.filter { !$0.isEmpty }
                        return SillWakeHelperDevice(id: id, name: item["name"] as? String ?? id, detail: parts.joined(separator: " · "))
                    }
                } else { problem = "The helper's answer wasn't a device list." }
            }
            DispatchQueue.main.async { completion(list, problem) }
        }
    }

    /// Asks the helper to wake a device. UpSnap answers once the device is up (or gives up), so this doesn't wait.
    func wake(device id: String) {
        call("/api/upsnap/wake/\(id)", timeout: 120) { _, error in
            if let error { NSLog("Sill: the wake helper couldn't wake \(id): \(error)") }
        }
    }

    // MARK: Requests

    /// A signed-in GET; signs in again once if the token is missing or has run out. `done` runs off the main queue.
    private func call(_ path: String, timeout: TimeInterval, retried: Bool = false, done: @escaping (Data?, String?) -> Void) {
        guard let base = url, let user, let password else { done(nil, "Not signed in to a wake helper."); return }
        guard let token else {
            if retried { done(nil, "Couldn't sign in to the wake helper."); return }
            let collections = [UserDefaults.standard.string(forKey: Self.collectionKey) ?? "users", "_superusers"]
            authenticate(base: base, user: user, password: password, collections: collections) { error in
                if let error { done(nil, error); return }
                self.call(path, timeout: timeout, retried: true, done: done)
            }
            return
        }
        guard let u = URL(string: base + path) else { done(nil, "The helper's address isn't a web address."); return }
        var req = URLRequest(url: u, timeoutInterval: timeout)
        req.setValue(token, forHTTPHeaderField: "Authorization")
        URLSession.shared.dataTask(with: req) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if (status == 401 || status == 403) && !retried {
                self.token = nil
                self.call(path, timeout: timeout, retried: true, done: done)
                return
            }
            if let error { done(nil, error.localizedDescription); return }
            if status != 200 { done(nil, Self.message(data) ?? "The helper answered \(status)."); return }
            done(data, nil)
        }.resume()
    }

    /// Tries each PocketBase collection in turn (an UpSnap user, then an UpSnap admin).
    private func authenticate(base: String, user: String, password: String, collections: [String], done: @escaping (String?) -> Void) {
        guard let first = collections.first else { done("The helper didn't accept that user and password."); return }
        guard let u = URL(string: "\(base)/api/collections/\(first)/auth-with-password") else { done("The helper's address isn't a web address."); return }
        var req = URLRequest(url: u, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: ["identity": user, "password": password])
        URLSession.shared.dataTask(with: req) { data, response, error in
            if let error { done(error.localizedDescription); return }
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200, let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let t = json["token"] as? String {
                self.token = t
                UserDefaults.standard.set(first, forKey: Self.collectionKey)
                done(nil)
                return
            }
            if status == 400 || status == 404 {
                self.authenticate(base: base, user: user, password: password, collections: Array(collections.dropFirst()), done: done)
                return
            }
            done(Self.message(data) ?? "The helper answered \(status).")
        }.resume()
    }

    private static func message(_ data: Data?) -> String? {
        guard let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return json["message"] as? String
    }

    // MARK: Keychain

    private var password: String? {
        guard let user else { return nil }
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
                                kSecAttrAccount as String: user, kSecReturnData as String: true]
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func savePassword(_ password: String?, user: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: user]
        SecItemDelete(q as CFDictionary)
        guard let password else { return }
        var add = q
        add[kSecValueData as String] = Data(password.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }
}

// MARK: - The PC helper (Freyia's wow_helper.py, port 8744)

/// One installed Steam game the PC's helper lists.
@objc public final class HostHelperGame: NSObject {
    @objc public let id: Int
    @objc public let name: String
    @objc public init(id: Int, name: String) { self.id = id; self.name = name }
}

/// The helper on a Windows host (port 8744: the WoW companion, the System tab, the Star Citizen
/// grid and Steam games). Reading needs nothing; actions need the shared key (1Password item
/// "Freyia helper key"), kept in the Keychain once entered.
@objc public final class HostHelper: NSObject {
    @objc public static let shared = HostHelper()
    @objc public static let port = 8744
    private static let service = "Moonlight Fork PC Helper"

    /// The stream host's address without a port ("10.0.0.5:47989" -> "10.0.0.5"), bracketed if IPv6.
    @objc public static func base(_ address: String) -> URL? {
        var host = address
        if host.split(separator: ":").count == 2 { host = String(host.split(separator: ":")[0]) }
        if host.contains(":") && !host.hasPrefix("[") { host = "[\(host)]" }
        return URL(string: "http://\(host):\(port)")
    }

    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 4
        c.timeoutIntervalForResource = 8
        return URLSession(configuration: c)
    }()

    /// The host's installed Steam games, most recently played first; nil (on the main queue) when
    /// the host has no helper or no Steam.
    @objc public func games(address: String, completion: @escaping ([HostHelperGame]?) -> Void) {
        guard let url = Self.base(address)?.appendingPathComponent("steam/games") else { completion(nil); return }
        session.dataTask(with: url) { data, response, _ in
            var out: [HostHelperGame]?
            if (response as? HTTPURLResponse)?.statusCode == 200, let data,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let list = json["games"] as? [[String: Any]] {
                out = list.compactMap { g in
                    guard let id = g["id"] as? Int, let name = g["name"] as? String else { return nil }
                    return HostHelperGame(id: id, name: name)
                }
            }
            DispatchQueue.main.async { completion(out) }
        }.resume()
    }

    @objc public func coverURL(address: String, game: Int) -> URL? {
        Self.base(address)?.appendingPathComponent("steam/cover/\(game).jpg")
    }

    private let covers = NSCache<NSURL, UIImage>()

    /// A game's cover, from memory or the helper; nil when it has none.
    @objc public func cover(address: String, game: Int, completion: @escaping (UIImage?) -> Void) {
        guard let url = coverURL(address: address, game: game) else { completion(nil); return }
        if let hit = covers.object(forKey: url as NSURL) { completion(hit); return }
        session.dataTask(with: url) { [weak self] data, response, _ in
            var image: UIImage?
            if (response as? HTTPURLResponse)?.statusCode == 200, let data { image = UIImage(data: data) }
            if let image { self?.covers.setObject(image, forKey: url as NSURL) }
            DispatchQueue.main.async { completion(image) }
        }.resume()
    }

    /// Starts a game in Big Picture. `completion` (main queue): 200 when started, 401 when the key is
    /// missing or wrong, 0 when the helper didn't answer, else the helper's status.
    @objc public func launch(address: String, game: Int, completion: @escaping (Int) -> Void) {
        post(address: address, path: "steam/launch", body: ["id": game], completion: completion)
    }

    private func post(address: String, path: String, body: [String: Any], completion: @escaping (Int) -> Void) {
        guard let url = Self.base(address)?.appendingPathComponent(path) else { completion(0); return }
        var r = URLRequest(url: url)
        r.httpMethod = "POST"
        r.setValue("1", forHTTPHeaderField: "X-Sys")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let key { r.setValue(key, forHTTPHeaderField: "X-Helper-Key") }
        r.httpBody = try? JSONSerialization.data(withJSONObject: body)
        session.dataTask(with: r) { data, response, _ in
            var status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200, let data, let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               json["ok"] as? Bool == false { status = 500 }
            DispatchQueue.main.async { completion(status) }
        }.resume()
    }

    // MARK: The key (one for every helper)

    @objc public var key: String? {
        get {
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
                                    kSecAttrAccount as String: "key", kSecReturnData as String: true]
            var item: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
            return String(data: data, encoding: .utf8)
        }
        set {
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
                                    kSecAttrAccount as String: "key"]
            SecItemDelete(q as CFDictionary)
            let v = newValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !v.isEmpty else { return }
            var add = q
            add[kSecValueData as String] = Data(v.utf8)
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    /// For the helper's own pages in the app: sets window.HELPER_KEY so their actions carry it.
    @objc public func pageScript() -> String {
        guard let key, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else { return "" }
        return "window.HELPER_KEY='\(key)';"
    }
}
