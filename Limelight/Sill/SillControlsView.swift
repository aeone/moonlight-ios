// The Sill controls tab: the Mac's windows bar (Desktop first: tapped again it steps to the next
// display; a window long-pressed offers Close, Minimize and Full Screen), then Apps (tap to open) or
// Menus (the streamed app's menu bar, from the Mac over Accessibility). Follows the ideas of Sill's
// own drawer and menu button, in UIKit for Moonlight's panes.

import UIKit
import StreamProtocol

@objc(SillControlsView) public final class SillControlsView: UIView, UICollectionViewDataSource, UICollectionViewDelegate,
                                                            UITableViewDataSource, UITableViewDelegate {
    private let catalog: SillCatalog
    private let bar = UIScrollView()
    private let barRow = UIView()          // frame-laid rows: rebuilt often, so no Auto Layout
    private let modes = UISegmentedControl(items: ["Apps", "Menus"])
    private let apps: UICollectionView
    private let menuBar = UIScrollView()
    private let menuRow = UIView()
    private let backButton = UIButton(type: .system)
    private let menuTitle = UILabel()
    private let items = UITableView(frame: .zero, style: .plain)
    private let note = UILabel()

    /// The open menu and the submenus above it: each with the items the Mac gave.
    private var stack: [(item: MacMenuItem, items: [MacMenuItem])] = []
    private var shownVersion: Int?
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

        backButton.setImage(UIImage(systemName: "chevron.left"), for: .normal)
        backButton.addTarget(self, action: #selector(back), for: .touchUpInside)
        addSubview(backButton)
        menuTitle.font = .systemFont(ofSize: 15, weight: .semibold)
        menuTitle.textColor = .white
        addSubview(menuTitle)

        items.backgroundColor = .clear
        items.dataSource = self
        items.delegate = self
        items.rowHeight = 40
        items.separatorStyle = .none
        addSubview(items)

        note.font = .systemFont(ofSize: 14)
        note.textColor = UIColor(white: 0.7, alpha: 1)
        note.numberOfLines = 0
        note.textAlignment = .center
        addSubview(note)

        NotificationCenter.default.addObserver(self, selector: #selector(catalogChanged), name: SillCatalog.changed, object: catalog)
        reload()
        showMode()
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
        modes.frame = CGRect(x: 8, y: 76, width: min(w - 16, 260), height: 30)
        let top: CGFloat = 112
        apps.frame = CGRect(x: 0, y: top, width: w, height: h - top)
        menuBar.frame = CGRect(x: 0, y: top, width: w, height: 36)
        let menuW = Self.row(menuRow.subviews, spacing: 4, height: 32) { ceil($0.sizeThatFits(CGSize(width: 400, height: 32)).width) }
        menuRow.frame = CGRect(x: 8, y: 2, width: menuW, height: 32)
        menuBar.contentSize = CGSize(width: menuW + 16, height: 36)
        let listTop = top + 40
        backButton.frame = CGRect(x: 4, y: listTop, width: 36, height: 30)
        menuTitle.frame = CGRect(x: 44, y: listTop, width: w - 52, height: 30)
        items.frame = CGRect(x: 0, y: listTop + 32, width: w, height: h - listTop - 32)
        note.frame = CGRect(x: 16, y: listTop + 4, width: w - 32, height: 80)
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
        if catalog.menuVersion != shownVersion {
            shownVersion = catalog.menuVersion
            stack = []
            items.reloadData()
        }
        reloadMenuBar()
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
        desk.label.text = catalog.displays >= 2 ? "Desktop \(catalog.display)/\(catalog.displays)" : "Desktop"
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
        let menus = modes.selectedSegmentIndex == 1
        apps.isHidden = menus
        menuBar.isHidden = !menus
        let open = menus && !stack.isEmpty
        items.isHidden = !open
        backButton.isHidden = !(open && stack.count > 1)
        menuTitle.isHidden = !open
        menuTitle.frame.origin.x = backButton.isHidden ? 12 : 44
        if !menus {
            note.isHidden = !catalog.apps.isEmpty
            note.text = "No apps from \(catalog.macName.isEmpty ? "the Mac" : catalog.macName) yet."
        } else if open {
            note.isHidden = true
        } else {
            note.isHidden = false
            if let n = catalog.menuNote, !n.isEmpty {
                note.text = n
            } else if catalog.menus.isEmpty {
                note.text = catalog.menuVersion == nil ? "This Mac hasn't sent its menus. Sill 0.6 or later sends them." : "No menus for what's streaming."
            } else {
                note.text = "\(catalog.menuApp ?? "The app")'s menus. Tap one to open it."
            }
        }
        menuTitle.text = stack.map { $0.item.title ?? "" }.joined(separator: " › ")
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

    // MARK: Menus

    private func reloadMenuBar() {
        let openID = stack.first?.item.id
        let key = "\(catalog.menuStale)|\(String(describing: openID))|" + catalog.menus.map { "\($0.id)\($0.title ?? "")\($0.enabled ?? true)" }.joined(separator: ",")
        if key == lastMenuKey { return }
        lastMenuKey = key
        menuRow.subviews.forEach { $0.removeFromSuperview() }
        for (i, m) in catalog.menus.enumerated() {
            var cfg = UIButton.Configuration.gray()
            cfg.title = m.title
            cfg.buttonSize = .small
            cfg.cornerStyle = .medium
            let b = UIButton(configuration: cfg)
            b.tag = i
            b.isEnabled = (m.enabled ?? true) && !catalog.menuStale
            if let open = stack.first, open.item.id == m.id { b.configuration?.baseBackgroundColor = UIColor(white: 0.45, alpha: 1) }
            b.addTarget(self, action: #selector(topMenuTapped(_:)), for: .touchUpInside)
            menuRow.addSubview(b)
        }
        setNeedsLayout()
    }

    @objc private func topMenuTapped(_ b: UIButton) {
        guard b.tag < catalog.menus.count else { return }
        open(catalog.menus[b.tag], replacing: true)
    }

    private func open(_ item: MacMenuItem, replacing: Bool) {
        catalog.fetch(menu: item) { [weak self] reply in
            guard let self else { return }
            guard let got = reply.items else {
                self.flash(reply.note ?? "That menu couldn't be read.")
                return
            }
            if replacing { self.stack = [] }
            self.stack.append((item, got))
            self.items.reloadData()
            self.reloadMenuBar()
            self.showMode()
        }
    }

    @objc private func back() {
        guard stack.count > 1 else { return }
        stack.removeLast()
        items.reloadData()
        showMode()
    }

    private func flash(_ text: String) {
        note.text = text
        note.isHidden = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.showMode() }
    }

    private var openItems: [MacMenuItem] { stack.last?.items ?? [] }

    public func tableView(_ tv: UITableView, numberOfRowsInSection section: Int) -> Int { openItems.count }

    public func tableView(_ tv: UITableView, heightForRowAt ip: IndexPath) -> CGFloat {
        openItems[ip.row].separator == true ? 9 : 40
    }

    public func tableView(_ tv: UITableView, cellForRowAt ip: IndexPath) -> UITableViewCell {
        let cell = tv.dequeueReusableCell(withIdentifier: "item") ?? UITableViewCell(style: .value1, reuseIdentifier: "item")
        let it = openItems[ip.row]
        cell.backgroundColor = .clear
        cell.contentView.subviews.filter { $0.tag == 99 }.forEach { $0.removeFromSuperview() }
        if it.separator == true {
            cell.textLabel?.text = nil
            cell.detailTextLabel?.text = nil
            cell.accessoryType = .none
            cell.selectionStyle = .none
            let line = UIView(frame: CGRect(x: 12, y: 4, width: tv.bounds.width - 24, height: 1))
            line.backgroundColor = UIColor(white: 0.3, alpha: 1)
            line.tag = 99
            line.autoresizingMask = .flexibleWidth
            cell.contentView.addSubview(line)
            return cell
        }
        let enabled = (it.enabled ?? true) && !catalog.menuStale
        cell.textLabel?.text = (it.mark.map { "\($0) " } ?? "   ") + (it.title ?? "")
        cell.textLabel?.textColor = enabled ? .white : UIColor(white: 0.45, alpha: 1)
        cell.detailTextLabel?.text = it.key
        cell.detailTextLabel?.textColor = UIColor(white: 0.55, alpha: 1)
        cell.accessoryType = it.submenu == true ? .disclosureIndicator : .none
        cell.selectionStyle = enabled ? .default : .none
        return cell
    }

    public func tableView(_ tv: UITableView, didSelectRowAt ip: IndexPath) {
        tv.deselectRow(at: ip, animated: true)
        let it = openItems[ip.row]
        guard it.separator != true, (it.enabled ?? true), !catalog.menuStale else { return }
        if it.submenu == true {
            open(it, replacing: false)
            return
        }
        catalog.press(it) { [weak self] reply in
            guard let self else { return }
            if reply.pressed == true {
                // Close the menu, as the Mac does once an item is chosen
                self.stack = []
                self.items.reloadData()
                self.reloadMenuBar()
                self.showMode()
            } else {
                self.flash(reply.note ?? "The Mac didn't press that item.")
            }
        }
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
