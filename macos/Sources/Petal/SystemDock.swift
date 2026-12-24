import AppKit

/// Petal replaces macOS's Dock while it runs: that Dock is set to hide, to wait 1000 seconds before it shows and to take
/// no time coming or going, so it's never seen, and it's given the same apps, folders, size and edge as Petal's
/// (DockMirror.swift). It then sits, unseen, exactly where Petal's dock is: its real menus and stacks open over Petal's
/// icons (NativeDock.swift), windows minimize toward the right place, and where macOS shows it whatever its settings
/// say (Mission Control, a full-screen app's edge, ⌃F3) it looks like the same dock. It doesn't bounce (`no-bouncing`): a
/// hidden Dock still slides out to bounce an app, and Petal's own icons do that.
///
/// The Dock's own settings are saved before they change, to ~/.config/petal/macos-dock.json (how it hides, its size and
/// edge) and macos-dock.plist (its apps, folders and the rest), and those files are the promise to put them back:
/// quitting Petal gives the Dock back exactly as it was; if Petal crashes, the next launch keeps the saved settings (it
/// doesn't save the hidden ones over them), and the next quit restores them.
@MainActor
enum SystemDock {
    nonisolated static let backup = Config.folder.appending(path: "macos-dock.json")
    static let tilesBackup = Config.folder.appending(path: "macos-dock.plist")
    /// Logging out or shutting down with Petal opening at login: the Dock stays hidden, so it never flashes up before
    /// Petal is there. DockGuard waits a little for Petal then, and gives the Dock back if it doesn't come.
    static let kept = Config.folder.appending(path: "macos-dock.login")
    /// There while DockGuard gives the Dock back: a Petal opening just then waits for it to be done (`replace`).
    static let giving = Config.folder.appending(path: "macos-dock.giving")

    /// How it hides, its size and its edge.
    private static let keys = ["autohide", "autohide-delay", "autohide-time-modifier", "tilesize", "orientation", "no-bouncing"]
    /// What it holds and how it looks: Petal's own while Petal is the dock.
    nonisolated static let mirrored = ["persistent-apps", "persistent-others", "magnification", "largesize", "minimize-to-application",
                                       "show-recents", "mineffect", "launchanim", "show-process-indicators", "static-only"]

    nonisolated static var isReplaced: Bool { FileManager.default.fileExists(atPath: backup.path) }

    // MARK: The Dock's settings

    nonisolated private static let domain = "com.apple.dock" as CFString

    nonisolated static func read(_ key: String) -> Any? {
        CFPreferencesCopyValue(key as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    private static func write(_ key: String, _ value: Any?) {
        CFPreferencesSetValue(key as CFString, value.flatMap { $0 is NSNull ? nil : $0 as CFPropertyList }, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    nonisolated static func synchronize() {
        CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    /// The person's own setting: the saved one while Petal has the Dock.
    nonisolated static func own(_ key: String) -> Any? {
        let json = Config.folder.appending(path: "macos-dock.json"), plist = Config.folder.appending(path: "macos-dock.plist")
        guard FileManager.default.fileExists(atPath: json.path) else { return read(key) }
        if mirrored.contains(key) {
            guard let saved = NSDictionary(contentsOf: plist) as? [String: Any] else { return read(key) }
            return saved[key]
        }
        let saved = SystemDockRules.own(Config.readObject(json))
        return saved[key].flatMap { $0 is NSNull ? nil : $0 }
    }

    // MARK: Reading the person's Dock

    /// The apps in macOS's Dock, in its order: "Import Dock" makes them Petal's apps.
    static func apps() -> [String] { readApps() }

    /// The same, from any thread (the settings window shows `PetalApp.systemDockApps`, read off the main thread).
    nonisolated static func readApps() -> [String] {
        (own("persistent-apps") as? [DockMirror.Tile] ?? []).compactMap { tile -> String? in
            guard let id = DockMirror.app(tile) else { return nil }
            // By its identifier when the app itself says one (a tile may not); one copy of two, by where it is.
            guard let path = DockMirror.path(tile), let own = Bundle(path: path)?.bundleIdentifier else { return id }
            if path.hasPrefix("/System/") { return own }
            let first = NSWorkspace.shared.urlForApplication(withBundleIdentifier: own)?.resolvingSymlinksInPath().path
            return first == nil || first == URL(fileURLWithPath: path).resolvingSymlinksInPath().path ? own : path
        }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
    }

    /// The folders and files in macOS's Dock (Downloads, Screenshots…), written with ~ as Petal keeps them, and how
    /// each folder shows.
    nonisolated static func others() -> [(path: String, view: DockMirror.FolderView?)] {
        DockMirror.others(own("persistent-others") as? [DockMirror.Tile] ?? []).map { (short($0.path), $0.view) }
    }

    static func folders() -> [String] { others().map(\.path) }

    nonisolated static func short(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// How the person's own Dock looks and behaves, for bringing it into Petal the first time.
    struct Looks: Equatable {
        var tile = 48.0
        var position = "bottom"
        var autoHide = false
        var magnifies = false
        var large = 72.0
        var intoIcon = false
        var recents = true
        var effect = "genie"
        var bounces = true
        var dots = true
    }

    nonisolated static func looks() -> Looks {
        func number(_ key: String) -> Double? { (own(key) as? NSNumber)?.doubleValue }
        func flag(_ key: String) -> Bool? { (own(key) as? NSNumber)?.boolValue }
        var looks = Looks()
        if let tile = number("tilesize") { looks.tile = min(128, max(16, tile)).rounded() }
        if let side = own("orientation") as? String, ["left", "right", "bottom"].contains(side) { looks.position = side }
        looks.autoHide = flag("autohide") ?? false
        looks.magnifies = flag("magnification") ?? false
        looks.large = number("largesize") ?? looks.tile * 1.5
        looks.intoIcon = flag("minimize-to-application") ?? false
        looks.recents = flag("show-recents") ?? true
        looks.effect = own("mineffect") as? String ?? "genie"
        looks.bounces = flag("launchanim") ?? true
        looks.dots = flag("show-process-indicators") ?? true
        return looks
    }

    // MARK: What it's given

    /// Petal's dock, as macOS's hidden one is to match it.
    struct Want: Equatable {
        var apps: [DockMirror.App]
        var others: [DockMirror.Other]
        var looks: Looks
    }
    private static var given: Want?

    /// Writes what `want` says; returns whether the Dock has to start again to take it (its size and edge it follows
    /// at once).
    private static func give(_ want: Want) -> Bool {
        let known = [own("persistent-apps"), read("persistent-apps"), own("persistent-others"), read("persistent-others")]
            .compactMap { $0 as? [DockMirror.Tile] }.flatMap { $0 }
        let apps = DockMirror.tiles(want.apps, known: known), others = DockMirror.tiles(want.others, known: known)
        let looks = want.looks
        var changed: Set<String> = []
        func set(_ key: String, _ value: Any?, same: Bool) {
            guard !same else { return }
            write(key, value)
            changed.insert(key)
        }
        func flag(_ key: String, _ value: Bool, fallback: Bool) { set(key, value, same: ((read(key) as? NSNumber)?.boolValue ?? fallback) == value) }
        set("persistent-apps", apps, same: DockMirror.same(read("persistent-apps") as? [DockMirror.Tile] ?? [], apps) && read("persistent-apps") != nil)
        set("persistent-others", others, same: DockMirror.same(read("persistent-others") as? [DockMirror.Tile] ?? [], others) && read("persistent-others") != nil)
        set("tilesize", looks.tile, same: abs(((read("tilesize") as? NSNumber)?.doubleValue ?? 0) - looks.tile) < 0.25)
        set("orientation", looks.position, same: read("orientation") as? String ?? "bottom" == looks.position)
        flag("magnification", looks.magnifies, fallback: false)
        set("largesize", looks.large, same: abs(((read("largesize") as? NSNumber)?.doubleValue ?? 0) - looks.large) < 1)
        flag("minimize-to-application", looks.intoIcon, fallback: false)
        flag("show-recents", looks.recents, fallback: true)
        set("mineffect", looks.effect, same: read("mineffect") as? String ?? "genie" == looks.effect)
        flag("launchanim", looks.bounces, fallback: true)
        flag("show-process-indicators", looks.dots, fallback: true)
        flag("static-only", false, fallback: false)
        given = want
        return !changed.subtracting(["tilesize", "orientation", "largesize"]).isEmpty
    }

    /// What keeps it out of sight. Returns whether any of it wasn't so already.
    private static func hide() -> Bool {
        var changed = false
        for (key, value) in [("autohide", true as Any), ("autohide-delay", 1000.0), ("autohide-time-modifier", 0.0), ("no-bouncing", true)]
        where !((read(key) as? NSNumber)?.isEqual(to: value as! NSNumber) ?? false) {
            write(key, value)
            changed = true
        }
        return changed
    }

    /// Hides macOS's Dock behind Petal's, only once its own settings are saved. Returns false, leaving it alone, if they
    /// can't be.
    @discardableResult
    static func replace(_ want: Want) -> Bool {
        try? FileManager.default.removeItem(at: kept)
        waitForGuard()
        // Saved once, before the first change. Files from an older Petal lack the newer settings: theirs now are still
        // the person's own, so they're added.
        // Never Petal's own hiding as theirs: a Dock found already hidden (its file lost while Petal was the dock)
        // is saved as macOS's default instead (SystemDockRules.own).
        let found = isReplaced ? Config.readObject(backup) : [:]
        // What it holds first: the other file says it's all saved.
        if !isReplaced || !FileManager.default.fileExists(atPath: tilesBackup.path) {
            var tiles: [String: Any] = [:]
            for key in mirrored { if let value = read(key) { tiles[key] = value } }
            guard let data = try? PropertyListSerialization.data(fromPropertyList: tiles, format: .binary, options: 0),
                  (try? data.write(to: tilesBackup, options: .atomic)) != nil else { return false }
        }
        var saved = found
        let missing = keys.filter { saved[$0] == nil }
        for key in missing { saved[key] = read(key) ?? NSNull() }
        saved = SystemDockRules.own(saved)
        if !missing.isEmpty || !NSDictionary(dictionary: saved).isEqual(to: found) {
            Config.writeObject(saved, to: backup)
            // Read back: every setting Petal changes must be saved before it changes one.
            let written = Config.readObject(backup)
            guard isReplaced, keys.allSatisfy({ written[$0] != nil }) else { return false }
        }
        let hidden = hide()
        let restart = give(want)
        synchronize()
        // A Dock that started hidden with all of this already (Petal kept it so at logout) is left as it is, told only
        // its size and edge (what's in its settings it reads as it starts).
        if hidden || restart { restartDock() } else {
            NativeDock.shared.follow(tile: want.looks.tile, position: want.looks.position)
            settled()
        }
        watch(true)
        return true
    }

    /// The guard, giving the Dock back after a crash or a power cut, is done within a second or so: what it puts back is
    /// what's saved then.
    private static func waitForGuard() {
        for _ in 0..<50 {
            guard let made = (try? FileManager.default.attributesOfItem(atPath: giving.path))?[.modificationDate] as? Date,
                  abs(made.timeIntervalSinceNow) < 30 else { return }
            usleep(100_000)
        }
    }

    // MARK: Keeping it the same

    private static var pending: DispatchWorkItem?
    /// What `pending` will give it.
    private static var waiting: Want?
    private static func stopWaiting() {
        pending?.cancel()
        pending = nil
        waiting = nil
    }

    /// Petal's dock changed: the hidden one follows, its size and edge now, what it holds in a moment (it starts again
    /// for that, unseen, so changes are taken together and never while something of it is open).
    static func follow(_ want: Want) {
        guard isReplaced, let given, !taking else { return }
        guard want != given else { return stopWaiting() }
        if want.looks.tile != given.looks.tile || want.looks.position != given.looks.position {
            quiet(for: 1)
            NativeDock.shared.follow(tile: want.looks.tile, position: want.looks.position)
            Self.given?.looks.tile = want.looks.tile
            Self.given?.looks.position = want.looks.position
            // (It writes its size down itself only later, and hears nothing while it starts again: what its settings say is
            // kept right for `weigh`, and for `NativeDock.settle`.)
            write("tilesize", want.looks.tile)
            write("orientation", want.looks.position)
            synchronize()
            told = nil
            settled(after: 0.5)
            if want == Self.given { return stopWaiting() }
        }
        // (Asked for the same again, as with every look at the windows: it's on its way.)
        if want != waiting { settle(want, after: 1.2) }
    }

    private static func settle(_ want: Want, after seconds: Double) {
        stopWaiting()
        let work = DispatchWorkItem { MainActor.assumeIsolated { settle(want) } }
        pending = work
        waiting = want
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private static func settle(_ want: Want) {
        stopWaiting()
        guard isReplaced else { return }
        // Something of the Dock's is open, the button is down, or the person changed something of it that isn't weighed
        // yet: after that.
        if NativeDock.shared.working || PetalApp.shared.docks.usingNative || MissionControlWatch.shared.open || NSEvent.pressedMouseButtons != 0 || weighing != nil {
            return settle(want, after: 1)
        }
        quiet(for: 3)
        let restart = give(want)
        synchronize()
        if restart { restartDock() }
    }

    /// The Dock is up with what it was given: windows are told where Petal's dock is (a Dock starting takes that back).
    private static func settled(after seconds: Double = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            MainActor.assumeIsolated { if isReplaced { PetalApp.shared.docks.reserveRoom() } }
        }
    }

    // MARK: The person's changes to it

    private static var watcher: SettingWatch?
    private static var quietUntil = Date.distantPast
    private static var weighing: DispatchWorkItem?

    private static func quiet(for seconds: Double) { quietUntil = max(quietUntil, Date().addingTimeInterval(seconds)) }

    /// Follows the Dock's settings while Petal has it: Desktop & Dock in System Settings, ⌥⌘D, and the Dock's own menus
    /// ("Keep in Dock", a folder's "Sort by") all change them, and mean the dock on the screen.
    private static func watch(_ on: Bool) {
        if !on { watcher = nil } else if watcher == nil {
            watcher = SettingWatch("com.apple.dock", keys + mirrored) { changed() }
        }
    }

    /// A setting of the Dock's changed. Petal's own changes come back here too: they're let settle first.
    private static func changed() {
        guard isReplaced, given != nil, watcher != nil else { return }
        // Auto-hide turned off brings the Dock out at once: seen to without waiting.
        if (read("autohide") as? NSNumber)?.boolValue != true { hiddenAgain() }
        guard weighing == nil else { return }
        let work = DispatchWorkItem { MainActor.assumeIsolated { weighing = nil; weigh() } }
        weighing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.12, quietUntil.timeIntervalSinceNow), execute: work)
    }

    private static func hiddenAgain() {
        quiet(for: 0.5)
        write("autohide", true)
        synchronize()
        NativeDock.shared.settle(hide: true)
        let config = PetalApp.shared.config
        let settings = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences"
        let wanted = DockMirror.autoHide(now: config.autoHide, fromSettings: settings)
        if wanted != config.autoHide { config.setDock("autoHide", wanted) }
    }

    /// The Dock says this is its size now. The slider in System Settings changes it live, long before its settings say so.
    static func sized(_ tile: Double) {
        guard isReplaced, let given, DockMirror.resized(tile, given: given.looks.tile) else { return }
        told = tile
        sizedLast = Date()
        NativeDock.shared.settle()
        changed()
    }
    private static var told: Double?, taking = false
    private static var sizedLast = Date.distantPast

    /// The Dock came out: for its size, edge or hiding being changed (it shows that, and stays), rather than for Mission
    /// Control? Then it goes back out of sight.
    static func cameOutToShow(_ tile: Double?) -> Bool {
        guard isReplaced, let given else { return false }
        if let tile { sized(tile) }
        synchronize()
        let changed = (read("autohide") as? NSNumber)?.boolValue != true || read("orientation") as? String ?? "bottom" != given.looks.position
        guard changed || Date().timeIntervalSince(sizedLast) < 2 else { return false }
        NativeDock.shared.settle()
        return true
    }

    /// What the Dock has now against what Petal gave it: what differs is the person's, and becomes Petal's.
    private static func weigh() {
        guard isReplaced, let given else { return }
        if Date() < quietUntil { return changed() }
        if hide() { undone = true }   // (the Dock itself reads them only as it starts: see `started`)
        // (Each setting taken draws Petal's dock again, before `given` says so: nothing is told back to the Dock till then.)
        taking = true
        let config = PetalApp.shared.config
        func number(_ key: String) -> Double? { (read(key) as? NSNumber)?.doubleValue }
        func flag(_ key: String, _ fallback: Bool) -> Bool { (read(key) as? NSNumber)?.boolValue ?? fallback }
        var now = given
        let tile = told ?? number("tilesize") ?? given.looks.tile
        told = nil
        if DockMirror.resized(tile, given: given.looks.tile) {
            now.looks.tile = tile
            write("tilesize", tile)
            config.set("iconSize", tile.rounded())
        }
        let side = read("orientation") as? String ?? "bottom"
        if side != given.looks.position, ["left", "right", "bottom"].contains(side) {
            now.looks.position = side
            config.setDock("position", side)
            NativeDock.shared.settle()
        }
        let magnifies = flag("magnification", false), large = number("largesize") ?? given.looks.large
        if magnifies != given.looks.magnifies { now.looks.magnifies = magnifies; config.set("magnification", magnifies) }
        if abs(large - given.looks.large) >= 1 {
            now.looks.large = large
            config.set("magnificationAmount", DockMirror.amount(large: large, tile: PetalApp.shared.docks.mainPanel.map { Double($0.dock.icon) } ?? now.looks.tile))
        }
        let intoIcon = flag("minimize-to-application", false)
        if intoIcon != given.looks.intoIcon { now.looks.intoIcon = intoIcon; config.set("minimized", !intoIcon) }
        let recents = flag("show-recents", true)
        if recents != given.looks.recents { now.looks.recents = recents; config.set("recentApps", recents) }
        let bounces = flag("launchanim", true)
        if bounces != given.looks.bounces { now.looks.bounces = bounces; config.set("launchBounce", bounces) }
        let dots = flag("show-process-indicators", true)
        if dots != given.looks.dots { now.looks.dots = dots; config.set("dots", dots) }
        let effect = read("mineffect") as? String ?? "genie"
        if effect != given.looks.effect { now.looks.effect = effect; config.set("minimizeEffect", effect) }

        // Its apps and folders. (Compared by what each is: the Dock writes its own notes into its tiles.)
        let before = given.apps.filter { $0.path != nil }.map(\.id)
        let paths = Dictionary(given.apps.compactMap { app in app.path.map { ($0, app.id) } }, uniquingKeysWith: { a, _ in a })
        let after = (read("persistent-apps") as? [DockMirror.Tile] ?? []).compactMap { tile in
            DockMirror.path(tile).flatMap { paths[$0] } ?? DockMirror.app(tile)
        }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        if after != before {
            let mine = DockMirror.adopt(config.apps, before: before, after: after)
            now.apps = after.map { id in
                given.apps.first { $0.id == id } ?? DockMirror.App(id: id, path: Apps.url(id)?.path, name: Apps.name(id))
            }
            if mine != config.apps { config.setApps(mine) }
        }
        let kept = DockMirror.others(read("persistent-others") as? [DockMirror.Tile] ?? [])
        let views = Dictionary(kept.compactMap { item in item.view.map { (short(item.path), $0) } }, uniquingKeysWith: { a, _ in a })
        let had = given.others.map { short($0.path) }, have = kept.map { short($0.path) }
        if have != had {
            // (Against all it keeps: one on a disk that isn't there now stays, though this Dock was never given it.)
            let all = PetalApp.shared.docks.keeps.map { short(Stacks.url($0).path) }
            let mine = DockMirror.adopt(all, before: had, after: have)
            config.set("stackFolders", mine)
            now.others = kept.map { DockMirror.Other(path: $0.path, name: (($0.path) as NSString).lastPathComponent, folder: $0.view != nil, view: $0.view) }
        }
        if views != config.folderViews.filter({ views[$0.key] != nil }) { config.setFolderViews(views) }
        for index in now.others.indices { if let view = views[short(now.others[index].path)] { now.others[index].view = view } }
        Self.given = now
        taking = false
        synchronize()
        PetalApp.shared.docks.refresh(quick: true)
    }

    // MARK: Giving it back

    /// Whether macOS's Dock still has Petal's hiding on it (a wait only Petal sets), saved settings or not.
    static var isLeftHidden: Bool { SystemDockRules.isHidden(delay: (read("autohide-delay") as? NSNumber)?.doubleValue) }

    /// The Dock started again, not by Petal: windows are told where the dock is, and hiding undone meanwhile (a tweak of
    /// its settings, and `killall Dock`) is put back, at most now and then, should something keep undoing it.
    static func started() {
        guard isReplaced, given != nil, Date() >= quietUntil else { return }
        if hide() || undone, Date().timeIntervalSince(hiddenLast) > 30 {
            hiddenLast = Date()
            synchronize()
            restartDock()
        } else { settled(after: 0.5) }
    }
    private static var hiddenLast = Date.distantPast, undone = false

    /// Gives macOS's Dock back as the person had it, from the saved settings. With `leftover`, a Dock still hidden
    /// by Petal with nothing saved (or saved settings that were Petal's own) is shown too: for choosing macOS's Dock,
    /// `petal restore-dock` and `doctor --fix`, where Petal isn't the dock. Returns whether anything changed.
    @discardableResult
    static func restore(leftover: Bool = false) -> Bool {
        watch(false)
        stopWaiting()
        // (Hidden by this Petal, it's shown whatever became of the saved files.)
        let leftover = leftover || given != nil
        given = nil
        NativeDock.shared.stop()
        try? FileManager.default.removeItem(at: kept)
        guard isReplaced else {
            guard leftover, let clear = SystemDockRules.leftover(delay: (read("autohide-delay") as? NSNumber)?.doubleValue) else { return false }
            put(clear)
            synchronize()
            restartDock()
            return true
        }
        put(SystemDockRules.own(Config.readObject(backup)))
        if let tiles = NSDictionary(contentsOf: tilesBackup) as? [String: Any] {
            for key in mirrored { write(key, tiles[key]) }
        }
        synchronize()
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.removeItem(at: tilesBackup)
        restartDock()
        return true
    }

    /// Logging out, restarting or shutting down, with Petal opening at login: the Dock is left hidden and its settings
    /// saved, so it isn't there first at the next login (`kept`).
    static func keepThroughLogin() {
        watch(false)
        stopWaiting()
        guard isReplaced else { return }
        try? Data("\(Int(Date().timeIntervalSince1970))\n".utf8).write(to: kept, options: .atomic)
    }

    private static func put(_ saved: [String: Any]) {
        for key in keys { if let value = saved[key] { write(key, value) } }   // never saved: never changed
    }

    private static func restartDock() {
        quiet(for: 3)
        undone = false
        NativeDock.shared.work(for: 1.5)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/killall")
        process.arguments = ["Dock"]
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return }
        process.waitUntilExit()
        if PetalApp.started { settled(after: 1.4) }
    }
}
