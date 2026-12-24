import AppKit
import ApplicationServices

/// macOS's own Dock, which keeps running hidden behind Petal's with the same things in the same places
/// (SystemDock.swift, DockMirror.swift, DockMetrics.swift). Petal has it do what only it can: an app's real menu (the
/// app's own commands, Options, its windows, Force Quit), a folder's real fan, grid or list, and every window of an app
/// (App Exposé). It answers through Accessibility: without that permission none of this is asked, and Petal's own menu
/// and stack open instead.
///
/// **How a menu opens where Petal's icon is:** a hidden Dock sits below the screen, and its menu would open down there.
/// Given the keyboard (its list's `AXFocused`), it comes out at once (its hiding takes no time: SystemDock sets that),
/// where Petal's panel is, icon over icon, and its icon is asked to show its menu. That takes 35 to 70 ms. It stays out
/// until the menu closes, out of sight behind a picture of what was there (DockCover.swift).
///
/// Everything here waits on another process, so it all runs on `queue`, never on the main thread.
final class NativeDock: @unchecked Sendable {
    static let shared = NativeDock()

    let queue = DispatchQueue(label: "petal.nativedock", qos: .userInteractive)

    enum Kind: String {
        case app = "AXApplicationDockItem", folder = "AXFolderDockItem", file = "AXDocumentDockItem", handoff = "AXHandoffDockItem"
        case window = "AXMinimizedWindowDockItem", divider = "AXSeparatorDockItem", space = "AXSpacerDockItem", trash = "AXTrashDockItem"
        case other
    }

    /// One thing in macOS's Dock, as it says itself.
    struct Item: @unchecked Sendable {
        let element: AXUIElement
        let kind: Kind
        let title: String
        let path: String?
        let running: Bool
        /// Its slot, top-left origin. Across the edge it's where the Dock is now (off the screen while hidden).
        let frame: CGRect
        /// How far an app is with being installed or updated, 0 to 1.
        let progress: Double?
        /// Screen Time won't let the app open now.
        let limited: Bool
        /// Its badge ("1"), if it has one.
        let badge: String?
    }

    /// Which of Petal's icons is meant.
    enum Key: Equatable, Sendable {
        case app(path: String), folder(path: String), file(path: String), window(title: String), handoff, trash
    }

    // MARK: The Dock's elements

    private var pid: pid_t = 0
    private var list: AXUIElement?

    static func value<T>(_ element: AXUIElement, _ name: String) -> T? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result as? T
    }

    /// The Dock's list of icons, found again after it restarts. On `queue`.
    private func dockList() -> AXUIElement? {
        guard AXIsProcessTrusted(), let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else { return nil }
        if dock.processIdentifier == pid, let list, (Self.value(list, kAXRoleAttribute) as String?) != nil { return list }
        let app = AXUIElementCreateApplication(dock.processIdentifier)
        AXUIElementSetMessagingTimeout(app, 0.5)
        guard let children: [AXUIElement] = Self.value(app, kAXChildrenAttribute),
              let found = children.first(where: { (Self.value($0, kAXRoleAttribute) as String?) == kAXListRole as String }) else { return nil }
        pid = dock.processIdentifier
        list = found
        return found
    }

    private static let wanted = [kAXSubroleAttribute, kAXTitleAttribute, kAXURLAttribute, "AXIsApplicationRunning", kAXPositionAttribute,
                                 kAXSizeAttribute, "AXProgressValue", "AXScreenTimeStatus", "AXStatusLabel"] as CFArray

    /// Everything in the Dock, in its order; nil when it can't be read. One question to the Dock for each icon. On `queue`.
    func items() -> [Item]? {
        guard let list = dockList(), let children: [AXUIElement] = Self.value(list, kAXChildrenAttribute) else { return nil }
        return children.compactMap { element in
            var values: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, Self.wanted, [], &values) == .success,
                  let found = values as? [Any], found.count == 9 else { return nil }
            var origin = CGPoint.zero, size = CGSize.zero
            func ax(_ index: Int) -> AXValue? {
                let value = found[index] as CFTypeRef
                return CFGetTypeID(value) == AXValueGetTypeID() ? (value as! AXValue) : nil
            }
            if let value = ax(4) { AXValueGetValue(value, .cgPoint, &origin) }
            if let value = ax(5) { AXValueGetValue(value, .cgSize, &size) }
            let path = (found[2] as? URL).map { $0.path(percentEncoded: false) }.map { $0.count > 1 && $0.hasSuffix("/") ? String($0.dropLast()) : $0 }
            // (An attribute an item doesn't have comes back as an error value, never as a number.)
            return Item(element: element, kind: (found[0] as? String).flatMap(Kind.init(rawValue:)) ?? .other, title: found[1] as? String ?? "",
                        path: path, running: found[3] as? Bool ?? false, frame: CGRect(origin: origin, size: size),
                        progress: (found[6] as? NSNumber)?.doubleValue, limited: ((found[7] as? NSNumber)?.intValue ?? 0) != 0,
                        badge: (found[8] as? String).flatMap { $0.isEmpty ? nil : $0 })
        }
    }

    /// Where an app is, as the Dock says it and as Launch Services does. (Safari's is on a disk of its own, shown in
    /// /Applications: its name is what's the same.)
    private static func same(_ path: String?, _ other: String) -> Bool {
        guard let path else { return false }
        return path == other || (path.hasPrefix("/System/") || other.hasPrefix("/System/")) && (path as NSString).lastPathComponent == (other as NSString).lastPathComponent
    }

    private func find(_ key: Key, near frame: CGRect?, vertical: Bool) -> Item? {
        guard let items = items() else { return nil }
        let matches = items.filter { item in
            switch key {
            case .app(let path): (item.kind == .app || item.kind == .file) && Self.same(item.path, path)
            case .folder(let path): item.kind == .folder && item.path == path
            case .file(let path): item.kind == .file && item.path == path
            case .window(let title): item.kind == .window && item.title == title
            case .handoff: item.kind == .handoff
            case .trash: item.kind == .trash
            }
        }
        guard let frame else { return matches.first }
        // The one Petal's icon is over. Further than a few points off (the dock on another screen, a run's browser of its
        // own in macOS's Dock only), its menu would point at the wrong icon: Petal's own opens instead.
        return matches.first { item in
            vertical ? abs(item.frame.midY - frame.midY) <= 8 : abs(item.frame.midX - frame.midX) <= 8
        }
    }

    // MARK: Bringing it out

    /// Petal has the Dock out itself: not Mission Control, nor the person's ⌃F3 (MissionControlWatch).
    var working: Bool { lock.withLock { until > ProcessInfo.processInfo.systemUptime } }
    private let lock = NSLock()
    private var until: Double = 0
    func work(for seconds: Double) { lock.withLock { until = max(until, ProcessInfo.processInfo.systemUptime + seconds) } }
    private func doneWorking(after seconds: Double = 0.3) { lock.withLock { until = ProcessInfo.processInfo.systemUptime + seconds } }

    private func focus(_ on: Bool) {
        guard let list else { return }
        AXUIElementSetAttributeValue(list, kAXFocusedAttribute as CFString, on ? kCFBooleanTrue : kCFBooleanFalse)
    }

    /// Out of sight, on its edge of the screen, and kept so for a moment. Moved to another edge, the Dock now and then
    /// stays standing there until it's told to hide once more, or stays hidden at its old edge until it's told the new
    /// one once more. (Not while it has the keyboard: a folder of its own is open, or the person's ⌃F3.)
    func settle(hide: Bool = false) {
        work(for: 1)
        queue.async {
            if hide { Symbols.setAutoHide?(true) }
            let already = ProcessInfo.processInfo.systemUptime < self.settling
            self.settling = ProcessInfo.processInfo.systemUptime + 3
            if !already { self.seeToIt() }
        }
    }

    private var settling = 0.0

    /// macOS's Dock is about to be the person's own again: nothing more is asked of it.
    func stop() { queue.sync { settling = 0 } }

    private func seeToIt() {
        guard ProcessInfo.processInfo.systemUptime < settling, SystemDock.isReplaced else { return }
        work(for: 0.6)
        if let list = dockList(), (Self.value(list, kAXFocusedAttribute) as Bool?) != true, let bar = Self.frame(list) {
            // (Its own setting says which edge it was told last, by Petal or by the person.)
            SystemDock.synchronize()
            let edge = SystemDock.read("orientation") as? String ?? "bottom"
            let area = Screens.displays.map { CGDisplayBounds($0) }.reduce(CGRect.null) { $0.union($1) }
            if Self.edge(of: bar, in: area) != edge { Self.setSide(edge) }
            else if NoteShelf.dockBarShowing(bar, screens: Screens.displays.map { CGDisplayBounds($0) }) { Symbols.setAutoHide?(true) }
        } else if !AXIsProcessTrusted() {
            Symbols.setAutoHide?(true)   // where it is can't be seen: told all the same
        }
        queue.asyncAfter(deadline: .now() + 0.2) { self.seeToIt() }
    }

    private static func edge(of bar: CGRect, in area: CGRect) -> String {
        bar.width > bar.height ? "bottom" : bar.midX < area.midX ? "left" : "right"
    }

    private static func setSide(_ edge: String) { Symbols.setSide?(edge == "left" ? 3 : edge == "right" ? 4 : 2, 2) }

    private static func frame(_ element: AXUIElement) -> CGRect? {
        guard let position: AXValue = value(element, kAXPositionAttribute), let size: AXValue = value(element, kAXSizeAttribute) else { return nil }
        var frame = CGRect.zero
        AXValueGetValue(position, .cgPoint, &frame.origin)
        AXValueGetValue(size, .cgSize, &frame.size)
        return frame
    }

    private func wait(_ seconds: Double, _ done: () -> Bool) -> Bool {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while ProcessInfo.processInfo.systemUptime < end {
            if done() { return true }
            usleep(2_000)
        }
        return done()
    }

    // MARK: Menus

    private static func menu(of element: AXUIElement) -> AXUIElement? {
        (value(element, kAXChildrenAttribute) as [AXUIElement]?)?.first { (value($0, kAXRoleAttribute) as String?) == kAXMenuRole as String }
    }

    /// Opens the real menu of the icon at `frame` (top-left origin). `opened` says on the main thread whether it did;
    /// `closed` comes once it's gone (only after it opened), and `away` once the Dock is out of sight again, whether or
    /// not it opened. The Dock stays out for as long as its menu is open: DockCover keeps it from being seen.
    func openMenu(_ key: Key, at frame: CGRect, vertical: Bool, opened: @escaping @MainActor (Bool) -> Void, closed: @escaping @MainActor () -> Void,
                  away: @escaping @MainActor () -> Void) {
        let tell = { (what: @escaping @MainActor () -> Void) in DispatchQueue.main.async { MainActor.assumeIsolated { what() } } }
        let no = { tell { opened(false); away() } }
        guard AXIsProcessTrusted() else { return no() }
        work(for: 2)
        queue.async { [self] in
            guard let item = find(key, near: frame, vertical: vertical) else { doneWorking(after: 0); return no() }
            opening += 1
            let turn = opening
            focus(true)
            let asked = AXUIElementPerformAction(item.element, kAXShowMenuAction as CFString)
            let there = (asked == .success || asked == .cannotComplete) && wait(0.4) { Self.menu(of: item.element) != nil }
            focus(false)
            tell { opened(there) }
            // The menu runs in the Dock: it's gone when the Dock no longer has it. Out for its menu, the Dock isn't out for
            // Mission Control (MissionControl.swift).
            func watch() {
                work(for: 1)
                queue.asyncAfter(deadline: .now() + 0.1) { [self] in
                    if Self.menu(of: item.element) != nil { return watch() }
                    tell(closed)
                    hidden(turn, tell: { tell(away) })
                }
            }
            if there { watch() } else { hidden(turn, tell: { tell(away) }) }
        }
    }

    /// Counts the menus asked for: another one opening has the Dock out again.
    private var opening = 0

    /// Says when the Dock is out of sight again, within a second and a half: told to hide if it hasn't by itself in half a second.
    private func hidden(_ turn: Int, since: Double = ProcessInfo.processInfo.systemUptime, told: Bool = false, tell: @escaping () -> Void) {
        guard turn == opening else { return tell() }
        let past = ProcessInfo.processInfo.systemUptime - since
        let showing = list.flatMap(Self.frame).map { NoteShelf.dockBarShowing($0, screens: Screens.displays.map { CGDisplayBounds($0) }) } ?? false
        guard showing, past < 1.5 else {
            doneWorking()
            return tell()
        }
        work(for: 1)
        if past > 0.5, !told { Symbols.setAutoHide?(true) }
        queue.asyncAfter(deadline: .now() + 0.03) { [self] in hidden(turn, since: since, told: told || past > 0.5, tell: tell) }
    }

    /// The button came up over the open menu, having gone down on the icon: what's under the pointer is chosen, as when
    /// the menu had the press from the start. `point` top-left origin.
    func release(at point: CGPoint) {
        queue.async { [self] in
            guard pid != 0 else { return }
            var found: AXUIElement?
            guard AXUIElementCopyElementAtPosition(AXUIElementCreateApplication(pid), Float(point.x), Float(point.y), &found) == .success,
                  let found, (Self.value(found, kAXRoleAttribute) as String?) == kAXMenuItemRole as String else { return }
            AXUIElementPerformAction(found, kAXPressAction as CFString)
        }
    }

    // MARK: Folders

    /// Opens a folder's real fan, grid or list over Petal's icon at `frame`. The Dock stays out while it's open, so
    /// `opened(true)` is when Petal's dock steps aside for it and `closed` when it comes back.
    func openFolder(_ path: String, at frame: CGRect, vertical: Bool, opened: @escaping @MainActor (Bool) -> Void, closed: @escaping @MainActor () -> Void) {
        let say = { (ok: Bool) in DispatchQueue.main.async { MainActor.assumeIsolated { opened(ok) } } }
        guard AXIsProcessTrusted() else { return say(false) }
        work(for: 3)
        queue.async { [self] in
            guard let item = find(.folder(path: path), near: frame, vertical: vertical) else { doneWorking(after: 0); return say(false) }
            func open() -> Bool { (Self.value(item.element, "AXShownStack") as CFTypeRef?) != nil }
            focus(true)
            AXUIElementPerformAction(item.element, kAXPressAction as CFString)
            guard wait(0.6, open) else {
                focus(false)
                doneWorking()
                return say(false)
            }
            say(true)
            func watch() {
                work(for: 1)
                queue.asyncAfter(deadline: .now() + 0.08) { [self] in
                    if open() { return watch() }
                    focus(false)
                    doneWorking()
                    DispatchQueue.main.async { MainActor.assumeIsolated { closed() } }
                }
            }
            watch()
        }
    }

    // MARK: The rest

    /// Every window of an app (App Exposé), as a force click on its icon. `failed`: the Dock wouldn't.
    func showWindows(of path: String, failed: @escaping @MainActor () -> Void = {}) {
        queue.async { [self] in
            guard let item = find(.app(path: path), near: nil, vertical: false),
                  AXUIElementPerformAction(item.element, "AXShowExpose" as CFString) == .success else {
                DispatchQueue.main.async { MainActor.assumeIsolated { failed() } }
                return
            }
        }
    }

    /// Carries on from the other device: only macOS's Dock knows how.
    func pressHandoff() {
        queue.async { [self] in if let item = find(.handoff, near: nil, vertical: false) { AXUIElementPerformAction(item.element, kAXPressAction as CFString) } }
    }

    // MARK: Room for the dock

    /// Tells macOS where Petal's dock is, the way its own Dock does, so apps opened from now on end their windows above
    /// it. (An app already open keeps what the Dock told it when it last started: `DockController.keepWindowsClear`
    /// sees to those.) `rect` top-left origin; nil gives the room back.
    func reserve(_ rect: CGRect?, position: String) {
        guard let set = Symbols.setDockRect, let get = Symbols.dockRect, let id = Symbols.connection?() else { return }
        let side: Int32 = position == "left" ? 3 : position == "right" ? 4 : 2
        queue.async {
            var now = CGRect.zero, reason: Int32 = 0
            _ = get(id, &now, &reason)
            if let rect {
                guard !now.equalTo(rect, within: 1) else { return }
                _ = set(id, rect, 5, side)
            } else if now.width > 0, now.height > 0 {
                _ = set(id, CGRect(x: now.minX, y: now.minY, width: position == "bottom" ? now.width : 0, height: position == "bottom" ? 0 : now.height), 5, side)
            }
        }
    }

    // MARK: Its settings, changed without a restart

    /// The hidden Dock follows what doesn't need it to start again: its size, its edge, magnification.
    func follow(tile: CGFloat, position: String) {
        work(for: 1)
        queue.async {
            // (Each only when it's another: told its size, the Dock comes out to show it.)
            var edge: Int32 = 0, pinned: Int32 = 0
            Symbols.side?(&edge, &pinned)
            if edge != (position == "left" ? 3 : position == "right" ? 4 : 2) { Self.setSide(position) }
            // (It cuts what it's told to whole points: a hair more, or 52 would be 51.)
            if Self.tile.map({ abs($0 - Double(tile)) >= 1 }) ?? true { Symbols.setTileSize?(Float((min(128, max(16, tile)) + 0.01 - 16) / 112)) }
        }
        settle()
    }

    /// The icon size the Dock says it was told (0.02 ms, up to three seconds for a Dock that's stuck: never on the main
    /// thread). Nil when it doesn't say: 72 is what the answer is then, so a real 72 is only taken from its settings.
    static var tile: Double? { Symbols.tileSize.map { Double($0()) * 112 + 16 }.flatMap { abs($0 - 72) < 0.01 ? nil : $0 } }

    /// The Dock's own functions, looked up by name: gone from a later macOS, each does nothing.
    enum Symbols {
        private static let everywhere = UnsafeMutableRawPointer(bitPattern: -2)
        private static func find<T>(_ name: String, as type: T.Type) -> T? { dlsym(everywhere, name).map { unsafeBitCast($0, to: type) } }

        static let connection = find("SLSMainConnectionID", as: (@convention(c) () -> Int32).self)
        static let setDockRect = find("SLSSetDockRectWithOrientation", as: (@convention(c) (Int32, CGRect, Int32, Int32) -> Int32).self)
        static let dockRect = find("SLSGetDockRectWithReason",
                                                       as: (@convention(c) (Int32, UnsafeMutablePointer<CGRect>, UnsafeMutablePointer<Int32>) -> Int32).self)
        static let setTileSize = find("CoreDockSetTileSize", as: (@convention(c) (Float) -> Void).self)
        static let tileSize = find("CoreDockGetTileSize", as: (@convention(c) () -> Float).self)
        static let setSide = find("CoreDockSetOrientationAndPinning", as: (@convention(c) (Int32, Int32) -> Void).self)
        static let side = find("CoreDockGetOrientationAndPinning",
                                                    as: (@convention(c) (UnsafeMutablePointer<Int32>, UnsafeMutablePointer<Int32>) -> Void).self)
        static let setAutoHide = find("CoreDockSetAutoHideEnabled", as: (@convention(c) (Bool) -> Void).self)
    }
}
