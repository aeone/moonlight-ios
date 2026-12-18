// The Sill controls tab: the Mac's windows bar (Desktop first: tapped again it steps to the next
// display; a window long-pressed offers Close, Minimize and Full Screen), then Apps (tap to open),
// Menus (the streamed app's menu bar, each menu a native pop-up as in Sill's own app, its items
// fetched from the Mac as it opens) or Mac (the Mac's Virtual Display, Virtual Desktop and Direct
// Wireless switches, and whether it takes three-finger gestures).

import UIKit
import StreamProtocol

@objc(SillControlsView) public final class SillControlsView: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
    private let catalog: SillCatalog
    private let bar = UIScrollView()
    private let barRow = UIView()          // frame-laid rows: rebuilt often, so no Auto Layout
    private let modes = UISegmentedControl(items: ["Apps", "Menus", "Mac"])
    private let apps: UICollectionView
    private let menuBar = UIScrollView()
    private let menuRow = UIView()
    private let note = UILabel()
    private let macPage = UIScrollView()
    private var macRows: [SettingRow] = []

    private var lastBarKey = ""
    private var lastMenuKey: String?
    private var reloadPending = false

    private static var savedMode = 0

    @objc public init(session: SillSession) {
        catalog = session.catalog
        let layout = UICollectionViewFlowLayout()
        layout.itemSize = CGSize(width: 76, height: 78)
        layout.minimumInteritemSpacing = 4
        layout.minimumLineSpacing = 6
        layout.sectionInset = UIEdgeInsets(top: 6, left: 8, bottom: 8, right: 8)
        apps = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0.1, alpha: 1)
        overrideUserInterfaceStyle = .dark

        bar.showsHorizontalScrollIndicator = false
        bar.addSubview(barRow)
        addSubview(bar)

        modes.selectedSegmentIndex = Self.savedMode
        modes.addTarget(self, action: #selector(modeChanged), for: .valueChanged)
        addSubview(modes)

        apps.backgroundColor = .clear
        apps.register(AppCell.self, forCellWithReuseIdentifier: "app")
        apps.dataSource = self
        apps.delegate = self
        addSubview(apps)

        menuBar.showsHorizontalScrollIndicator = false
        menuBar.addSubview(menuRow)
        addSubview(menuBar)

        macRows = [
            SettingRow(title: "Virtual Display", detail: "Streamed windows move to a display of Sill's own, sized for this phone.") { [weak self] on in
                self?.catalog.change(HostSettingsChange(virtualDisplay: on))
            },
            SettingRow(title: VirtualDesktopWords.name, detail: "A whole desktop of its own for this phone, after the Mac's screens: tap Desktop to reach it.") { [weak self] on in
                self?.catalog.change(HostSettingsChange(virtualDesktop: on))
            },
            SettingRow(title: "Direct Wireless", detail: "The Mac can be reached over peer-to-peer Wi-Fi, with no network in common.") { [weak self] on in
                self?.catalog.change(HostSettingsChange(directWireless: on))
            },
            SettingRow(title: "Find Macs nearby", detail: "This phone looks for Macs over Direct Wireless when a paired one isn't on the network.") { on in
                SillHub.nearbyAllowed = on
            },
        ]
        macRows.forEach { macPage.addSubview($0) }
        macPage.alwaysBounceVertical = true
        addSubview(macPage)

        note.font = .systemFont(ofSize: 14)
        note.textColor = UIColor(white: 0.7, alpha: 1)
        note.numberOfLines = 0
        note.textAlignment = .center
        addSubview(note)

        NotificationCenter.default.addObserver(self, selector: #selector(catalogChanged), name: SillCatalog.changed, object: catalog)
        reload()
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    // MARK: Layout

    public override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height
        bar.frame = CGRect(x: 0, y: 4, width: w, height: 66)
        let barW = Self.row(barRow.subviews, spacing: 6, height: 62) { _ in 104 }
        barRow.frame = CGRect(x: 8, y: 2, width: barW, height: 62)
        bar.contentSize = CGSize(width: barW + 16, height: 66)
        modes.frame = CGRect(x: 8, y: 76, width: min(w - 16, 320), height: 30)
        let top: CGFloat = 112
        apps.frame = CGRect(x: 0, y: top, width: w, height: h - top)
        menuBar.frame = CGRect(x: 0, y: top, width: w, height: 44)
        let menuW = Self.row(menuRow.subviews, spacing: 6, height: 38) { ceil($0.sizeThatFits(CGSize(width: 400, height: 38)).width) + 8 }
        menuRow.frame = CGRect(x: 8, y: 3, width: menuW, height: 38)
        menuBar.contentSize = CGSize(width: menuW + 16, height: 44)
        note.frame = CGRect(x: 16, y: top + (menuBar.isHidden ? 8 : 52), width: w - 32, height: 80)
        macPage.frame = CGRect(x: 0, y: top, width: w, height: h - top)
        var y: CGFloat = 4
        for r in macRows where !r.isHidden {
            let rh = r.height(for: w - 16)
            r.frame = CGRect(x: 8, y: y, width: w - 16, height: rh)
            y += rh + 8
        }
        macPage.contentSize = CGSize(width: w, height: y)
    }

    /// Lays views left to right; returns the row's width.
    private static func row(_ views: [UIView], spacing: CGFloat, height: CGFloat, width: (UIView) -> CGFloat) -> CGFloat {
        var x: CGFloat = 0
        for v in views {
            let w = width(v)
            v.frame = CGRect(x: x, y: 0, width: w, height: height)
            x += w + spacing
        }
        return max(0, x - spacing)
    }

    // MARK: Catalog

    /// Changes come in bursts (an icon per app, a thumbnail per window): one reload per burst.
    @objc private func catalogChanged() {
        if reloadPending { return }
        reloadPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.reloadPending = false
            self.reload()
        }
    }

    private func reload() {
        reloadBar()
        apps.reloadData()
        reloadMenuBar()
        reloadMacPage()
        showMode()
    }

    /// The windows bar, rebuilt only when what it shows changed (thumbnails refresh every second or two).
    private func reloadBar() {
        let key = "\(catalog.active)|\(catalog.display)/\(catalog.displays)|" + catalog.windows.map { "\($0.id):\($0.title)" }.joined(separator: ",")
        if key == lastBarKey {
            // Only the pictures changed
            for case let b as SourceButton in barRow.subviews {
                if let id = b.windowID, let t = catalog.thumbnails[id] { b.picture.image = t }
            }
            return
        }
        lastBarKey = key
        barRow.subviews.forEach { $0.removeFromSuperview() }

        let desktopActive: Bool = { if case .desktop = catalog.active { return true }; return false }()
        let desk = SourceButton(windowID: nil)
        desk.picture.image = UIImage(systemName: "desktopcomputer")
        desk.picture.contentMode = .scaleAspectFit
        desk.picture.tintColor = .white
        let names = catalog.displayNames
        if catalog.displays >= 2 {
            let i = catalog.display - 1
            desk.label.text = i >= 0 && i < names.count && !names[i].isEmpty ? names[i] : "Desktop \(catalog.display)/\(catalog.displays)"
        } else {
            desk.label.text = "Desktop"
        }
        desk.selectedLook = desktopActive
        desk.addTarget(self, action: #selector(desktopTapped), for: .touchUpInside)
        barRow.addSubview(desk)

        for win in catalog.windows {
            let b = SourceButton(windowID: win.id)
            b.picture.image = catalog.thumbnails[win.id] ?? catalog.icons[win.bundleID]
            b.label.text = win.title.isEmpty ? win.appName : win.title
            if case .window(let id) = catalog.active, id == win.id { b.selectedLook = true }
            b.addTarget(self, action: #selector(windowTapped(_:)), for: .touchUpInside)
            let c = catalog
            b.menu = UIMenu(title: "\(win.appName): \(win.title)", children: [
                UIAction(title: "Full Screen", image: UIImage(systemName: "arrow.up.left.and.arrow.down.right")) { _ in c.command(.fullScreen, window: win.id) },
                UIAction(title: "Minimize", image: UIImage(systemName: "minus.circle")) { _ in c.command(.minimize, window: win.id) },
                UIAction(title: "Close", image: UIImage(systemName: "xmark.circle"), attributes: .destructive) { _ in c.command(.close, window: win.id) },
            ])
            barRow.addSubview(b)
        }
        setNeedsLayout()
    }

    @objc private func desktopTapped() { catalog.selectDesktop() }
    @objc private func windowTapped(_ b: SourceButton) { if let id = b.windowID { catalog.select(window: id) } }

    // MARK: Modes

    @objc private func modeChanged() {
        Self.savedMode = modes.selectedSegmentIndex
        showMode()
    }

    private func showMode() {
        let mode = modes.selectedSegmentIndex
        apps.isHidden = mode != 0
        menuBar.isHidden = mode != 1
        macPage.isHidden = mode != 2
        switch mode {
        case 0:
            note.isHidden = !catalog.apps.isEmpty
            note.text = "No apps from \(catalog.macName.isEmpty ? "the Mac" : catalog.macName) yet."
        case 1:
            note.isHidden = false
            if let n = catalog.menuNote, !n.isEmpty {
                note.text = n
            } else if catalog.menus.isEmpty {
                note.text = catalog.menuVersion == nil ? "This Mac hasn't sent its menus. Sill 0.5 or later sends them." : "No menus for what's streaming."
            } else {
                note.text = "\(catalog.menuApp ?? "The app")'s menus. Tap one to open it."
            }
        default:
            note.isHidden = catalog.settings != nil
            note.text = "This Mac hasn't sent its settings."
        }
        setNeedsLayout()
    }

    // MARK: Apps

    public func collectionView(_ cv: UICollectionView, numberOfItemsInSection section: Int) -> Int { catalog.apps.count }

    public func collectionView(_ cv: UICollectionView, cellForItemAt ip: IndexPath) -> UICollectionViewCell {
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "app", for: ip) as! AppCell
        let app = catalog.apps[ip.item]
        cell.icon.image = catalog.icons[app.bundleID] ?? UIImage(systemName: "app.dashed")
        cell.name.text = app.name
        return cell
    }

    public func collectionView(_ cv: UICollectionView, didSelectItemAt ip: IndexPath) {
        cv.deselectItem(at: ip, animated: true)
        catalog.launch(catalog.apps[ip.item].bundleID)
    }

    // MARK: Menus: each top-level menu a button whose native pop-up fetches its items as it opens

    private func reloadMenuBar() {
        let key = "\(catalog.menuVersion ?? -1)|\(catalog.menuStale)|" + catalog.menus.map { "\($0.id ?? "")\($0.title ?? "")\($0.enabled ?? true)" }.joined(separator: ",")
        if key == lastMenuKey { return }
        lastMenuKey = key
        menuRow.subviews.forEach { $0.removeFromSuperview() }
        for m in catalog.menus where m.separator != true {
            var cfg = UIButton.Configuration.gray()
            cfg.title = m.title
            cfg.cornerStyle = .medium
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12)
            let b = UIButton(configuration: cfg)
            b.isEnabled = (m.enabled ?? true) && !catalog.menuStale
            b.menu = UIMenu(title: m.title ?? "", children: [deferred(m, version: catalog.menuVersion)])
            b.showsMenuAsPrimaryAction = true
            menuRow.addSubview(b)
        }
        setNeedsLayout()
    }

    private func deferred(_ item: MacMenuItem, version: Int?) -> UIDeferredMenuElement {
        UIDeferredMenuElement.uncached { [weak self] completion in
            guard let self else { completion([Self.noteAction("Not connected.")]); return }
            self.catalog.fetch(menu: item, version: version) { [weak self] reply in
                guard let self else { completion([Self.noteAction("Not connected.")]); return }
                completion(self.elements(reply))
            }
        }
    }

    /// A menu's items as the Mac gave them, its separators as sections.
    private func elements(_ reply: MacMenu) -> [UIMenuElement] {
        guard let items = reply.items, !items.isEmpty else {
            return [Self.noteAction(reply.note ?? (reply.items == nil ? "That menu couldn't be read." : "Empty."))]
        }
        var sections: [[UIMenuElement]] = [[]]
        for it in items {
            if it.separator == true { if !(sections.last?.isEmpty ?? true) { sections.append([]) }; continue }
            sections[sections.count - 1].append(element(it, version: reply.version))
        }
        if let note = reply.note, !note.isEmpty { sections.append([Self.noteAction(note)]) }
        return sections.filter { !$0.isEmpty }.map { UIMenu(title: "", options: .displayInline, children: $0) }
    }

    private func element(_ it: MacMenuItem, version: Int?) -> UIMenuElement {
        let title = it.title ?? ""
        let enabled = (it.enabled ?? true) && !catalog.menuStale
        if it.submenu == true {
            guard enabled else { return UIAction(title: title, attributes: .disabled) { _ in } }
            return UIMenu(title: title, children: [deferred(it, version: version)])
        }
        let state: UIMenuElement.State = it.mark == "✓" ? .on : it.mark == "-" ? .mixed : .off
        let mark = (it.mark != nil && it.mark != "✓" && it.mark != "-") ? "\(it.mark!) " : ""
        return UIAction(title: mark + title, subtitle: it.key, attributes: enabled ? [] : .disabled, state: state) { [weak self] _ in
            self?.catalog.press(it, version: version) { [weak self] reply in
                if reply.pressed != true { self?.flash(reply.note ?? "The Mac didn't press that item.") }
            }
        }
    }

    private static func noteAction(_ text: String) -> UIAction { UIAction(title: text, attributes: .disabled) { _ in } }

    private func flash(_ text: String) {
        note.text = text
        note.isHidden = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.showMode() }
    }

    // MARK: Mac settings

    private func reloadMacPage() {
        let st = catalog.settings
        let set = st?.settings
        let paired = st?.sessionPaired != false
        // Virtual Display
        macRows[0].isHidden = st == nil
        macRows[0].set(on: set?.virtualDisplay ?? false, enabled: st?.virtualDisplayAvailable ?? false, note: st?.virtualDisplayNote)
        // Virtual Desktop: only from a Mac that has it
        macRows[1].isHidden = set?.virtualDesktop == nil
        let vd = st?.virtualDesktopState
        var vdNote = vd?.note
        if vdNote == nil, let size = vd?.size, vd?.shown == true { vdNote = "Showing at \(size)\(vd?.hz.map { ", \($0) Hz" } ?? "")." }
        macRows[1].set(on: set?.virtualDesktop ?? false, enabled: paired && (vd?.available ?? true), note: vdNote)
        // Direct Wireless: the Mac's switch, for a paired device at home
        macRows[2].isHidden = set?.directWireless == nil
        macRows[2].set(on: set?.directWireless ?? false, enabled: paired && st?.away == nil,
                       note: paired ? nil : "Only a paired device at home can change it.")
        macRows[3].set(on: SillHub.nearbyAllowed, enabled: true,
                       note: catalog.gestures >= TrackpadGesture.generation
                        ? "Three-finger gestures on the trackpad: swipe up for Mission Control, down for App Exposé, sideways for Spaces; pinch for Apps, spread for the desktop."
                        : "This Mac's Sill doesn't take trackpad gestures.")
        setNeedsLayout()
    }
}

/// A switch with a title, what it does and why it can't change now.
private final class SettingRow: UIView {
    private let title = UILabel()
    private let detail = UILabel()
    private let toggle = UISwitch()
    private let changed: (Bool) -> Void

    init(title t: String, detail d: String, changed: @escaping (Bool) -> Void) {
        self.changed = changed
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0.16, alpha: 1)
        layer.cornerRadius = 10
        title.text = t
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        title.textColor = .white
        detail.text = d
        detail.font = .systemFont(ofSize: 13)
        detail.textColor = UIColor(white: 0.65, alpha: 1)
        detail.numberOfLines = 0
        toggle.addTarget(self, action: #selector(flipped), for: .valueChanged)
        addSubview(title); addSubview(detail); addSubview(toggle)
        base = d
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    private var base = ""

    func set(on: Bool, enabled: Bool, note: String?) {
        if !toggle.isTracking { toggle.isOn = on }
        toggle.isEnabled = enabled
        detail.text = note.map { base + "\n" + $0 } ?? base
    }

    @objc private func flipped() { changed(toggle.isOn) }

    func height(for w: CGFloat) -> CGFloat {
        let dh = detail.sizeThatFits(CGSize(width: w - 90, height: 400)).height
        return 12 + 22 + 2 + dh + 12
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        title.frame = CGRect(x: 12, y: 12, width: w - 90, height: 22)
        detail.frame = CGRect(x: 12, y: 36, width: w - 90, height: bounds.height - 48)
        toggle.frame.origin = CGPoint(x: w - toggle.bounds.width - 12, y: 12)
    }
}

/// One source in the windows bar: a picture and a name.
private final class SourceButton: UIButton {
    let windowID: UInt32?
    let picture = UIImageView()
    let label = UILabel()
    var selectedLook = false { didSet { layer.borderWidth = selectedLook ? 2 : 0 } }

    init(windowID: UInt32?) {
        self.windowID = windowID
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0.18, alpha: 1)
        layer.cornerRadius = 8
        layer.borderColor = UIColor.systemBlue.cgColor
        clipsToBounds = true
        picture.contentMode = .scaleAspectFill
        picture.clipsToBounds = true
        picture.isUserInteractionEnabled = false
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = .white
        label.textAlignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.isUserInteractionEnabled = false
        addSubview(picture)
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    override func layoutSubviews() {
        super.layoutSubviews()
        picture.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height - 16)
        label.frame = CGRect(x: 4, y: bounds.height - 16, width: bounds.width - 8, height: 15)
    }
}

private final class AppCell: UICollectionViewCell {
    let icon = UIImageView()
    let name = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        icon.contentMode = .scaleAspectFit
        icon.tintColor = .gray
        name.font = .systemFont(ofSize: 11)
        name.textColor = .white
        name.textAlignment = .center
        name.numberOfLines = 2
        contentView.addSubview(icon)
        contentView.addSubview(name)
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = contentView.bounds.width
        icon.frame = CGRect(x: (w - 44) / 2, y: 2, width: 44, height: 44)
        name.frame = CGRect(x: 0, y: 48, width: w, height: 28)
    }
}
