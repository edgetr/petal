import AppKit

/// Whether Mission Control (or App Exposé) is open, for everything that steps aside for it: Petal's dock and Petal
/// Notes. Owned by neither. Two ways of knowing, while anyone needs it (`need`):
/// - **While Petal's dock is shown** it keeps macOS's Dock hidden, so macOS's Dock on the screen is Mission Control
///   bringing it out: whether it's really showing is watched (`DockProbe`, off the main thread: its window on the
///   screen and its bar sitting on a screen), and that alone says open and closed. macOS 27 no longer sends the Dock's `AXExpose…` notifications, so this is what works
///   there.
/// - **With macOS's Dock chosen** its window is always on the screen and says nothing: the windows' events (the
///   Dock's `AXExpose…`, on a macOS that sends them) say open and closed, with a check while it's open that the Dock
///   still has a window up, ending it should the closing never be said.
@MainActor
final class MissionControlWatch {
    static let shared = MissionControlWatch()

    private(set) var open = false
    private var users = NoteShelf.TrackerUsers()
    private var subscribers: [String: @MainActor (Bool) -> Void] = [:]
    private var check: Timer?
    /// When it was last said open: the safety net never keeps it open longer than a minute past that.
    private var lastOpened = Date.distantPast
    nonisolated private static let queue = DispatchQueue(label: "petal.missioncontrol", qos: .utility)
    /// Watching macOS's Dock's window (while Petal's dock is shown): what it last said, and its timer on `queue`.
    private var poll: DispatchSourceTimer?
    private var polling: Bool { poll != nil }

    /// `who` is told every change (and, subscribing while it's open, at once).
    func subscribe(_ who: String, _ handler: @escaping @MainActor (Bool) -> Void) {
        subscribers[who] = handler
        if open { handler(true) }
    }

    /// `who` needs it (the dock while it's shown, the notes while they're on) or no longer does: it listens while
    /// anyone does, and stops (Mission Control taken as closed) when nobody does.
    func need(_ who: String, _ on: Bool) {
        let wasListening = users.listening
        users.need(who, on)
        // Petal's dock shown (it hides macOS's Dock then): macOS's Dock coming out is watched.
        watchDock(users.users.contains("dock"))
        guard users.listening != wasListening else { return }
        if users.listening {
            WindowEvents.shared.listen("missioncontrol") { [weak self] event in
                switch event.kind {
                case .missionControl:
                    self?.lastOpened = Date()
                    self?.set(true)
                case .missionControlEnded: self?.set(false)
                default: break
                }
            }
        } else {
            WindowEvents.shared.stopListening("missioncontrol")
            set(false)
        }
    }

    private func set(_ on: Bool) {
        guard on != open else { return }
        open = on
        check?.invalidate()
        check = nil
        // The safety net is for the events' way of knowing; the Dock's window, while it's watched, says closed itself.
        if on, !polling {
            check = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    // Petal keeps macOS's Dock hidden while its own dock shows: then the bar coming out is Mission Control.
                    let barHidden = PetalApp.shared.docks?.shown ?? false
                    let since = self.lastOpened
                    Self.queue.async {
                        let windows = Self.dockWindows()
                        let open = NoteShelf.missionControlOpen(dockWindows: windows, barHiddenByPetal: barHidden, lastOpened: since, now: Date())
                        DispatchQueue.main.async { MainActor.assumeIsolated { if !open { self.set(false) } } }
                    }
                }
            }
            check?.tolerance = 0.3
        }
        for handler in subscribers.values { handler(on) }
    }

    /// Starts or stops watching macOS's Dock's window. Its on-screen state is read on `queue` (the window server's,
    /// never the main thread), and only a change is told to the main thread.
    private func watchDock(_ on: Bool) {
        guard on != polling, !(on && Headless.on) else { return }
        if !on {
            poll?.cancel()
            poll = nil
            // Nothing says closed for it any more: taken as closed (the events open it again if it's still up).
            set(false)
            return
        }
        let probe = DockProbe(), settings = SettingsInFront.shared
        settings.watch()
        let timer = DispatchSource.makeTimerSource(queue: Self.queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(100), leeway: .milliseconds(30))
        var size: Double?
        timer.setEventHandler { [weak self] in
            if settings.on, let now = NativeDock.tile, now != size {
                size = now
                DispatchQueue.main.async { MainActor.assumeIsolated { SystemDock.sized(now) } }
            }
            // Petal itself has it out, for a menu or a folder of its own (NativeDock).
            guard !NativeDock.shared.working else { return }
            let out = probe.changed()
            if probe.again() { DispatchQueue.main.async { MainActor.assumeIsolated { SystemDock.started() } } }
            guard let out else { return }
            let tile = out ? NativeDock.tile : nil
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.poll === timer else { return }
                    // Out for something else, and on its way back: looked at afresh after that.
                    if out, NativeDock.shared.working || SystemDock.cameOutToShow(tile) { return Self.queue.async { probe.forget() } }
                    self.dockCame(out: out)
                }
            }
        }
        poll = timer
        check?.invalidate()
        check = nil
        timer.resume()
    }

    /// macOS's Dock came onto the screen, or left it, while Petal keeps it hidden.
    private func dockCame(out: Bool) {
        let fullScreen = PetalApp.shared.docks?.inFullScreen ?? false
        guard let open = NoteShelf.missionControl(dockOut: out, fullScreen: fullScreen, open: self.open) else { return }
        if open { lastOpened = Date() }
        set(open)
    }

    /// macOS's Dock's windows (their names, and whether they're on the screen): its bar is "Dock"; Mission Control's
    /// own are the others. Asks the window server: off the main thread.
    nonisolated private static func dockWindows() -> [(name: String, onScreen: Bool)] {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first,
              let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return windows.filter { $0[kCGWindowOwnerPID as String] as? pid_t == dock.processIdentifier }
            .map { ($0[kCGWindowName as String] as? String ?? "", true) }
    }
}

/// Whether System Settings is the app in front, where the Dock's own size can be changed. Read from any thread.
private final class SettingsInFront: @unchecked Sendable {
    static let shared = SettingsInFront()
    private let lock = NSLock()
    private var front = false
    private var token: NSObjectProtocol?
    var on: Bool { lock.withLock { front } }

    @MainActor func watch() {
        guard token == nil else { return }
        let look = { @Sendable (app: NSRunningApplication?) in self.lock.withLock { self.front = app?.bundleIdentifier == "com.apple.systempreferences" } }
        look(NSWorkspace.shared.frontmostApplication)
        token = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil) { note in
            look(note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
        }
    }
}

/// Whether macOS's Dock is really showing, watched for a change: only ever used on MissionControlWatch's queue.
/// Two reads, the cheap one first. The Dock's one window is found once in the whole window list (a couple of
/// milliseconds) and then asked about by its id alone (under a tenth of one): off the screen, the Dock isn't showing.
/// On the screen isn't enough to say it is: a Dock that just started (Petal restarts it when it hides it) keeps its
/// window on the screen with nothing in it. So then the Dock's own bar is asked where it is through Accessibility (a
/// couple of milliseconds): it's showing only when the bar has a size and sits on a screen. Without Accessibility
/// nothing can be told, and it's taken as not showing: two docks in Mission Control, never none on the desktop.
private final class DockProbe: @unchecked Sendable {
    private var pid: pid_t = 0
    private var ids: [CGWindowID] = []
    private var found = Date.distantPast
    private var last = false
    /// When the Dock's window was last seen coming onto the screen, and when its bar was last asked about.
    private var cameOn = Date.distantPast
    private var asked = Date.distantPast
    private var windowOn = false

    /// The Dock coming out wasn't what it's watched for: still out next time, it's news again.
    func forget() { last = false }

    /// Whether it's another Dock than last time: it started again.
    func again() -> Bool {
        defer { was = pid }
        return was != 0 && pid != was
    }
    private var was: pid_t = 0

    /// Whether the Dock is showing, when that changed since it was last asked; nil when it didn't.
    func changed() -> Bool? {
        let now = showing()
        guard now != last else { return nil }
        last = now
        return now
    }

    private func showing() -> Bool {
        let on = windowOnScreen()
        let now = Date()
        if on != windowOn {
            windowOn = on
            if on { cameOn = now }
        }
        guard on else { return false }
        // The bar is asked at once for the first moments its window is up (Mission Control opening), a few times a
        // second while it shows (so its going is seen), and once a second while its window is up with nothing in it.
        let every: TimeInterval = now.timeIntervalSince(cameOn) < 0.8 ? 0 : (last ? 0.3 : 1)
        guard now.timeIntervalSince(asked) >= every else { return last }
        asked = now
        return barShowing()
    }

    private func windowOnScreen() -> Bool {
        if ids.isEmpty { find() }
        guard !ids.isEmpty else { return false }
        // The window server takes the ids as a plain C array of numbers (a bridged Swift array describes nothing).
        var values: [UnsafeRawPointer?] = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard let wanted = CFArrayCreate(kCFAllocatorDefault, &values, values.count, nil) else { return false }
        let described = CGWindowListCreateDescriptionFromArray(wanted) as? [[String: Any]] ?? []
        // A window gone (the Dock restarted): found again next time, at most once a second.
        if described.count < ids.count { ids = [] }
        return described.contains { $0[kCGWindowOwnerPID as String] as? pid_t == pid && ($0[kCGWindowIsOnscreen as String] as? Bool ?? false) }
    }

    /// The Dock's bar (its list of icons), where Accessibility says it is, against the screens.
    private func barShowing() -> Bool {
        guard AXIsProcessTrusted(), pid != 0 else { return false }
        let dock = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(dock, 0.2)
        guard let children: [AXUIElement] = Windows.value(dock, kAXChildrenAttribute),
              let bar = children.first(where: { (Windows.value($0, kAXRoleAttribute) as String?) == (kAXListRole as String) }),
              let position: AXValue = Windows.value(bar, kAXPositionAttribute), let size: AXValue = Windows.value(bar, kAXSizeAttribute) else { return false }
        var origin = CGPoint.zero, extent = CGSize.zero
        AXValueGetValue(position, .cgPoint, &origin)
        AXValueGetValue(size, .cgSize, &extent)
        // The person's screens only: a run's hidden display is never where the Dock shows.
        return NoteShelf.dockBarShowing(CGRect(origin: origin, size: extent), screens: Screens.displays.map { CGDisplayBounds($0) })
    }

    private func find() {
        guard Date().timeIntervalSince(found) > 1 else { return }
        found = Date()
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first,
              let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] else { return }
        pid = dock.processIdentifier
        ids = windows.filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid }.compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
    }
}
