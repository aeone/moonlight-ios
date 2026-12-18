// Sill's controls beside the keyboard tab's trackpad: four buttons (SillSideBar). Windows, Apps and
// Mac open a panel over the keyboard and trackpad (SillControlsView): the Mac's windows as pictures
// with the Desktop first, its apps, or its settings (Virtual Display, Virtual Desktop, Direct
// Wireless). Menu opens the streamed app's menu bar as a native menu, as Sill's own app does, each
// menu's items fetched from the Mac as it opens.

import UIKit
import StreamProtocol

// MARK: - The four buttons

@objc(SillSideBar) public final class SillSideBar: UIView {
    private let catalog: SillCatalog
    private var buttons: [UIButton] = []
    /// Asks the pane to open the panel at a page: 0 windows, 1 apps, 2 the Mac's settings.
    @objc public var onOpen: ((Int) -> Void)?

    @objc public init(session: SillSession) {
        catalog = session.catalog
        super.init(frame: .zero)
        overrideUserInterfaceStyle = .dark
        let specs: [(String, String)] = [("Windows", "rectangle.on.rectangle"), ("Apps", "square.grid.3x3.fill"),
                                         ("Menu", "filemenu.and.selection"), ("Mac", "gearshape")]
        for (i, (title, icon)) in specs.enumerated() {
            var cfg = UIButton.Configuration.gray()
            cfg.image = UIImage(systemName: icon, withConfiguration: UIImage.SymbolConfiguration(pointSize: 18, weight: .medium))
            cfg.imagePlacement = .top
            cfg.imagePadding = 4
            cfg.cornerStyle = .large
            cfg.baseForegroundColor = .white
            cfg.attributedTitle = AttributedString(title, attributes: AttributeContainer([.font: UIFont.systemFont(ofSize: 11, weight: .medium)]))
            cfg.contentInsets = NSDirectionalEdgeInsets(top: 4, leading: 2, bottom: 4, trailing: 2)
            let b = UIButton(configuration: cfg)
            b.tag = i
            if i == 2 {
                b.menu = SillMenus.menuBar(catalog)
                b.showsMenuAsPrimaryAction = true
            } else {
                b.addTarget(self, action: #selector(tapped(_:)), for: .touchUpInside)
            }
            addSubview(b)
            buttons.append(b)
        }
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    @objc private func tapped(_ b: UIButton) { onOpen?(b.tag == 3 ? 2 : b.tag) }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let gap: CGFloat = 6
        let h = (bounds.height - gap * CGFloat(buttons.count - 1)) / CGFloat(buttons.count)
        for (i, b) in buttons.enumerated() {
            b.frame = CGRect(x: 0, y: CGFloat(i) * (h + gap), width: bounds.width, height: h)
        }
    }
}

// MARK: - The menu bar as a native menu

enum SillMenus {
    /// The streamed app's menus, read when the menu opens; each one's items read as it opens.
    static func menuBar(_ catalog: SillCatalog) -> UIMenu {
        UIMenu(title: "", children: [UIDeferredMenuElement.uncached { [weak catalog] completion in
            guard let catalog else { completion([note("Not connected.")]); return }
            let menus = catalog.menus.filter { $0.separator != true }
            if menus.isEmpty {
                if let n = catalog.menuNote, !n.isEmpty { completion([note(n)]) }
                else { completion([note(catalog.menuVersion == nil ? "This Mac hasn't sent its menus (Sill 0.5 or later does)." : "No menus for what's streaming.")]) }
                return
            }
            let version = catalog.menuVersion
            let stale = catalog.menuStale
            var items: [UIMenuElement] = menus.map { m in
                let enabled = (m.enabled ?? true) && !stale
                guard enabled else { return UIAction(title: m.title ?? "", attributes: .disabled) { _ in } }
                return UIMenu(title: m.title ?? "", children: [deferred(catalog, m, version: version)])
            }
            if let app = catalog.menuApp, !app.isEmpty {
                items = [UIMenu(title: app, options: .displayInline, children: items)]
            }
            completion(items)
        }])
    }

    static func deferred(_ catalog: SillCatalog, _ item: MacMenuItem, version: Int?) -> UIDeferredMenuElement {
        UIDeferredMenuElement.uncached { [weak catalog] completion in
            guard let catalog else { completion([note("Not connected.")]); return }
            catalog.fetch(menu: item, version: version) { [weak catalog] reply in
                guard let catalog else { completion([note("Not connected.")]); return }
                completion(elements(catalog, reply))
            }
        }
    }

    /// A menu's items as the Mac gave them, its separators as sections.
    static func elements(_ catalog: SillCatalog, _ reply: MacMenu) -> [UIMenuElement] {
        guard let items = reply.items, !items.isEmpty else {
            return [note(reply.note ?? (reply.items == nil ? "That menu couldn't be read." : "Empty."))]
        }
        var sections: [[UIMenuElement]] = [[]]
        for it in items {
            if it.separator == true { if !(sections.last?.isEmpty ?? true) { sections.append([]) }; continue }
            sections[sections.count - 1].append(element(catalog, it, version: reply.version))
        }
        if let n = reply.note, !n.isEmpty { sections.append([note(n)]) }
        return sections.filter { !$0.isEmpty }.map { UIMenu(title: "", options: .displayInline, children: $0) }
    }

    static func element(_ catalog: SillCatalog, _ it: MacMenuItem, version: Int?) -> UIMenuElement {
        let title = it.title ?? ""
        let enabled = (it.enabled ?? true) && !catalog.menuStale
        if it.submenu == true {
            guard enabled else { return UIAction(title: title, attributes: .disabled) { _ in } }
            return UIMenu(title: title, children: [deferred(catalog, it, version: version)])
        }
        let state: UIMenuElement.State = it.mark == "✓" ? .on : it.mark == "-" ? .mixed : .off
        let mark = (it.mark != nil && it.mark != "✓" && it.mark != "-") ? "\(it.mark!) " : ""
        return UIAction(title: mark + title, subtitle: it.key, attributes: enabled ? [] : .disabled, state: state) { [weak catalog] _ in
            catalog?.press(it, version: version) { _ in }
        }
    }

    static func note(_ text: String) -> UIAction { UIAction(title: text, attributes: .disabled) { _ in } }
}

// MARK: - The panel

@objc(SillControlsView) public final class SillControlsView: UIView, UICollectionViewDataSource, UICollectionViewDelegate {
    private let catalog: SillCatalog
    private let pages = UISegmentedControl(items: ["Windows", "Apps", "Mac"])
    private let close = UIButton(type: .system)
    private let windows: UICollectionView
    private let apps: UICollectionView
    private let note = UILabel()
    private let macPage = UIScrollView()
    private var macRows: [SettingRow] = []
    private let sizeRow = SizeRow()
    private var reloadPending = false
    private var lastWindowsKey = ""
    /// The Windows page's row of apps: All, then each app with a window open. Tapping one shows only its windows.
    private let filterBar = UIScrollView()
    private let filterRow = UIView()
    private var filter: String?            // a bundle ID; nil shows every window and the Desktop
    private var lastFilterKey = ""
    private var filterApps: [String] = []  // bundle IDs, in the order of the row (after All)
    /// The windows shown, as the filter allows, and where they start in the grid (after the Desktop).
    private var shownWindows: [WindowInfo] = []
    private var first: Int { filter == nil ? 1 : 0 }

    /// Called when a choice is made or the panel is closed; nil hides the close button.
    @objc public var onClose: (() -> Void)? { didSet { close.isHidden = onClose == nil } }

    @objc public init(session: SillSession, page: Int) {
        catalog = session.catalog
        let wl = UICollectionViewFlowLayout()
        wl.minimumInteritemSpacing = 8
        wl.minimumLineSpacing = 10
        wl.sectionInset = UIEdgeInsets(top: 6, left: 10, bottom: 10, right: 10)
        windows = UICollectionView(frame: .zero, collectionViewLayout: wl)
        let al = UICollectionViewFlowLayout()
        al.itemSize = CGSize(width: 76, height: 78)
        al.minimumInteritemSpacing = 4
        al.minimumLineSpacing = 6
        al.sectionInset = UIEdgeInsets(top: 6, left: 8, bottom: 8, right: 8)
        apps = UICollectionView(frame: .zero, collectionViewLayout: al)
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0.1, alpha: 1)
        layer.cornerRadius = 12
        clipsToBounds = true
        overrideUserInterfaceStyle = .dark

        pages.selectedSegmentIndex = max(0, min(2, page))
        pages.addTarget(self, action: #selector(showPage), for: .valueChanged)
        addSubview(pages)
        close.setImage(UIImage(systemName: "xmark.circle.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 24)), for: .normal)
        close.tintColor = UIColor(white: 0.6, alpha: 1)
        close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        close.isHidden = true
        addSubview(close)

        for cv in [windows, apps] {
            cv.backgroundColor = .clear
            cv.dataSource = self
            cv.delegate = self
            addSubview(cv)
        }
        windows.register(WindowCell.self, forCellWithReuseIdentifier: "window")
        filterBar.showsHorizontalScrollIndicator = false
        filterBar.alwaysBounceHorizontal = true
        filterBar.addSubview(filterRow)
        addSubview(filterBar)
        apps.register(AppCell.self, forCellWithReuseIdentifier: "app")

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
        macPage.addSubview(sizeRow)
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

    @objc public func show(page: Int) {
        pages.selectedSegmentIndex = max(0, min(2, page))
        showPage()
    }

    @objc private func closeTapped() { onClose?() }
    private func chosen() { onClose?() }

    // MARK: Layout

    public override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width, h = bounds.height
        let closeW: CGFloat = close.isHidden ? 0 : 40
        pages.frame = CGRect(x: 10, y: 8, width: min(w - 20 - closeW, 360), height: 32)
        close.frame = CGRect(x: w - 44, y: 4, width: 40, height: 40)
        let top: CGFloat = 46
        let body = CGRect(x: 0, y: top, width: w, height: h - top)
        filterBar.frame = CGRect(x: 0, y: top, width: w, height: 40)
        var x: CGFloat = 0
        for chip in filterRow.subviews {
            let cw = ceil(chip.sizeThatFits(CGSize(width: 300, height: 32)).width)
            chip.frame = CGRect(x: x, y: 0, width: cw, height: 32)
            x += cw + 6
        }
        filterRow.frame = CGRect(x: 10, y: 2, width: max(0, x - 6), height: 32)
        filterBar.contentSize = CGSize(width: max(0, x - 6) + 20, height: 40)
        windows.frame = filterBar.isHidden ? body : CGRect(x: 0, y: top + 40, width: w, height: h - top - 40)
        apps.frame = body
        macPage.frame = body
        // Window pictures: as many columns of about 180 pt as fit
        if let l = windows.collectionViewLayout as? UICollectionViewFlowLayout {
            let inner = w - 20
            let cols = max(2, floor((inner + 8) / 188))
            let cw = floor((inner - 8 * (cols - 1)) / cols)
            let size = CGSize(width: cw, height: floor(cw * 0.62) + 20)
            if l.itemSize != size { l.itemSize = size; l.invalidateLayout() }
        }
        note.frame = CGRect(x: 16, y: top + 8, width: w - 32, height: 80)
        var y: CGFloat = 4
        for (i, r) in macRows.enumerated() {
            if !r.isHidden {
                let rh = r.height(for: w - 16)
                r.frame = CGRect(x: 8, y: y, width: w - 16, height: rh)
                y += rh + 8
            }
            if i == 1 {   // the size, under the Virtual Desktop's switch
                let sh = sizeRow.height(for: w - 16)
                sizeRow.frame = CGRect(x: 8, y: y, width: w - 16, height: sh)
                y += sh + 8
            }
        }
        macPage.contentSize = CGSize(width: w, height: y)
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
        reloadWindows()
        apps.reloadData()
        reloadMacPage()
        showPage()
    }

    /// Reloads the windows only when the list changed; new pictures go straight into the cells shown.
    private func reloadWindows() {
        reloadFilter()
        shownWindows = filter.map { f in catalog.windows.filter { $0.bundleID == f } } ?? catalog.windows
        let key = "\(filter ?? "")|\(catalog.active)|\(catalog.display)/\(catalog.displays)|" + shownWindows.map { "\($0.id):\($0.title)" }.joined(separator: ",")
        if key != lastWindowsKey {
            lastWindowsKey = key
            windows.reloadData()
            return
        }
        for case let cell as WindowCell in windows.visibleCells {
            if let id = cell.windowID, let t = catalog.thumbnails[id] { cell.picture.image = t }
        }
    }

    /// The row of apps with windows open, rebuilt when that set or the choice changes.
    private func reloadFilter() {
        var seen = Set<String>()
        var list: [(String, String)] = []
        for win in catalog.windows where !seen.contains(win.bundleID) {
            seen.insert(win.bundleID)
            list.append((win.bundleID, win.appName))
        }
        if let f = filter, !seen.contains(f) { filter = nil }   // its last window closed
        let key = "\(filter ?? "")|" + list.map { $0.0 }.joined(separator: ",") + "|\(list.filter { catalog.icons[$0.0] != nil }.count)"
        if key == lastFilterKey { return }
        lastFilterKey = key
        filterApps = list.map { $0.0 }
        filterRow.subviews.forEach { $0.removeFromSuperview() }
        let all = chip(title: "All", image: UIImage(systemName: "square.grid.2x2"), on: filter == nil)
        all.tag = -1
        filterRow.addSubview(all)
        for (i, (bundle, name)) in list.enumerated() {
            let icon = catalog.icons[bundle].map { Self.small($0) }
            let c = chip(title: name, image: icon, on: filter == bundle)
            c.tag = i
            filterRow.addSubview(c)
        }
        setNeedsLayout()
    }

    private func chip(title: String, image: UIImage?, on: Bool) -> UIButton {
        var cfg = on ? UIButton.Configuration.filled() : UIButton.Configuration.gray()
        cfg.title = title
        cfg.image = image
        cfg.imagePadding = 6
        cfg.cornerStyle = .capsule
        cfg.buttonSize = .small
        if on { cfg.baseBackgroundColor = .systemBlue }
        cfg.baseForegroundColor = .white
        let b = UIButton(configuration: cfg)
        b.addTarget(self, action: #selector(chipTapped(_:)), for: .touchUpInside)
        return b
    }

    private static func small(_ image: UIImage) -> UIImage {
        let size = CGSize(width: 18, height: 18)
        return UIGraphicsImageRenderer(size: size).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
            .withRenderingMode(.alwaysOriginal)
    }

    @objc private func chipTapped(_ b: UIButton) {
        let next = b.tag < 0 || b.tag >= filterApps.count ? nil : filterApps[b.tag]
        filter = (next == filter && next != nil) ? nil : next   // tapping the chosen app again shows all
        reloadWindows()
        windows.setContentOffset(.zero, animated: false)
    }

    @objc private func showPage() {
        let page = pages.selectedSegmentIndex
        windows.isHidden = page != 0
        filterBar.isHidden = page != 0 || catalog.windows.isEmpty
        apps.isHidden = page != 1
        macPage.isHidden = page != 2
        switch page {
        case 1:
            note.isHidden = !catalog.apps.isEmpty
            note.text = "No apps from \(catalog.macName.isEmpty ? "the Mac" : catalog.macName) yet."
        case 2:
            note.isHidden = catalog.settings != nil
            note.text = "This Mac hasn't sent its settings."
        default:
            note.isHidden = true
        }
        setNeedsLayout()
    }

    // MARK: Windows and apps

    public func collectionView(_ cv: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        cv === windows ? first + shownWindows.count : catalog.apps.count
    }

    public func collectionView(_ cv: UICollectionView, cellForItemAt ip: IndexPath) -> UICollectionViewCell {
        if cv === windows {
            let cell = cv.dequeueReusableCell(withReuseIdentifier: "window", for: ip) as! WindowCell
            if ip.item < first {
                cell.windowID = nil
                cell.picture.image = UIImage(systemName: "desktopcomputer")
                cell.picture.contentMode = .center
                cell.picture.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 40)
                let names = catalog.displayNames
                if catalog.displays >= 2 {
                    let i = catalog.display - 1
                    cell.name.text = i >= 0 && i < names.count && !names[i].isEmpty ? names[i] : "Desktop \(catalog.display)/\(catalog.displays)"
                } else {
                    cell.name.text = "Desktop"
                }
                if case .desktop = catalog.active { cell.selectedLook = true } else { cell.selectedLook = false }
                return cell
            }
            let win = shownWindows[ip.item - first]
            cell.windowID = win.id
            cell.picture.contentMode = .scaleAspectFit
            cell.picture.image = catalog.thumbnails[win.id] ?? catalog.icons[win.bundleID]
            cell.name.text = win.title.isEmpty ? win.appName : "\(win.appName): \(win.title)"
            if case .window(let id) = catalog.active, id == win.id { cell.selectedLook = true } else { cell.selectedLook = false }
            return cell
        }
        let cell = cv.dequeueReusableCell(withReuseIdentifier: "app", for: ip) as! AppCell
        let app = catalog.apps[ip.item]
        cell.icon.image = catalog.icons[app.bundleID] ?? UIImage(systemName: "app.dashed")
        cell.name.text = app.name
        return cell
    }

    public func collectionView(_ cv: UICollectionView, didSelectItemAt ip: IndexPath) {
        cv.deselectItem(at: ip, animated: true)
        if cv === windows {
            if ip.item < first { catalog.selectDesktop() } else { catalog.select(window: shownWindows[ip.item - first].id) }
        } else {
            catalog.launch(catalog.apps[ip.item].bundleID)
        }
        chosen()
    }

    public func collectionView(_ cv: UICollectionView, contextMenuConfigurationForItemsAt ips: [IndexPath], point: CGPoint) -> UIContextMenuConfiguration? {
        guard cv === windows, let ip = ips.first, ip.item >= first, ip.item - first < shownWindows.count else { return nil }
        let win = shownWindows[ip.item - first]
        let c = catalog
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in
            UIMenu(title: "\(win.appName): \(win.title)", children: [
                UIAction(title: "Full Screen", image: UIImage(systemName: "arrow.up.left.and.arrow.down.right")) { _ in c.command(.fullScreen, window: win.id) },
                UIAction(title: "Minimize", image: UIImage(systemName: "minus.circle")) { _ in c.command(.minimize, window: win.id) },
                UIAction(title: "Close", image: UIImage(systemName: "xmark.circle"), attributes: .destructive) { _ in c.command(.close, window: win.id) },
            ])
        }
    }

    // MARK: Mac settings

    private func reloadMacPage() {
        let st = catalog.settings
        let set = st?.settings
        let paired = st?.sessionPaired != false
        macRows[0].isHidden = st == nil
        macRows[0].set(on: set?.virtualDisplay ?? false, enabled: st?.virtualDisplayAvailable ?? false, note: st?.virtualDisplayNote)
        macRows[1].isHidden = set?.virtualDesktop == nil
        let vd = st?.virtualDesktopState
        var vdNote = vd?.note
        if vdNote == nil, let size = vd?.size, vd?.shown == true { vdNote = "Showing at \(size)\(vd?.hz.map { ", \($0) Hz" } ?? "")." }
        macRows[1].set(on: set?.virtualDesktop ?? false, enabled: paired && (vd?.available ?? true), note: vdNote)
        sizeRow.reload(macHasDesktop: set?.virtualDesktop != nil, now: vd?.size)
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

/// One window (or the Desktop) in the panel: its picture and its name.
private final class WindowCell: UICollectionViewCell {
    var windowID: UInt32?
    let picture = UIImageView()
    let name = UILabel()
    var selectedLook = false { didSet { contentView.layer.borderWidth = selectedLook ? 2 : 0 } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.backgroundColor = UIColor(white: 0.17, alpha: 1)
        contentView.layer.cornerRadius = 10
        contentView.layer.borderColor = UIColor.systemBlue.cgColor
        contentView.clipsToBounds = true
        picture.clipsToBounds = true
        picture.tintColor = .white
        name.font = .systemFont(ofSize: 12, weight: .medium)
        name.textColor = .white
        name.textAlignment = .center
        name.lineBreakMode = .byTruncatingTail
        contentView.addSubview(picture)
        contentView.addSubview(name)
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    override func prepareForReuse() {
        super.prepareForReuse()
        picture.image = nil
        picture.preferredSymbolConfiguration = nil
        picture.contentMode = .scaleAspectFit
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let b = contentView.bounds
        picture.frame = CGRect(x: 4, y: 4, width: b.width - 8, height: b.height - 26)
        name.frame = CGRect(x: 6, y: b.height - 20, width: b.width - 12, height: 16)
    }
}

/// The Virtual Desktop's size: a pop-up of sizes, kept on this device and sent as the space its picture has.
private final class SizeRow: UIView {
    private let title = UILabel()
    private let detail = UILabel()
    private let picker = UIButton(configuration: .gray())

    init() {
        super.init(frame: .zero)
        backgroundColor = UIColor(white: 0.16, alpha: 1)
        layer.cornerRadius = 10
        title.text = "Desktop size"
        title.font = .systemFont(ofSize: 16, weight: .semibold)
        title.textColor = .white
        detail.font = .systemFont(ofSize: 13)
        detail.textColor = UIColor(white: 0.65, alpha: 1)
        detail.numberOfLines = 0
        picker.showsMenuAsPrimaryAction = true
        picker.changesSelectionAsPrimaryAction = true
        addSubview(title); addSubview(detail); addSubview(picker)
        buildMenu()
    }

    required init?(coder: NSCoder) { fatalError("not from a storyboard") }

    private func buildMenu() {
        let current = SillSession.desktopSize
        picker.menu = UIMenu(children: SillSession.desktopSizes.map { size in
            UIAction(title: Self.words(size), state: size == current ? .on : .off) { _ in
                SillSession.desktopSize = size
            }
        })
    }

    static func words(_ size: String) -> String {
        guard let (w, h) = SillSession.parseSize(size) else { return "Fit this screen" }
        return "\(Int(w)) × \(Int(h))"
    }

    func reload(macHasDesktop: Bool, now: String?) {
        var text = "Sets the Virtual Desktop, and windows on the Virtual Display, to this size (in Mac points, sharp at 2x). The picture is scaled to fit here. A Mac takes a new size at once while it shows the desktop, else the next time it makes it."
        if let now, let s = VirtualDesktopState.parse(now) { text += "\nNow: \(s.widthPt) × \(s.heightPt)." }
        if !macHasDesktop { text += "\nThis Mac's Sill has no Virtual Desktop yet (0.6 or later has it); the size still applies to its Virtual Display." }
        detail.text = text
        setNeedsLayout()
    }

    func height(for w: CGFloat) -> CGFloat {
        12 + 22 + 2 + detail.sizeThatFits(CGSize(width: w - 24, height: 400)).height + 12
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        title.frame = CGRect(x: 12, y: 12, width: w - 180, height: 22)
        let pw = min(170, ceil(picker.sizeThatFits(CGSize(width: 200, height: 32)).width))
        picker.frame = CGRect(x: w - pw - 12, y: 8, width: pw, height: 32)
        detail.frame = CGRect(x: 12, y: 36, width: w - 24, height: bounds.height - 48)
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
