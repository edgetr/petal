import Foundation

/// What "Import macOS's Dock" makes of Petal's dock. Pure, checked by `macos/checks/run.sh`; `Config.importSystemDock`
/// reads both docks and writes the result.
enum DockImport {
    /// - `apps`, `folders`: Petal's dock now (its apps in order, and its stacks).
    /// - `systemApps`, `systemFolders`: macOS's Dock's.
    /// - `firstSetup`: the welcome isn't finished yet, so nothing of the person's is in Petal's dock to keep.
    /// - `key`: what makes two folders the same one (where each stack really is).
    ///
    /// On the first setup, into a dock with no apps, macOS's Dock becomes Petal's: its apps in its order, and its
    /// folders as the stacks (none, when macOS's Dock has none). Every other time, and on a first
    /// setup whose dock already has apps (an older Petal used without finishing the welcome, an agent's), it only
    /// adds: macOS's apps and folders that Petal's dock doesn't have, after the ones it has, each once; nothing the
    /// person has is moved or removed.
    static func merge(apps: [String], folders: [String], systemApps: [String], systemFolders: [String], firstSetup: Bool,
                      key: (String) -> String = { $0 }) -> (apps: [String], folders: [String]) {
        if firstSetup && apps.isEmpty {
            // (A Dock with nothing in it at all is one that couldn't be read.)
            let unread = systemApps.isEmpty && systemFolders.isEmpty
            return (adding(systemApps, to: [], key: { $0 }), unread ? folders : adding(systemFolders, to: [], key: key))
        }
        return (adding(systemApps, to: apps, key: { $0 }), adding(systemFolders, to: folders, key: key))
    }

    /// `kept` exactly as it is, then each of `new` whose key isn't there yet, once, in order.
    private static func adding(_ new: [String], to kept: [String], key: (String) -> String) -> [String] {
        var seen = Set(kept.map(key))
        return kept + new.filter { seen.insert(key($0)).inserted }
    }
}

/// Petal's dock looks and works as macOS's from 2.2: Finder first among the apps, and Petal's own buttons only for who
/// wants them. Someone who already used Petal keeps the buttons and the icons' size they had; a new dock starts without
/// them. An older Petal kept an app that isn't on this Mac without showing it, and it stays that way (`unseen`) until it's
/// here: it may be on a disk that isn't connected, so it's never taken out. Once, on the files as they are (`Config`).
/// Pure, checked with the import.
enum DockUpgrade {
    /// dock.json's `look` once done.
    static let look = 2
    static let finder = "com.apple.finder"
    /// Settings gone with it: Finder is always there, and an app's menu is macOS's own.
    static let gone = ["finderInDock", "quickActions", "recentFiles"]

    /// Both files after it; nil when it was done before. `here`: whether an app is on this Mac.
    static func run(settings: [String: Any], dock: [String: Any], here: (String) -> Bool) -> (settings: [String: Any], dock: [String: Any])? {
        guard dock["look"] == nil else { return nil }
        var settings = settings, dock = dock
        dock["look"] = look
        for key in gone { settings[key] = nil }
        if let apps = dock["apps"] as? [String] {
            dock["apps"] = apps.filter { $0 != finder }
            let unseen = apps.filter { $0 != finder && !here($0) }
            if !unseen.isEmpty { dock["unseen"] = unseen }
        }
        guard dock["welcomed"] as? Bool == true else { return (settings, dock) }
        for key in ["aiButton", "addButton", "notesPad"] where settings[key] == nil { settings[key] = true }
        if settings["iconSize"] == nil { settings["iconSize"] = 36 }
        return (settings, dock)
    }
}
