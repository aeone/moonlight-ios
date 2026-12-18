// What the Sill controls tab shows and does: the Mac's windows (with thumbnails), its displays, its
// apps (with icons) and the streamed app's menus (docs/SILL-CLIENT-SPEC.md §7). The session fills
// it from the host's messages; the tab reads it on the main queue and listens for `changed`.

import Foundation
import UIKit
import StreamProtocol

public final class SillCatalog {
    public static let changed = Notification.Name("SillCatalogChanged")

    // Main queue only.
    public internal(set) var macName = ""
    public internal(set) var windows: [WindowInfo] = []
    public internal(set) var active: StreamSource = .none
    public internal(set) var displays = 1
    public internal(set) var display = 1
    public internal(set) var displayNames: [String] = []
    public internal(set) var apps: [AppInfo] = []
    public internal(set) var icons: [String: UIImage] = [:]
    public internal(set) var thumbnails: [UInt32: UIImage] = [:]
    /// The streamed app's top-level menus, and the tree version their ids belong to.
    public internal(set) var menuApp: String?
    public internal(set) var menus: [MacMenuItem] = []
    public internal(set) var menuVersion: Int?
    public internal(set) var menuNote: String?
    public internal(set) var menuStale = false

    weak var session: SillSession?
    var menuAnswers: [Int: (MacMenu) -> Void] = [:]

    func post() { NotificationCenter.default.post(name: Self.changed, object: self) }

    // MARK: Actions

    public func select(window id: UInt32) { session?.sendControl(.selectSource, Wire.encode(StreamSource.window(id))) }

    /// The Desktop; tapped again while it streams, the Mac's next display.
    public func selectDesktop() {
        if case .desktop = active, displays >= 2 {
            session?.sendControl(.nextDisplay, Data())
        } else {
            session?.sendControl(.selectSource, Wire.encode(StreamSource.desktop))
        }
    }

    public func command(_ action: WindowCommand.Action, window id: UInt32) {
        session?.sendControl(.windowCommand, Wire.encode(WindowCommand(id: id, action: action)))
    }

    public func launch(_ bundleID: String) { session?.sendControl(.launchApp, Wire.encode(LaunchApp(bundleID: bundleID))) }

    /// One menu's items; `answer` gets the host's reply (items, or a note) on the main queue.
    public func fetch(menu item: MacMenuItem, answer: @escaping (MacMenu) -> Void) {
        guard let session else { return }
        let token = session.nextMenuToken()
        menuAnswers[token] = answer
        session.sendControl(.fetchMenu, Wire.encode(FetchMenu(version: menuVersion, id: item.id, title: item.title, token: token)))
    }

    public func press(_ item: MacMenuItem, answer: @escaping (MacMenu) -> Void) {
        guard let session else { return }
        let token = session.nextMenuToken()
        menuAnswers[token] = answer
        session.sendControl(.pressMenuItem, Wire.encode(PressMenuItem(version: menuVersion, id: item.id, title: item.title, token: token)),
                            afterInput: true)
    }

    // MARK: From the session (main queue)

    func apply(_ list: WindowList) {
        macName = list.macName
        windows = list.windows
        active = list.active
        displays = max(1, list.desktopDisplays ?? 1)
        display = max(1, list.desktopDisplay ?? 1)
        displayNames = list.desktopDisplayNames ?? []
        let ids = Set(list.windows.map(\.id))
        thumbnails = thumbnails.filter { ids.contains($0.key) }
        post()
    }

    func apply(_ menu: MacMenu) {
        if let token = menu.answering, let answer = menuAnswers.removeValue(forKey: token) {
            if menu.menus != nil { applyTop(menu) }
            answer(menu)
            return
        }
        if menu.menus != nil { applyTop(menu) }
    }

    private func applyTop(_ menu: MacMenu) {
        menuVersion = menu.version
        menuApp = menu.app
        menus = menu.menus ?? []
        menuNote = menu.note
        menuStale = menu.stale ?? false
        post()
    }
}
