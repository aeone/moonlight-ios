// A streaming session with a Sill Mac, shown in Moonlight's StreamView.
// The picture goes into an AVSampleBufferDisplayLayer added to the StreamView, which already sizes
// and zooms every such layer it holds (StreamView -layoutSubviews), so the laptop view and zoom work
// as for a Moonlight host. Decode follows Sill's iOSClient/HEVCDisplayView.swift (Apache-2.0):
// the host sends hvcC-style frames (length-prefixed NALs), so they go to the layer as they are.
// Callbacks to Objective-C arrive on the main queue. See docs/SILL-CLIENT-SPEC.md §4-5.

import Foundation
import Network
import AVFoundation
import CoreMedia
import UIKit
import StreamProtocol

@objc(SillSession) public final class SillSession: NSObject {
    private let name: String
    private weak var view: UIView?
    private let queue = DispatchQueue(label: "sill.session", qos: .userInteractive)

    /// Admitted: the Mac sent its first window list.
    @objc public var onStarted: (() -> Void)?
    /// The first picture is on screen.
    @objc public var onFirstFrame: (() -> Void)?
    /// The video's size in pixels, whenever it changes.
    @objc public var onVideoSize: ((Int, Int) -> Void)?
    /// The session ended by itself; the text says why. Not called after `stop`.
    @objc public var onEnded: ((String) -> Void)?
    /// A second layer that gets every frame too (the zoom view's minimap); nil when there is none.
    @objc public var mirrorLayer: (() -> AVSampleBufferDisplayLayer?)?

    // The session queue owns these.
    private var connection: NWConnection?
    private var reader: MessageReader?
    private var ended = false
    private var admitted = false
    private var formatDesc: CMVideoFormatDescription?
    private var lastSets: Data?
    private var waitingForKeyframe = true
    private var shown = false
    private var lastBytesAt = Date()
    private var lastKeyframeAsk = Date.distantPast
    private var timer: DispatchSourceTimer?
    private var framesThisSecond = 0
    private var lastRTT = 0
    private var lastFrameAgeMs = 0
    private var viewport: (Double, Double)?
    private var sentViewport: (Double, Double)?
    private var videoDims: (Int, Int) = (1920, 1080)
    private var videoDimsMain: (Int, Int) = (1920, 1080)

    // Input (SillInput.swift), on the session queue too.
    var inputQueue: DispatchQueue { queue }
    /// Where the pointer is, as a fraction of the picture.
    var cursor: (Double, Double) = (0.5, 0.5)
    private var movePending = false
    private var moveScheduled = false
    private var inputsSent = 0

    /// The windows, apps and menus, for the controls tab. Main queue.
    public let catalog = SillCatalog()
    private var menuToken = 0

    /// Main queue only.
    private let layer = AVSampleBufferDisplayLayer()
    /// The pointer: the host never draws the Mac's cursor into the video, so the client does.
    private let cursorLayer = CALayer()
    private var cursorHotspot = CGPoint(x: 1, y: 1)
    private var cursorSize = CGSize(width: 13, height: 20)   // Mac points
    private var drawnCursor: (Double, Double) = (0.5, 0.5)
    private var displayLink: CADisplayLink?

    @objc public init(macName: String, view: UIView) {
        self.name = macName
        self.view = view
        super.init()
        catalog.session = self
        layer.backgroundColor = UIColor.black.cgColor
        layer.videoGravity = .resize   // StreamView sizes the layer to the video's own aspect
        layer.isHidden = true
        view.layer.addSublayer(layer)
        cursorLayer.contents = Self.arrowImage().cgImage
        cursorLayer.contentsGravity = .resize
        cursorLayer.zPosition = 1000
        cursorLayer.isHidden = true
        view.layer.addSublayer(cursorLayer)
        view.setNeedsLayout()
        let link = CADisplayLink(target: CursorTick(self), selector: #selector(CursorTick.tick))
        link.add(to: .main, forMode: .common)
        displayLink = link
        NotificationCenter.default.addObserver(self, selector: #selector(desktopSizeChosen), name: Self.desktopSizeChanged, object: nil)
    }

    private func main(_ block: @escaping () -> Void) { DispatchQueue.main.async(execute: block) }

    // MARK: Lifecycle

    /// Main queue.
    @objc public func start() {
        let result = SillHub.shared.sessionConnection(name, queue: queue, onPinRefused: { [weak self] in
            guard let self else { return }
            self.queue.async { self.end("\(self.name) \(SillHub.pinRefusedText)") }
        })
        let c: NWConnection
        switch result {
        case .failure(let e): main { self.onEnded?(e.description) }; return
        case .success(let made): c = made
        }
        // A session over the network stops the nearby (AWDL) browser, which would make it stutter
        SillHub.shared.sessionOpen = !SillHub.shared.isNearby(name)
        queue.async {
            self.connection = c
            c.stateUpdateHandler = { [weak self] state in self?.stateChanged(state) }
            c.start(queue: self.queue)
            self.queue.asyncAfter(deadline: .now() + 15) { [weak self] in
                guard let self, !self.admitted else { return }
                self.end("\(self.name) didn't admit this device in time.")
            }
        }
    }

    /// Ends the session without calling `onEnded`. Main queue.
    @objc public func stop() {
        onEnded = nil
        SillHub.shared.sessionOpen = false
        queue.async { self.end(nil) }
        layer.flushAndRemoveImage()
        layer.removeFromSuperlayer()
        cursorLayer.removeFromSuperlayer()
        displayLink?.invalidate(); displayLink = nil
    }

    // MARK: Pointer drawing (main queue)

    /// Puts the pointer over the picture where the session's cursor is; every screen refresh, so it
    /// follows zoom and layout as well as moves.
    fileprivate func placeCursor() {
        guard shown, !layer.isHidden else { cursorLayer.isHidden = true; return }
        let f = layer.frame
        guard f.width > 1, f.height > 1 else { return }
        let (vw, _) = videoDimsMain
        let macPointsWide = Double(vw >= 2400 ? vw / 2 : max(vw, 1))
        let scale = max(0.8, Double(f.width) / macPointsWide)   // never smaller than readable
        let c = drawnCursor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorLayer.isHidden = false
        cursorLayer.frame = CGRect(x: f.minX + CGFloat(c.0) * f.width - cursorHotspot.x * CGFloat(scale),
                                   y: f.minY + CGFloat(c.1) * f.height - cursorHotspot.y * CGFloat(scale),
                                   width: cursorSize.width * CGFloat(scale), height: cursorSize.height * CGFloat(scale))
        CATransaction.commit()
    }

    private static func arrowImage() -> UIImage {
        let size = CGSize(width: 13, height: 20)
        return UIGraphicsImageRenderer(size: size).image { _ in
            let p = UIBezierPath()
            p.move(to: CGPoint(x: 1, y: 1)); p.addLine(to: CGPoint(x: 1, y: 16)); p.addLine(to: CGPoint(x: 5, y: 12.5))
            p.addLine(to: CGPoint(x: 8, y: 19)); p.addLine(to: CGPoint(x: 10.5, y: 18)); p.addLine(to: CGPoint(x: 7.5, y: 11.5))
            p.addLine(to: CGPoint(x: 12, y: 11.5)); p.close()
            UIColor.black.setFill(); p.fill()
            UIColor.white.setStroke(); p.lineWidth = 1.2; p.stroke()
        }
    }

    /// The size of the stream's area in points; sent to the Mac as the viewport (debounced).
    @objc public func setViewSize(_ size: CGSize) {
        guard size.width >= 1, size.height >= 1 else { return }
        let w = min(16384, max(1, Double(size.width).rounded())), h = min(16384, max(1, Double(size.height).rounded()))
        queue.async {
            self.viewport = (w, h)
            self.queue.asyncAfter(deadline: .now() + 0.3) { self.sendViewportIfChanged() }
        }
    }

    // MARK: Virtual Desktop size

    /// The sizes offered for the Virtual Desktop, in Mac points (each made at 2x), as "WxH"; "" fits this screen.
    @objc public static let desktopSizes = ["", "1280x800", "1440x900", "1512x982", "1680x1050", "1920x1080", "1920x1200", "2560x1440", "2560x1600"]
    static let desktopSizeKey = "SillDesktopSize"

    /// The size chosen ("" or "WxH"). Sill sizes its Virtual Desktop to the space a device says its picture has (its
    /// viewport's panel), with no field to ask for a size; so a size chosen here is what this device says it has. Sill
    /// makes the desktop that size at 2x (no side under 800 points), and fits windows on its Virtual Display to it too.
    /// The picture is scaled to the stream's area here as always. A Mac takes a new size the next time it makes the
    /// desktop, or at once while it shows it.
    @objc public static var desktopSize: String {
        get { UserDefaults.standard.string(forKey: desktopSizeKey) ?? "" }
        set {
            UserDefaults.standard.set(newValue, forKey: desktopSizeKey)
            NotificationCenter.default.post(name: desktopSizeChanged, object: nil)
        }
    }
    static let desktopSizeChanged = Notification.Name("SillDesktopSizeChanged")

    static func parseSize(_ s: String) -> (Double, Double)? {
        let p = s.split(separator: "x")
        guard p.count == 2, let w = Double(p[0]), let h = Double(p[1]), w >= 1, h >= 1 else { return nil }
        return (w, h)
    }

    @objc private func desktopSizeChosen() {
        queue.async { self.sentViewport = nil; self.sendViewportIfChanged() }
    }

    private func sendViewportIfChanged() {
        guard let c = connection, let v = viewport, !ended else { return }
        // A chosen size, turned to the stream area's shape
        var size = v
        var chosen = false
        if var s = Self.parseSize(Self.desktopSize) {
            if (v.1 > v.0) != (s.1 > s.0) { s = (s.1, s.0) }
            size = s
            chosen = true
        }
        if let s = sentViewport, s == size { return }
        sentViewport = size
        let screen = UIScreen.main
        let px = screen.nativeBounds.size
        // With a size chosen this device says it is no iPhone, so the Mac takes the size as it is (its iPhone rule
        // counts the phone's own pixels instead), and that its room is the size (no tap of the controls, so taken at once).
        let vp = Viewport(width: size.0, height: size.1, scale: nil, localCursor: false, fps: 60,
                          room: chosen ? ViewportRoom(width: size.0, height: size.1) : nil,
                          screen: ViewportScreen(pixelWidth: Int(px.width), pixelHeight: Int(px.height),
                                                 scale: Double(screen.scale), phone: chosen ? false : UIDevice.current.userInterfaceIdiom == .phone))
        SillHub.send(.viewport, Wire.encode(vp), on: c)
    }

    private func end(_ why: String?) {
        guard !ended else { return }
        ended = true
        timer?.cancel(); timer = nil
        reader = nil
        connection?.cancel(); connection = nil
        if let why { main { self.onEnded?(why) } }
    }

    // MARK: Connection

    private func stateChanged(_ state: NWConnection.State) {
        switch state {
        case .ready:
            guard let c = connection else { return }
            lastBytesAt = Date()
            if viewport == nil {
                let b = UIScreen.main.bounds.size
                viewport = (Double(b.width), Double(b.height / 2))
            }
            sendViewportIfChanged()
            reader = MessageReader(connection: c, stillReads: { [weak self] in !(self?.ended ?? true) },
                                   onBytes: { [weak self] _ in self?.lastBytesAt = Date() },
                                   onMessage: { [weak self] h, p in self?.received(h, p) },
                                   onEnd: { [weak self] end in
                                       guard let self else { return }
                                       switch end {
                                       case .tooBig: self.end("\(self.name) sent a message too big to read.")
                                       default: self.end(self.admitted ? "\(self.name) closed the connection." :
                                                            "\(self.name) closed the connection before admitting this device.")
                                       }
                                   })
            reader?.start()
            startTimer()
        case .failed(let error), .waiting(let error):
            end(SillHub.describe(error))
        default: break
        }
    }

    /// Pings (RTT and liveness), client stats, and the liveness check.
    private func startTimer() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        var ticks = 0
        t.schedule(deadline: .now() + 0.25, repeating: 0.25)
        t.setEventHandler { [weak self] in
            guard let self, let c = self.connection, !self.ended else { return }
            var now = Date().timeIntervalSince1970.bitPattern.bigEndian
            SillHub.send(.ping, Data(bytes: &now, count: 8), on: c)
            if Date().timeIntervalSince(self.lastBytesAt) > 6 {
                self.end("Lost the connection to \(self.name).")
                return
            }
            ticks += 1
            if ticks % 4 == 0 {
                let stats = ClientStats(fps: self.framesThisSecond, frameAgeMs: self.lastFrameAgeMs, rttMs: self.lastRTT,
                                        device: "Moonlight Fork")
                self.framesThisSecond = 0
                SillHub.send(.clientStats, Wire.encode(stats), on: c)
            }
        }
        timer = t
        t.resume()
    }

    private func received(_ header: StreamHeader, _ payload: Data) {
        switch header.kind {
        case .windowList:
            guard let list = Wire.decode(WindowList.self, from: payload) else { return }
            if !admitted {
                admitted = true
                main { self.onStarted?() }
                // Subscribe to the streamed app's menus (a kind 27 without an id)
                if let c = connection { SillHub.send(.fetchMenu, Wire.encode(FetchMenu(token: nextMenuToken())), on: c) }
            }
            main { self.catalog.apply(list) }
            if case .none = list.active, let c = connection {
                SillHub.send(.selectSource, Wire.encode(StreamSource.desktop), on: c)
            }
        case .parameterSets:
            guard payload != lastSets, let sets = ParameterSets(encoded: payload) else { return }
            makeFormat(sets, raw: payload)
        case .frame:
            framesThisSecond += 1
            lastFrameAgeMs = max(0, Int((Date().timeIntervalSince1970 - header.timestamp) * 1000))
            enqueue(payload, keyframe: header.isKeyframe)
        case .pong:
            guard payload.count == 8 else { return }
            let sent = Double(bitPattern: payload.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }.bigEndian)
            lastRTT = max(0, Int((Date().timeIntervalSince1970 - sent) * 1000))
        case .macPointer:
            // The Mac's own pointer (moved by its mouse, or where it landed): follow it, unless this
            // device has sent input the host hadn't read yet when it said so.
            guard let p = Wire.decode(MacPointer.self, from: payload), p.inside == true, let x = p.x, let y = p.y,
                  (p.seen ?? 0) >= inputsSent, !movePending else { return }
            cursor = (x, y)
            main { self.drawnCursor = (x, y) }
        case .thumbnail:
            guard let t = ImageBlob.decodeThumbnail(payload), let image = UIImage(data: t.jpeg) else { return }
            main { self.catalog.thumbnails[t.windowID] = image; self.catalog.post() }
        case .appList:
            guard let apps = Wire.decode([AppInfo].self, from: payload) else { return }
            main { self.catalog.apps = apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }; self.catalog.post() }
        case .appIcon:
            guard let i = ImageBlob.decodeIcon(payload), let image = UIImage(data: i.png) else { return }
            main { self.catalog.icons[i.bundleID] = image; self.catalog.post() }
        case .macMenu:
            guard let menu = Wire.decode(MacMenu.self, from: payload) else { return }
            main { self.catalog.apply(menu) }
        case .hostSettings:
            guard let state = Wire.decode(HostSettingsState.self, from: payload) else { return }
            main { self.catalog.apply(state) }
        case .cursorShape:
            guard let blob = CursorShapeBlob.decode(payload), let image = UIImage(data: blob.png),
                  blob.size.width > 0, blob.size.height > 0 else { return }
            main {
                self.cursorLayer.contents = image.cgImage
                self.cursorHotspot = blob.hotspot
                self.cursorSize = blob.size
            }
        case .goodbye:
            let bye = Wire.decode(Goodbye.self, from: payload)
            if bye?.reason == "pairingRequired" || bye?.reason == "removed" {
                let n = name
                main { SillHub.shared.forget(n) }
            }
            end("\(name) ended the session: \(bye?.message ?? bye?.reason ?? "no reason given").")
        default:
            break
        }
    }

    // MARK: Input

    /// Units for a relative move: a 960-wide picture, whatever the Mac's own size (1920 felt slow on Nyra).
    func videoAspectReference() -> (Double, Double) {
        let (w, h) = videoDims
        guard w > 0, h > 0 else { return (960, 540) }
        return (960, 960 * Double(h) / Double(w))
    }

    /// Moves the pointer; moves go out at most once every 8 ms. Session queue.
    func moveCursor(toX x: Double, y: Double) {
        cursor = (min(1, max(0, x)), min(1, max(0, y)))
        let c = cursor
        main { self.drawnCursor = c }
        movePending = true
        guard !moveScheduled else { return }
        moveScheduled = true
        queue.asyncAfter(deadline: .now() + 0.008) { [weak self] in
            guard let self else { return }
            self.moveScheduled = false
            self.flushMove()
        }
    }

    private func flushMove() {
        guard movePending else { return }
        movePending = false
        send(.pointer(.move, x: cursor.0, y: cursor.1))
    }

    /// Sends an event after any pending move, so a click lands where the pointer is. Session queue.
    func sendNow(_ event: InputEvent) {
        flushMove()
        send(event)
    }

    /// Strictly increasing per connection (the host echoes it in `answering`). Any queue.
    func nextMenuToken() -> Int {
        objc_sync_enter(self); defer { objc_sync_exit(self) }
        menuToken += 1
        return menuToken
    }

    /// A control message from the tab (any queue); `afterInput` sends any pending pointer move first.
    func sendControl(_ kind: StreamMessageKind, _ payload: Data, afterInput: Bool = false) {
        queue.async {
            if afterInput { self.flushMove() }
            guard self.admitted, !self.ended, let c = self.connection else { return }
            SillHub.send(kind, payload, on: c)
        }
    }

    private func send(_ event: InputEvent) {
        guard admitted, !ended, let c = connection else { return }
        inputsSent += 1
        SillHub.send(.input, Wire.encode(event), on: c)
    }

    // MARK: Video

    private func makeFormat(_ sets: ParameterSets, raw: Data) {
        guard sets.sets.count >= 3 else { return }
        var desc: CMFormatDescription?
        let status: OSStatus = sets.sets.withPointers { pointers, sizes in
            CMVideoFormatDescriptionCreateFromHEVCParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: pointers.count,
                                                                parameterSetPointers: pointers, parameterSetSizes: sizes,
                                                                nalUnitHeaderLength: Int32(sets.nalUnitHeaderLength),
                                                                extensions: nil, formatDescriptionOut: &desc)
        }
        guard status == noErr, let desc else { NSLog("Sill: format description failed: \(status)"); return }
        lastSets = raw
        formatDesc = desc
        waitingForKeyframe = true
        let dims = CMVideoFormatDescriptionGetDimensions(desc)
        videoDims = (Int(dims.width), Int(dims.height))
        main {
            self.videoDimsMain = (Int(dims.width), Int(dims.height))
            self.layer.flushAndRemoveImage()
            self.onVideoSize?(Int(dims.width), Int(dims.height))
        }
    }

    private func enqueue(_ data: Data, keyframe: Bool) {
        guard let desc = formatDesc else { return }
        if waitingForKeyframe {
            guard keyframe else { askKeyframe(); return }
            waitingForKeyframe = false
        }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: data.count,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: data.count, flags: 0, blockBufferOut: &block) == kCMBlockBufferNoErr,
              let block else { return }
        let copied = data.withUnsafeBytes { raw in
            CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count)
        }
        guard copied == kCMBlockBufferNoErr else { return }
        var sample: CMSampleBuffer?
        var size = data.count
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: desc, sampleCount: 1,
                                        sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
                                        sampleSizeArray: &size, sampleBufferOut: &sample) == noErr, let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        main {
            if self.layer.status == .failed || self.layer.requiresFlushToResumeDecoding {
                self.layer.flush()
                self.queue.async { self.waitingForKeyframe = true; self.askKeyframe() }
                return
            }
            self.layer.enqueue(sample)
            if let mirror = self.mirrorLayer?() {
                if mirror.status == .failed { mirror.flush() }
                mirror.enqueue(sample)
            }
            if !self.shown {
                self.shown = true
                self.layer.isHidden = false
                self.view?.setNeedsLayout()
                self.onFirstFrame?()
            }
        }
    }

    /// Asks for a keyframe, at most once a second (the host's own limit).
    private func askKeyframe() {
        guard let c = connection, Date().timeIntervalSince(lastKeyframeAsk) >= 1 else { return }
        lastKeyframeAsk = Date()
        SillHub.send(.keyframeRequest, Data(), on: c)
    }
}

/// The display link's target, so the link does not keep the session alive.
private final class CursorTick: NSObject {
    weak var session: SillSession?
    init(_ s: SillSession) { session = s }
    @objc func tick() { session?.placeCursor() }
}

private extension Array where Element == Data {
    /// Calls `body` with stable pointers to each element's bytes and their sizes.
    func withPointers<R>(_ body: ([UnsafePointer<UInt8>], [Int]) -> R) -> R {
        let copies = map { d -> UnsafeMutablePointer<UInt8> in
            let p = UnsafeMutablePointer<UInt8>.allocate(capacity: Swift.max(1, d.count))
            d.copyBytes(to: p, count: d.count)
            return p
        }
        defer { copies.forEach { $0.deallocate() } }
        return body(copies.map { UnsafePointer($0) }, map { $0.count })
    }
}
