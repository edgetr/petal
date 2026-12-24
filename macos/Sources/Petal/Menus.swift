import AppKit
import QuickLookUI

/// The right-click menus, as macOS's own menus (Liquid Glass on macOS 26).
@MainActor
enum Menus {
    static var app: PetalApp { PetalApp.shared }
    static var config: Config { app.config }

    /// The dock's own menu, on its glass, the line between its parts and Petal's own buttons: macOS's Dock's, in its
    /// words, and the few things that are Petal's.
    static func settings(for dock: ScreenDock?) {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: DockWords.hiding(config.autoHide)) { config.setDock("autoHide", !config.autoHide) })
        let magnifies = config.bool("magnification")
        menu.addItem(ClosureMenuItem(title: DockWords.magnification(magnifies)) { config.set("magnification", !magnifies) })
        menu.addItem(choices(DockWords.position, DockWords.positions, now: config.position) { config.setDock("position", $0) })
        menu.addItem(choices(DockWords.minimizeUsing, DockWords.effects, now: config.string("minimizeEffect")) { config.set("minimizeEffect", $0) })
        menu.addItem(.separator())
        // A dock with no apps of its own yet: macOS's Dock, one click away.
        if config.apps.isEmpty { menu.addItem(ClosureMenuItem(title: local("Import macOS’s Dock")) { config.importSystemDock() }) }
        menu.addItem(ClosureMenuItem(title: local("Add to Dock…")) { app.search.open(in: dock) })
        menu.addItem(ClosureMenuItem(title: DockWords.settings) { app.settings.show(.dock) })
        if app.chatProvider != nil { menu.addItem(ClosureMenuItem(title: local("Ask Petal AI…")) { app.claude.open(asking: nil) }) }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: local("Use macOS’s Dock")) { app.useDock("macos") })
        menu.addItem(ClosureMenuItem(title: local("Quit Petal")) { PetalApp.quit() })
        pop(menu)
    }

    // MARK: An icon's menu

    /// The menu of something in the dock: macOS's own Dock's, opened over Petal's icon (NativeDock), with everything it
    /// has: the app's own commands, its windows, Options, Force Quit. Where that can't be (no Accessibility, another
    /// screen's dock, a website, a notebook of Petal Notes), Petal's, laid out the same. `held`: opened by a long press,
    /// with the button still down.
    static func show(_ slot: DockSlot, in dock: ScreenDock, held: Bool = false) {
        if app.docks.usingNative {
            app.docks.afterNative = { [weak dock] in if let dock { show(slot, in: dock) } }
            return
        }
        if slot.kind == .divider { return settings(for: dock) }
        app.tooltips.hide()
        app.popups.closeAll()
        app.previews.hold(true)
        dock.menuOver = slot.id
        let done = {
            app.previews.hold(false)
            if dock.menuOver == slot.id { dock.menuOver = nil }
        }
        guard SystemDock.isReplaced, Windows.trusted, !app.docks.usingNative, let key = native(slot), let panel = dock.panel, panel === app.docks.mainPanel,
              let frame = panel.flippedFrame(of: slot.id) else { return own(slot, in: dock, done) }
        app.docks.usingNative = true
        let cover = DockCover.shared
        cover.put(behind: panel) { covered in
            let turn = cover.current
            NativeDock.shared.openMenu(key, at: frame, vertical: dock.vertical, opened: { ok in
                if ok { app.docks.menuOpen = !covered; return }
                app.docks.usingNative = false
                own(slot, in: dock, done)
            }, closed: {
                app.docks.usingNative = false
                done()
            }, away: {
                if turn == cover.current { app.docks.menuOpen = false }
                cover.take(turn)
            })
        }
    }

    /// The same thing in macOS's Dock.
    private static func native(_ slot: DockSlot) -> NativeDock.Key? {
        switch slot.kind {
        case .app(let item): item.missing || Sites.isWeb(item.id) ? nil : Apps.url(item.id).map { .app(path: $0.path) }
        case .folder(let path): app.paper.notebook(forStack: path) == nil ? .folder(path: Stacks.url(path).path) : nil
        case .file(let path): .file(path: Stacks.url(path).path)
        case .window(let window): .window(title: window.title)
        case .handoff: .handoff
        case .trash: .trash
        case .divider: nil
        }
    }

    private static func own(_ slot: DockSlot, in dock: ScreenDock, _ done: @escaping () -> Void) {
        switch slot.kind {
        case .app(let item) where item.missing || Sites.isWeb(item.id): pop(site(item), by: slot.id, in: dock, done)
        case .app(let item):
            // Its windows (listed as the pointer reached the icon, or else now, off the main thread), for 150 ms at most:
            // past that, the menu opens without them.
            let known = app.previews.knownWindows(item.id)
            guard item.running, known == nil else { return pop(appMenu(item, windows: known ?? []), by: slot.id, in: dock, done) }
            let once = Once(), id = item.id
            let open = { (windows: [AppWindow]) in if once.first() { pop(appMenu(item, windows: windows), by: slot.id, in: dock, done) } }
            openers.async {
                let windows = Previews.windows(of: id)
                DispatchQueue.main.async { MainActor.assumeIsolated { open(windows) } }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { open([]) }
        case .folder(let path): pop(folder(path), by: slot.id, in: dock, done)
        case .file(let path): pop(kept(path), by: slot.id, in: dock, done)
        case .window(let window): pop(minimized(window), by: slot.id, in: dock, done)
        case .trash: pop(trash(), by: slot.id, in: dock, done)
        case .handoff, .divider: done()
        }
    }

    /// The first of several ways something can finish is the one that counts (on the main thread).
    private final class Once {
        private var done = false
        func first() -> Bool { defer { done = true }; return !done }
    }

    private static func appMenu(_ item: DockItem, windows: [AppWindow]) -> NSMenu {
        let menu = NSMenu(), id = item.id, name = Apps.name(id), finder = id == DockUpgrade.finder
        for window in windows.prefix(20) {
            let row = ClosureMenuItem(title: window.title.isEmpty ? name : window.title) { Windows.focus(window, onScreen: app.docks.isOnScreen(window)) }
            if window.minimized { row.state = .mixed }
            menu.addItem(row)
        }
        if !windows.isEmpty { menu.addItem(.separator()) }
        // Named by what ⌘N does in it ("New Message" in Mail); left out when it has nothing on ⌘N or Petal can't tell.
        if item.running, let new = Apps.newItem(id), !new.isEmpty { menu.addItem(ClosureMenuItem(title: new) { app.docks.newWindow(id) }) }
        if !finder {
            let options = NSMenu()
            let kept = config.apps.contains(id)
            options.addItem(item.running
                ? toggle(DockWords.keep, kept) { if kept { config.removeApp(id) } else { config.addApp(id) } }
                : ClosureMenuItem(title: kept ? DockWords.removeFromDock : DockWords.keep) { if kept { config.removeApp(id) } else { config.addApp(id) } })
            options.addItem(ClosureMenuItem(title: DockWords.showInFinder) { if let url = Apps.url(id) { NSWorkspace.shared.activateFileViewerSelecting([url]) } })
            menu.addItem(submenu(DockWords.options, options))
            menu.addItem(.separator())
        }
        guard item.running else {
            menu.addItem(ClosureMenuItem(title: DockWords.open) { app.docks.launch(id) })
            offerMore(menu)
            return menu
        }
        if Windows.trusted, let path = Apps.url(id)?.path { menu.addItem(ClosureMenuItem(title: DockWords.showAllWindows) { NativeDock.shared.showWindows(of: path) }) }
        // Option, held any time the menu is open, makes these the other two.
        let hidden = NSRunningApplication.persons(withBundleIdentifier: id).first?.isHidden ?? false
        menu.addItem(ClosureMenuItem(title: hidden ? DockWords.show : DockWords.hide) { if hidden { app.docks.activate(item) } else { app.docks.hide(id) } })
        menu.addItem(alternate(DockWords.hideOthers) { app.docks.hideOthers(item) })
        if !finder {
            menu.addItem(ClosureMenuItem(title: DockWords.quit) { app.docks.quit(id) })
            menu.addItem(alternate(DockWords.forceQuit) { app.docks.forceQuit(id) })
        }
        offerMore(menu)
        return menu
    }

    /// Without Accessibility an app's own commands and windows can't be in its menu: offered there, where they're missed.
    private static func offerMore(_ menu: NSMenu) {
        guard !Windows.trusted, SystemDock.isReplaced else { return }
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: local("Allow the App’s Own Menu…")) { Windows.askForPermission() })
    }

    /// A website shortcut, or an app that isn't on this Mac any more: open it, or take it out of the dock.
    private static func site(_ item: DockItem) -> NSMenu {
        let menu = NSMenu()
        if !item.missing { menu.addItem(ClosureMenuItem(title: DockWords.open) { Sites.open(item.id) }) }
        menu.addItem(ClosureMenuItem(title: DockWords.removeFromDock) { config.removeApp(item.id) })
        return menu
    }

    /// An app that isn't on this Mac any more, clicked.
    static func missing(_ item: DockItem) {
        let alert = NSAlert()
        alert.messageText = local("“%@” isn’t on this Mac", Apps.name(item.id))
        alert.addButton(withTitle: DockWords.removeFromDock)
        alert.addButton(withTitle: local("Cancel"))
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn { config.removeApp(item.id) }
    }

    private static func minimized(_ window: AppWindow) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: DockWords.open) { Windows.focus(window) })
        menu.addItem(ClosureMenuItem(title: local("Close Window")) { Windows.close(window) })
        return menu
    }

    private static func folder(_ path: String) -> NSMenu {
        let menu = NSMenu()
        if app.paper.notebook(forStack: path) == nil {
            let view = config.folderViews[path] ?? DockMirror.FolderView()
            func change(_ body: (inout DockMirror.FolderView) -> Void) {
                var new = view
                body(&new)
                config.setFolderViews([path: new])
                LiveIcons.shared.look(path)
            }
            menu.addItem(choices(DockWords.sortBy, DockWords.sorts, now: view.sort) { value in change { $0.sort = value } })
            menu.addItem(choices(DockWords.displayAs, DockWords.displays, now: view.display) { value in change { $0.display = value } })
            menu.addItem(choices(DockWords.showAs, DockWords.views, now: view.view) { value in change { $0.view = value } })
            menu.addItem(.separator())
        }
        menu.addItem(options(path))
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: DockWords.open(Stacks.name(path))) { NSWorkspace.shared.open(Stacks.url(path)) })
        return menu
    }

    /// A file kept in the dock.
    private static func kept(_ path: String) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(options(path))
        menu.addItem(ClosureMenuItem(title: DockWords.open) { NSWorkspace.shared.open(Stacks.url(path)) })
        return menu
    }

    private static func options(_ path: String) -> NSMenuItem {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: DockWords.removeFromDock) { Removal.take(DockSlot.folder(path)) })
        menu.addItem(ClosureMenuItem(title: DockWords.showInFinder) { NSWorkspace.shared.activateFileViewerSelecting([Stacks.url(path)]) })
        return submenu(DockWords.options, menu)
    }

    private static func trash() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: DockWords.open) { Stacks.openTrash() })
        let empty = ClosureMenuItem(title: DockWords.emptyTrash) {
            let alert = NSAlert()
            alert.messageText = local("Empty the Trash?")
            alert.informativeText = local("Everything in it is deleted for good.")
            alert.addButton(withTitle: DockWords.emptyTrash).hasDestructiveAction = true
            alert.addButton(withTitle: local("Cancel"))
            NSApp.activate()
            if alert.runModal() == .alertFirstButtonReturn { Stacks.emptyTrash() }
        }
        empty.isEnabled = !app.signals.trashEmpty
        menu.autoenablesItems = false
        menu.addItem(empty)
        return menu
    }

    // MARK: Petal's own buttons

    static func media(_ playing: NowPlaying) {
        let menu = NSMenu()
        menu.addItem(header(Apps.name(playing.player)))
        menu.addItem(ClosureMenuItem(title: local("Previous Track")) { app.signals.control("previous track") })
        menu.addItem(ClosureMenuItem(title: local("Next Track")) { app.signals.control("next track") })
        menu.addItem(ClosureMenuItem(title: local("Show Player")) { app.docks.launch(playing.player) })
        pop(menu)
    }

    /// A file in an open stack, with what Finder offers for it. The apps that open it come from Launch Services,
    /// off the dock's thread; the menu opens once they're known.
    static func file(_ url: URL, done: @escaping () -> Void) {
        openers.async {
            let preferred = NSWorkspace.shared.urlForApplication(toOpen: url)
            let others = NSWorkspace.shared.urlsForApplications(toOpen: url).filter { $0 != preferred }
            let apps = ([preferred].compactMap { $0 } + others).map { app in
                (url: app, name: FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: ""),
                 icon: NSWorkspace.shared.icon(forFile: app.path))
            }
            let sortedOthers = apps.dropFirst(preferred == nil ? 0 : 1).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let list = Array(apps.prefix(preferred == nil ? 0 : 1)) + sortedOthers
            DispatchQueue.main.async {
                MainActor.assumeIsolated { fileMenu(url, apps: list, preferred: preferred != nil, done: done) }
            }
        }
    }

    nonisolated private static let openers = DispatchQueue(label: "petal.openers", qos: .userInitiated)

    private static func fileMenu(_ url: URL, apps: [(url: URL, name: String, icon: NSImage)], preferred: Bool, done: @escaping () -> Void) {
        let menu = NSMenu()
        menu.addItem(ClosureMenuItem(title: DockWords.open) { NSWorkspace.shared.open(url); done() })
        let openWith = NSMenuItem(title: local("Open With"), action: nil, keyEquivalent: "")
        let choices = NSMenu()
        for (index, app) in apps.enumerated() {
            let item = ClosureMenuItem(title: preferred && index == 0 ? local("%@ (default)", app.name) : app.name) {
                NSWorkspace.shared.open([url], withApplicationAt: app.url, configuration: NSWorkspace.OpenConfiguration())
                done()
            }
            item.image = icon(app.icon)
            choices.addItem(item)
            if preferred && index == 0 && apps.count > 1 { choices.addItem(.separator()) }
        }
        openWith.submenu = choices
        openWith.isEnabled = !apps.isEmpty
        menu.addItem(openWith)
        menu.addItem(.separator())
        menu.addItem(ClosureMenuItem(title: DockWords.showInFinder) { NSWorkspace.shared.activateFileViewerSelecting([url]); done() })
        menu.addItem(ClosureMenuItem(title: local("Copy")) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([url as NSURL])
        })
        menu.addItem(NSSharingServicePicker(items: [url]).standardShareMenuItem)
        menu.addItem(ClosureMenuItem(title: local("Quick Look")) { done(); QuickLook.shared.show(url) })
        menu.addItem(.separator())
        // Through the Trash, so Finder can put it back.
        menu.addItem(ClosureMenuItem(title: local("Move to Trash")) {
            NSWorkspace.shared.recycle([url]) { _, _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { app.signals.lookAtTrash() } }
            }
        })
        pop(menu)
    }

    // MARK: Pieces

    static func header(_ title: String) -> NSMenuItem { NSMenuItem.sectionHeader(title: title) }

    static func toggle(_ title: String, _ on: Bool, _ action: @escaping () -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, handler: action)
        item.state = on ? .on : .off
        return item
    }

    /// Shown in the place of the item before it while Option is held.
    private static func alternate(_ title: String, _ action: @escaping () -> Void) -> NSMenuItem {
        let item = ClosureMenuItem(title: title, handler: action)
        item.isAlternate = true
        item.keyEquivalentModifierMask = .option
        return item
    }

    private static func submenu(_ title: String, _ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    /// One of several, the current one ticked.
    private static func choices<Value: Equatable>(_ title: String, _ values: [(Value, String)], now: Value, _ choose: @escaping (Value) -> Void) -> NSMenuItem {
        let menu = NSMenu()
        for (value, name) in values { menu.addItem(toggle(name, value == now) { choose(value) }) }
        return submenu(title, menu)
    }

    static func icon(_ image: NSImage) -> NSImage {
        let small = image.copy() as! NSImage
        small.size = NSSize(width: 16, height: 16)
        return small
    }

    /// By its icon, past the glass: where macOS's Dock's menus open, wherever on the icon the pointer is.
    private static func pop(_ menu: NSMenu, by id: String, in dock: ScreenDock, _ done: () -> Void) {
        defer { done() }
        guard let panel = dock.panel, let slot = panel.screenFrame(of: id) else { return pop(menu) }
        let size = menu.size, edge = panel.popupEdge, gap: CGFloat = 6
        // (A menu is placed by its top left corner.)
        let corner = switch dock.layout.position {
        case "left": CGPoint(x: edge.maxX + gap, y: slot.midY + size.height / 2)
        case "right": CGPoint(x: edge.minX - gap - size.width, y: slot.midY + size.height / 2)
        default: CGPoint(x: slot.midX - size.width / 2, y: edge.maxY + gap + size.height)
        }
        menu.popUp(positioning: nil, at: corner, in: nil)
    }

    /// At the pointer.
    private static func pop(_ menu: NSMenu) {
        app.tooltips.hide()
        app.previews.hold(true)   // none behind the menu, nor one that was about to open
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        app.previews.hold(false)
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { handler() }
}

/// Quick Look for a file in a stack. Petal has no window of its own for the panel to belong to, so Petal answers for
/// it from the end of the app's responder chain.
@MainActor
final class QuickLook: NSResponder, QLPreviewPanelDataSource {
    static let shared = QuickLook()
    private var url: URL?

    func show(_ url: URL) {
        self.url = url
        if NSApp.nextResponder !== self { NSApp.nextResponder = self }
        guard let panel = QLPreviewPanel.shared() else { return }
        NSApp.activate()
        if panel.isVisible { panel.reloadData() } else { panel.makeKeyAndOrderFront(nil) }
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { true }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = self
        panel.reloadData()
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
        panel.dataSource = nil
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int {
        MainActor.assumeIsolated { url == nil ? 0 : 1 }
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        MainActor.assumeIsolated { url as NSURL? }
    }
}
