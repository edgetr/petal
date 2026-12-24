import AppKit

/// Petal's menus while it's the app in front: the app's own, File, Edit (`EditMenu`), and Window; and the menu of its
/// icon in the Dock.
@MainActor
final class MainMenu: NSObject, NSMenuItemValidation {
    static let shared = MainMenu()
    private var app: PetalApp { PetalApp.shared }

    func make() -> NSMenu {
        let main = EditMenu.make()   // Petal, Edit
        if let petal = main.items.first?.submenu {
            add(petal, "About Petal", #selector(about))
            add(petal, "Check for Updates…", #selector(checkForUpdates))
            petal.addItem(.separator())
            add(petal, "Settings…", #selector(settings), ",")
            petal.addItem(.separator())
            let services = NSMenuItem(title: "Services", action: nil, keyEquivalent: ""), list = NSMenu(title: "Services")
            services.submenu = list
            petal.addItem(services)
            NSApp.servicesMenu = list
            petal.addItem(.separator())
            add(petal, "Hide Petal", #selector(hide), "h")
            add(petal, "Hide Others", #selector(hideOthers), "h", [.command, .option])
            add(petal, "Show All", #selector(showAll))
            petal.addItem(.separator())
            add(petal, "Quit Petal", #selector(quit), "q")
        }
        let file = NSMenu(title: "File")
        add(file, "New Note", #selector(newNote), "n")
        add(file, "Ask Petal AI", #selector(ask), "j")
        file.addItem(.separator())
        add(file, "Close", #selector(close), "w")
        main.insertItem(holder(file), at: 1)

        let window = NSMenu(title: "Window")
        add(window, "Minimize", #selector(minimize), "m")
        add(window, "Zoom", #selector(zoom))
        window.addItem(.separator())
        add(window, "Petal Notes", #selector(notes), "0")
        window.addItem(.separator())
        add(window, "Bring All to Front", #selector(allToFront))
        main.addItem(holder(window))
        NSApp.windowsMenu = window
        return main
    }

    private func holder(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    private func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        menu.addItem(item)
    }

    /// While someone writes in a note on another app's window, the keyboard is Petal's but that app is the one in front:
    /// ⌘Q, ⌘H, ⌘W, ⌘M and ⌘N there are never Petal's own.
    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard NSApp.isActive else { return false }
        switch item.action {
        case #selector(ask): return app.chatProvider != nil
        case #selector(close): return NSApp.keyWindow?.styleMask.contains(.closable) ?? false
        case #selector(minimize): return NSApp.keyWindow?.styleMask.contains(.miniaturizable) ?? false
        case #selector(zoom): return NSApp.keyWindow?.styleMask.contains(.resizable) ?? false
        default: return true
        }
    }

    // MARK: The Dock icon's menu

    /// A new note on what's in front, Petal AI, and what's at work (macOS adds the windows, and its own items, itself).
    func dock() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ActionItem("New Note") { [app] in app.paper.newHere() })
        if app.chatProvider != nil { menu.addItem(ActionItem("Ask Petal AI") { [app] in app.claude.open(asking: nil) }) }
        if let work = Self.atWork() { menu.addItem(work) }
        return menu
    }

    /// "2 at work…": opens the card of what Petal AI is doing; nil with nothing.
    static func atWork() -> NSMenuItem? {
        let count = PetalApp.shared.atWork.items.count
        guard count > 0 else { return nil }
        return ActionItem("\(count) at work…") { PetalApp.shared.popups.showWork() }
    }

    // MARK: What they do

    @objc private func about() { app.settings.show(.about) }
    @objc private func checkForUpdates() { app.updater.check(manual: true); app.settings.show(.about) }
    @objc private func settings() { app.settings.show() }
    @objc private func hide() { NSApp.hide(nil) }
    @objc private func hideOthers() { NSApp.hideOtherApplications(nil) }
    @objc private func showAll() { NSApp.unhideAllApplications(nil) }
    @objc private func quit() { PetalApp.quit() }
    @objc private func newNote() { app.paper.newHere() }
    @objc private func ask() { app.claude.open(asking: nil) }
    @objc private func notes() { app.notesWindow.show() }
    @objc private func close() { NSApp.keyWindow?.performClose(nil) }
    @objc private func minimize() { NSApp.keyWindow?.performMiniaturize(nil) }
    @objc private func zoom() { NSApp.keyWindow?.performZoom(nil) }
    @objc private func allToFront() { NSApp.arrangeInFront(nil) }
}
