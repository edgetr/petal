import AppKit

/// An installed app.
struct InstalledApp: Identifiable, Hashable {
    let id: String   // bundle identifier
    let name: String
    let url: URL
}

/// Installed apps by bundle id: where they are, their names and icons, which are running, and opening one.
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

    /// Where an app is: its own path, when it's known by that (AppKey), or where Launch Services says. Kept, and
    /// looked up again off the main thread once a minute (an app moved, installed, updated or removed; every few seconds
    /// while one isn't there), so nothing waits on Launch Services while it draws.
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
        let trash = NSHomeDirectory() + "/.Trash/"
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
                    for (id, url) in fresh where urls[id] != url {
                        urls[id] = url
                        renew(id)
                    }
                    for (id, date) in changed {
                        if let old = stamps[id], old != date { renew(id) }
                        stamps[id] = date
                    }
                }
            }
        }
    }

    /// An app's icon and name are read again (it was updated, moved or put back).
    private static func renew(_ id: String) {
        icons[id] = nil
        names[id] = nil
    }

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

    static func name(_ id: String) -> String {
        if Sites.isWeb(id) { return Sites.domain(id) ?? id }   // a website is called by its site
        if let name = names[id] { return name }
        guard let url = url(id) else { return AppKey.isPath(id) ? title(of: URL(fileURLWithPath: id)) : id }
        let name = title(of: url)
        names[id] = name
        return name
    }

    static func icon(_ id: String) -> NSImage {
        if let icon = icons[id] { return icon }
        let icon = url(id).map { NSWorkspace.shared.icon(forFile: $0.path) } ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil)!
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
    /// once a minute, so a search never waits for the disk.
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

    /// At launch, off the main thread: the installed apps and their icons, so the first look for one is quick.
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

    // MARK: Running and opening

    /// The running apps the person sees in the Dock, by how Petal knows them (`AppKey`): never a browser Petal started
    /// for a run (the same app as the person's, as a second process).
    nonisolated static func running() -> [String: NSRunningApplication] {
        var running: [String: NSRunningApplication] = [:]
        for app in NSWorkspace.shared.personsApplications where app.activationPolicy == .regular {
            if let id = AppKey.of(app), running[id] == nil { running[id] = app }
        }
        return running
    }

    /// Opens an app, with files when given.
    static func open(_ id: String, files: [URL] = []) {
        guard let url = url(id) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        // While a run has a browser of its own going, macOS would take that copy for the app: the person's own is
        // opened as a new one.
        if RunBrowsers.running(bundle: id) { configuration.createsNewApplicationInstance = true }
        if files.isEmpty {
            NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        } else {
            NSWorkspace.shared.open(files, withApplicationAt: url, configuration: configuration)
        }
    }
}
