import AppKit

/// An installed app.
struct InstalledApp: Identifiable, Hashable {
    let id: String   // bundle identifier
    let name: String
    let url: URL
}

/// Installed apps by bundle id, their names and icons, and the "+" search.
@MainActor
enum Apps {
    private static var icons: [String: NSImage] = [:]
    private static var names: [String: String] = [:]
    private static var cachedList: [InstalledApp]?
    private static var listedAt = Date.distantPast

    private static var urls: [String: URL?] = [:]
    private static var urlsAt = Date()
    /// When each app whose icon is kept was last changed on the disk: an update brings a new icon.
    private static var stamps: [String: Date] = [:]

    /// Where an app is: its own path, when the dock knows it by that (AppKey), or where Launch Services says. Kept, and
    /// looked up again off the main thread once a minute (an app moved, installed, updated or removed; every few seconds
    /// while one isn't there), so the dock never waits on Launch Services while it draws.
    static func url(_ id: String) -> URL? {
        if Date().timeIntervalSince(urlsAt) > (urls.values.contains { $0 == nil } ? 5 : 60) { recheckURLs() }
        if let known = urls[id] { return known }
        let found = locate(id)
        urls[id] = found
        return found
    }

    /// Asks Launch Services, or looks. Any thread. An app in the Trash is gone, and so is one that isn't where Launch
    /// Services says (it goes on naming an app for a while after its disk is ejected).
    nonisolated static func locate(_ id: String) -> URL? {
        guard !Sites.isWeb(id) else { return nil }
        if AppKey.isPath(id) { return FileManager.default.fileExists(atPath: id) ? URL(fileURLWithPath: id) : nil }
        let trash = Stacks.trash.path + "/"
        func here(_ url: URL) -> Bool { !url.path.hasPrefix(trash) && FileManager.default.fileExists(atPath: url.path) }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        return here(url) ? url : NSWorkspace.shared.urlsForApplications(withBundleIdentifier: id).first(where: here)
    }

    nonisolated static func stamp(_ url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.appending(path: "Contents/Info.plist").path))?[.modificationDate] as? Date
    }

    private static func recheckURLs() {
        urlsAt = Date()
        let ids = Array(urls.keys), kept = Set(icons.keys)
        DispatchQueue.global(qos: .utility).async {
            var fresh: [String: URL?] = [:], changed: [String: Date] = [:]
            for id in ids {
                let url = locate(id)
                fresh[id] = url
                if kept.contains(id), let url { changed[id] = stamp(url) }
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    var moved = false
                    for (id, url) in fresh where urls[id] != url {
                        urls[id] = url
                        renew(id)
                        moved = true
                    }
                    for (id, date) in changed {
                        if let old = stamps[id], old != date { renew(id) }
                        stamps[id] = date
                    }
                    if moved { PetalApp.shared.docks?.refresh(quick: true) }
                }
            }
        }
    }

    /// An app's icon and name are read again (it was updated, moved or put back).
    private static func renew(_ id: String) {
        icons[id] = nil
        names[id] = nil
        KeptApps.changed(id)
        LiveIcons.shared.changed(id)
    }

    /// The icons' look changed: every one is read again. `drawn`: those that draw their own (Calendar, Clock) keep the
    /// picture they have until the new one is in, never their plain icon in between.
    static func forgetIcons(except drawn: [String]) { icons = icons.filter { drawn.contains($0.key) } }

    /// An app's own live icon (Calendar's date, Clock's hands: LiveIcons).
    static func setIcon(_ image: NSImage, for id: String) {
        icons[id] = image
        LiveIcons.shared.changed(id)
    }

    /// Goes up each time an app's icon is another one.
    static func iconVersion(_ id: String) -> Int { LiveIcons.shared.version(of: id) }

    /// An app's name as Finder and macOS's Dock say it, in the Mac's language.
    nonisolated static func title(of url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        return plain(name.hasSuffix(".app") ? String(name.dropLast(4)) : name)
    }

    /// A name without invisible formatting marks (some apps put a left-to-right mark before theirs).
    nonisolated static func plain(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.properties.generalCategory != .format }))
            .trimmingCharacters(in: .whitespaces)
    }

    /// Names in a sentence: "Figma", "Figma and Linear", "Figma, Linear and Notion", "Figma, Linear and 2 more".
    nonisolated static func listed(_ names: [String]) -> String {
        switch names.count {
        case 0: return ""
        case 1: return names[0]
        case 2, 3: return names.dropLast().joined(separator: ", ") + " and " + names.last!
        default: return names.prefix(2).joined(separator: ", ") + " and \(names.count - 2) more"
        }
    }

    /// Something the dock can show: an installed app, or a website shortcut.
    static func shows(_ id: String) -> Bool { Sites.isWeb(id) || url(id) != nil }

    // MARK: What ⌘N does

    /// The title of the app's own menu item for ⌘N ("New Window", "New Message"), "" when it has none; nil until
    /// looked up. Its right-click menu names "New Window" by it.
    static func newItem(_ id: String) -> String? { newItems[id] }
    private static var newItems: [String: String] = [:]
    private static var lookingNew: Set<String> = []

    /// Looks up what ⌘N is in a running app, off the main thread, once per app.
    static func prefetchNewItem(_ id: String) {
        guard newItems[id] == nil, !lookingNew.contains(id),
              let pid = NSRunningApplication.persons(withBundleIdentifier: id).first?.processIdentifier else { return }
        lookingNew.insert(id)
        DispatchQueue.global(qos: .utility).async {
            let title = newItemTitle(pid: pid)
            DispatchQueue.main.async { MainActor.assumeIsolated { found(title, newItemFor: id) } }
        }
    }

    static func found(_ title: String?, newItemFor id: String) {
        lookingNew.remove(id)
        if let title { newItems[id] = title }
    }

    /// The title of the menu item whose shortcut is ⌘N alone (the one "New Window" presses), "" when there's none,
    /// nil when the app's menus can't be read. Off the main thread.
    nonisolated static func newItemTitle(pid: pid_t) -> String? {
        guard Windows.trusted else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        guard let bar: AXUIElement = Windows.value(app, kAXMenuBarAttribute),
              let menus: [AXUIElement] = Windows.value(bar, kAXChildrenAttribute) else { return nil }
        func find(_ element: AXUIElement, depth: Int) -> String? {
            guard depth < 4, let children: [AXUIElement] = Windows.value(element, kAXChildrenAttribute) else { return nil }
            for child in children {
                if let char: String = Windows.value(child, kAXMenuItemCmdCharAttribute), char.uppercased() == "N",
                   let modifiers: Int = Windows.value(child, kAXMenuItemCmdModifiersAttribute), modifiers == 0 {
                    return Windows.value(child, kAXTitleAttribute) ?? ""
                }
                if let found = find(child, depth: depth + 1) { return found }
            }
            return nil
        }
        for menu in menus.dropFirst() {   // past the Apple menu, as Windows.pressMenuItem
            if let title = find(menu, depth: 0) { return title }
        }
        return ""
    }

    static func name(_ id: String) -> String {
        if Sites.isWeb(id) { return Sites.domain(id) ?? id }   // a website shortcut is called by its site
        if let name = names[id] { return name }
        guard let url = url(id) else { return KeptApps.name(id) ?? (AppKey.isPath(id) ? title(of: URL(fileURLWithPath: id)) : id) }
        let name = title(of: url)
        names[id] = name
        return name
    }

    static func icon(_ id: String) -> NSImage {
        if Sites.isWeb(id) { return Sites.shared.tile(id) }
        if let icon = icons[id] { return icon }
        let icon = url(id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? KeptApps.picture(id) ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil)!
        icons[id] = icon
        return icon
    }

    static func icon(file url: URL) -> NSImage { NSWorkspace.shared.icon(forFile: url.path) }

    /// The icon if it's been read already (never touches the disk).
    static func cachedIcon(_ id: String) -> NSImage? { icons[id] }

    /// An app's name when Petal has it already (never asks Launch Services).
    static func cachedName(_ id: String) -> String? { Sites.isWeb(id) ? name(id) : names[id] }

    /// Reads an app's name off the main thread, kept for next time (its bundle id for an app that's gone).
    static func loadName(_ id: String, _ done: @escaping @MainActor (String) -> Void) {
        if let known = cachedName(id) { return done(known) }
        DispatchQueue.global(qos: .utility).async {
            let found = locate(id).map(title)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let found, names[id] == nil { names[id] = found }
                    done(names[id] ?? id)
                }
            }
        }
    }

    /// Reads an app's icon off the main thread, kept for next time (a plain one for an app that's gone).
    static func loadIcon(_ id: String, _ done: @escaping @MainActor (NSImage) -> Void) {
        if let icon = icons[id] { return done(icon) }
        DispatchQueue.global(qos: .utility).async {
            let icon = locate(id).map { NSWorkspace.shared.icon(forFile: $0.path) }
                ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil)!
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if icons[id] == nil { icons[id] = icon }
                    done(icons[id] ?? icon)
                }
            }
        }
    }

    /// Every app in the usual places. Read once (ahead of time, by `warm`), then again off the main thread at most
    /// once a minute, so the "+" search never waits for the disk.
    static func installed() -> [InstalledApp] {
        if cachedList == nil { adopt(scan()) }
        if Date().timeIntervalSince(listedAt) > 60 && !scanning {
            scanning = true
            listedAt = Date()
            DispatchQueue.global(qos: .utility).async {
                let fresh = scan()
                DispatchQueue.main.async { MainActor.assumeIsolated { adopt(fresh); scanning = false } }
            }
        }
        return cachedList ?? []
    }
    private static var scanning = false

    private static func adopt(_ list: [InstalledApp]) {
        for app in list where names[app.id] == nil { names[app.id] = app.name }
        for app in list where urls[app.id] == nil { urls[app.id] = app.url }
        if list != cachedList { cachedList = list }
        listedAt = Date()
    }

    nonisolated private static func scan() -> [InstalledApp] {
        let roots = ["/Applications", "/System/Applications", "/System/Applications/Utilities",
                     NSHomeDirectory() + "/Applications", "/Applications/Utilities"]
        var seen = Set<String>()
        var list: [InstalledApp] = []
        for root in roots {
            let enumerator = FileManager.default.enumerator(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil,
                                                            options: [.skipsHiddenFiles, .skipsPackageDescendants])
            while let url = enumerator?.nextObject() as? URL {
                if enumerator?.level ?? 0 > 2 { enumerator?.skipDescendants(); continue }
                guard url.pathExtension == "app", let bundle = Bundle(url: url), let id = bundle.bundleIdentifier, !seen.contains(id) else { continue }
                seen.insert(id)
                list.append(InstalledApp(id: id, name: title(of: url), url: url))
            }
        }
        list.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return list
    }

    /// At launch, off the main thread: the installed apps and their icons, so the first "+" search opens at once.
    static func warm() {
        DispatchQueue.global(qos: .utility).async {
            let list = scan()
            let pictures = list.map { ($0.id, NSWorkspace.shared.icon(forFile: $0.url.path)) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    adopt(list)
                    for (id, icon) in pictures where icons[id] == nil { icons[id] = icon }
                }
            }
        }
    }

    /// Apps whose name starts with, then contains, the query.
    static func search(_ query: String) -> [InstalledApp] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return installed() }
        let all = installed()
        var starts: [InstalledApp] = []
        var contains: [InstalledApp] = []
        for app in all {
            guard let found = app.name.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
            if found.lowerBound == app.name.startIndex { starts.append(app) } else { contains.append(app) }
        }
        return starts + contains
    }
}
