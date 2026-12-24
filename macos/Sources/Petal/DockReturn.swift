import AppKit

/// Petal was a dock until 3.0: it hid macOS's Dock and kept its settings in a file until it quit. The first start of a
/// Petal without a dock gives macOS's Dock back exactly as it was, and takes away what the old one kept around it: the
/// saved settings, the background helper that watched over the Dock, and Petal's own dock's files. A Mac with none of
/// those is left alone.
enum DockReturn {
    private static let folder = Config.folder
    private static var plist: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents/\(label).plist") }
    private static let label = "tech.edgetr.petal.guard"
    private static let domain = "com.apple.dock" as CFString

    /// The old dock's files, all but dock.json (which goes last, once what's still used in it is kept elsewhere).
    private static var files: [URL] {
        ["macos-dock.json", "macos-dock.plist", "macos-dock.login", "macos-dock.giving", "macos-dock.crashes", "modes.json"].map { folder.appending(path: $0) }
            + [Config.supportFolder.appending(path: "dock-apps.plist")]
    }

    /// Off the main thread, at start. Only for the person's own Petal: never on another folder's settings, nor headless.
    static func run() {
        guard !Headless.on, (ProcessInfo.processInfo.environment["PETAL_CONFIG_DIR"] ?? "").isEmpty else { return }
        let dock = folder.appending(path: "dock.json")
        let there = { (url: URL) in FileManager.default.fileExists(atPath: url.path) }
        guard there(plist) || there(dock) || files.contains(where: there) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            // The helper first: it writes the same settings, and mustn't while this does.
            if there(plist) {
                run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"])
                try? FileManager.default.removeItem(at: plist)
            }
            giveBack()
            for file in files { try? FileManager.default.removeItem(at: file) }
            // `welcomed` is all of it Petal still goes by (Config.welcomed).
            if let old = Config.parse(dock) {
                guard old["welcomed"] as? Bool != true || PetalState.set("welcomed", true) else { return }
            }
            try? FileManager.default.removeItem(at: dock)
        }
    }

    private static func giveBack() {
        let backup = folder.appending(path: "macos-dock.json"), tiles = folder.appending(path: "macos-dock.plist")
        let saved = FileManager.default.fileExists(atPath: backup.path) ? Config.readObject(backup) : nil
        let back = SystemDockRules.giveBack(saved: saved, tiles: saved == nil ? nil : NSDictionary(contentsOf: tiles) as? [String: Any],
                                            delay: read("autohide-delay"))
        var changed = false
        for (key, value) in back {
            let new = value is NSNull ? nil : value as AnyObject, now = read(key) as AnyObject?
            guard !(new == nil && now == nil), new?.isEqual(now) != true else { continue }
            CFPreferencesSetValue(key as CFString, new, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            changed = true
        }
        guard changed else { return }
        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        run("/usr/bin/killall", ["Dock"])   // macOS starts it again at once, with its own settings
    }

    private static func read(_ key: String) -> Any? {
        CFPreferencesCopyValue(key as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    private static func run(_ path: String, _ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return }
        process.waitUntilExit()
    }
}
