import AppKit
import Observation
import SwiftUI

/// An app in the dock.
struct DockItem: Identifiable, Equatable {
    let id: String          // bundle identifier, a website's address, or (an app with no identifier, or one copy of two) its path
    let pinned: Bool        // one of the dock's apps (dock.json), not just running or used lately
    var running: Bool
    var windows: Int        // its normal windows, anywhere
    var here: Bool          // one of them is on this screen's Desktop
    var active: Bool        // the app in front
    /// Kept in the dock, but not on this Mac now: it keeps its place and its picture, as in macOS's Dock (KeptApps).
    var missing = false
}

/// One thing in the dock, from Finder to the Trash: the same things in the same order as macOS's Dock.
struct DockSlot: Identifiable, Equatable {
    enum Kind: Equatable {
        case app(DockItem)
        case divider
        /// A folder kept in the dock (written with ~).
        case folder(String)
        case file(String)
        /// A minimized window.
        case window(AppWindow)
        /// Something to carry on from another device, by its title and app.
        case handoff(title: String, path: String?)
        case trash
    }

    let id: String
    var kind: Kind

    static let recents = DockSlot(id: "divider:recents", kind: .divider)
    static let others = DockSlot(id: "divider:others", kind: .divider)
    static let trash = DockSlot(id: "trash", kind: .trash)
    static func app(_ item: DockItem) -> DockSlot { DockSlot(id: item.id, kind: .app(item)) }
    static func folder(_ path: String) -> DockSlot { DockSlot(id: "stack:" + path, kind: .folder(path)) }
    static func file(_ path: String) -> DockSlot { DockSlot(id: "stack:" + path, kind: .file(path)) }
    static func window(_ window: AppWindow) -> DockSlot { DockSlot(id: "min:" + window.id, kind: .window(window)) }

    var cell: DockLayout.Cell { kind == .divider ? .divider(id) : .tile(id) }
    var item: DockItem? { if case .app(let item) = kind { item } else { nil } }
    /// The folder or file it is, as the dock keeps it.
    var path: String? {
        switch kind {
        case .folder(let path), .file(let path): path
        default: nil
        }
    }
}

/// What one screen's dock shows.
@MainActor @Observable
final class ScreenDock {
    var desktop: Int?
    /// Everything from Finder to the Trash.
    var slots: [DockSlot] = [] {
        didSet { if slots.map(\.cell) != oldValue.map(\.cell) { relayout() } }
    }
    /// Petal's own buttons ahead of Finder, for who has them: the AI button, the note pad, "+", what's playing.
    var own: [String] = [] { didSet { if own != oldValue { relayout() } } }
    /// Where everything is, worked out from the two (DockLayout).
    private(set) var layout = DockLayout()
    /// Whether the last change of the layout is one to see move (something came, went or made room), or the dock is
    /// just laid out anew (another size, edge or screen).
    private(set) var moves = false

    /// The apps, Finder first.
    var items: [DockItem] { slots.compactMap(\.item) }
    var minimized: [AppWindow] { slots.compactMap { if case .window(let window) = $0.kind { window } else { nil } } }
    func slot(_ id: String) -> DockSlot? { slots.first { $0.id == id } }

    /// The icons' size here: the setting's, or smaller when that many wouldn't fit along the screen's edge.
    var icon: CGFloat { layout.metrics.tile }
    /// The size macOS's Dock behind this one is asked for: the setting's where it comes to the same icons by itself
    /// (many of them shrink there as here), else the size they have here (Petal's own buttons take room too).
    @ObservationIgnored private(set) var asked: CGFloat = 48
    /// The size while the person drags the line between two parts of the dock.
    var sizing: CGFloat?

    // MARK: Dragging

    /// What's lifted out of the row and follows the pointer (DockDrag.swift), and the cell kept free where it, or
    /// something dragged in from elsewhere, would land.
    private(set) var lifted: String?
    private(set) var room: Int?

    func drag(lifted: String?, room: Int?) {
        guard lifted != self.lifted || room != self.room else { return }
        self.lifted = lifted
        self.room = room
        relayout()
    }

    var cells: [DockLayout.Cell] {
        var cells = slots.filter { $0.id != lifted }.map(\.cell)
        if let room { cells.insert(.gap, at: min(room, cells.count)) }
        return cells
    }

    var revealed = true
    var openPopup: String?          // the slot whose stack, preview or menu is open
    /// The apps past the dock's own, in the order they last showed.
    @ObservationIgnored var order: [String] = []
    /// The icon whose menu is open: it stays dark, as pressed.
    var menuOver: String?
    /// What's lifted out of the row by the pointer now, if anything.
    var dragging: String? { lifted }

    // MARK: Laying it out

    /// The dock's place on its screen: what the layout is worked out for (DockPanel.place, or a picture of a dock).
    struct Place: Equatable {
        var position = "bottom"
        /// The panel's length along the edge.
        var length: CGFloat = 1512
    }
    @ObservationIgnored var place = Place()

    /// What only macOS's Dock has at its end: the Trash, turned off here.
    private var missing: [DockMetrics.Slot] {
        PetalApp.shared.config.bool("trash") ? [] : slots.contains { $0.id == DockSlot.others.id } ? [.tile] : [.divider, .tile]
    }

    func relayout() {
        let config = PetalApp.shared.config
        let padding = config.number("iconPadding"), margin = config.number("dockMargin")
        let wanted = min(DockMetrics.largest, max(DockMetrics.smallest, sizing ?? config.number("iconSize")))
        // (Fitted to what it holds, not to the room something dragged over it takes for a moment.)
        let tile = DockLayout.tile(wanted, padding: padding, own: own.count, cells: slots.count, missing: missing.count, length: place.length)
        asked = DockLayout.asked(wanted, tile: tile, cells: slots.count + missing.count, length: place.length)
        let metrics = DockMetrics(tile: tile, padding: padding)
        let gap = margin >= 0 ? margin : DockMetrics.gap
        let across = gap + metrics.thickness + Self.inwardRoom(metrics)
        let panel = place.position == "bottom" ? CGSize(width: place.length, height: across.rounded(.up)) : CGSize(width: across.rounded(.up), height: place.length)
        let new = DockLayout(metrics: metrics, position: place.position, panel: panel, gap: gap, own: own, cells: cells, missing: missing)
        guard new != layout else { return }
        let old = layout
        moves = old.position == new.position && old.panel == new.panel && old.metrics == new.metrics && !old.glass.isEmpty && !DockMotion.reduced
        layout = new
        magnifier.take(new)
        let now = ProcessInfo.processInfo.systemUptime
        glassMove = moves ? DockRules.glassMove(from: old.glass, drawn: glassMove?.at(now) ?? old.glass, to: new.glass, now: now, duration: Self.glassAnimation) : nil
        panel_?.laidOut()
        if glassMove != nil { panel_?.followGlass() }
    }

    /// Clear room past the bar, away from the screen's edge, for icons bouncing, lifting and growing.
    static func inwardRoom(_ metrics: DockMetrics) -> CGFloat {
        let bounce = metrics.tile * DockMotion.height + 6
        return Magnifier.enabled ? max(bounce, metrics.tile * Magnifier.amount + bounce) : bounce
    }

    /// How long the glass takes to grow or shrink, and the icons to move (DockView's animations, and the strip's).
    static let glassAnimation = 0.22
    @ObservationIgnored private(set) var glassMove: DockRules.GlassMove?

    /// The glass as it's drawn now: along the same curve as SwiftUI draws it growing or shrinking to its new layout, so
    /// the dock's ends take the click wherever they are.
    var glassNow: CGRect {
        guard let move = glassMove else { return layout.glass }
        let now = ProcessInfo.processInfo.systemUptime
        if move.done(at: now - 0.05) {
            glassMove = nil
            return layout.glass
        }
        // (And where it was a moment ago and will be by the next frame: SwiftUI starts a frame or two late, and the
        // panel is told a frame at a time.)
        return move.at(now - 0.035).union(move.at(now + 1.0 / 120))
    }

    var panel: DockPanel? {
        get { panel_ }
        set { panel_ = newValue }
    }
    @ObservationIgnored private weak var panel_: DockPanel?
    @ObservationIgnored weak var strip: AppStripView?
    let magnifier = Magnifier()

    init() { magnifier.dock = self }

    var vertical: Bool { layout.vertical }
}

/// How the dock's icons move, as macOS's do.
enum DockMotion {
    /// A bounce's height, of the icon's size, and how long one takes.
    static let height: CGFloat = 0.5
    static let cycle = 0.62

    /// Reduce Motion (System Settings, Accessibility): nothing bounces, slides or grows in.
    @MainActor static var reduced: Bool { !Headless.on && NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
}

/// What macOS's own Dock, hidden behind Petal's, says it shows (NativeDock.items): the apps past the dock's own in its
/// order, what's being installed, what Screen Time holds back, and what another device offers to carry on.
struct DockRead: Equatable, Sendable {
    /// The apps that aren't the dock's own: running ones, then those used lately.
    var extras: [String] = []
    var progress: [String: Double] = [:]
    var limited: Set<String> = []
    /// The badges of apps that aren't open (System Settings' "1" for an update); an open one's is read from the app itself.
    var badges: [String: String] = [:]
    /// The minimized windows' titles, in its order.
    var windows: [String] = []
    /// Handoff: what's offered, its app, and how many of the Dock's lines come before it.
    var handoff: Handoff?
    struct Handoff: Equatable, Sendable { var title: String; var path: String?; var lines: Int }

    /// Off the main thread (it looks apps up). `kept`: the dock's own apps.
    init(_ items: [NativeDock.Item], kept: Set<String>) {
        var lines = 0
        for item in items {
            switch item.kind {
            case .divider: lines += 1
            case .window: windows.append(item.title)
            case .handoff: handoff = Handoff(title: item.title, path: item.path, lines: lines)
            case .app:
                guard let path = item.path else { continue }
                let id = AppKey.of(path: path)
                if let done = item.progress, done >= 0, done < 1 { progress[id] = done }
                if item.limited { limited.insert(id) }
                if !item.running, let badge = item.badge { badges[id] = badge }
                if id != DockUpgrade.finder, !kept.contains(id), !extras.contains(id) { extras.append(id) }
            default: break
            }
        }
    }
}

/// One dock per screen, and everything that keeps them current.
@MainActor
final class DockController {
    private(set) var panels: [CGDirectDisplayID: DockPanel] = [:]
    private var timer: Timer?
    private var minimizedCache: [AppWindow] = []
    var shown = false

    var app: PetalApp { PetalApp.shared }
    var config: Config { app.config }

    init() {
        guard !Headless.on else { return }   // a benchmark's docks never follow the screen
        let center = NSWorkspace.shared.notificationCenter
        // Another app in front changes only which icon is active: the last look at the windows does, at once.
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let front = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication).flatMap(AppKey.of)
            MainActor.assumeIsolated {
                guard let self else { return }
                if let front { self.app.signals.attended(front) }
                if front != self.before.last { self.before = Array((self.before + [front].compactMap { $0 }).suffix(4)) }
                self.refresh(quick: true)
            }
        }
        // Another Desktop, or a full-screen app's Space: the dock steps aside (or comes back) at once.
        center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(quick: true) }
        }
        // Apps opening, quitting, hiding, and another Desktop: look at the windows again, off the main thread.
        for name in [NSWorkspace.activeSpaceDidChangeNotification, NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                     NSWorkspace.didUnhideApplicationNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshInBackground() }
            }
        }
        // A disk coming or going: a folder or an app on it is there, or isn't.
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification] {
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.lookAtKept() } }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil,
                                               queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
    }

    func show(_ on: Bool) {
        shown = on
        // Mission Control from the shared watcher (MissionControlWatch), needed while this dock is shown.
        MissionControlWatch.shared.subscribe("dock") { [weak self] open in self?.setMissionControl(open) }
        MissionControlWatch.shared.need("dock", on)
        if on {
            // Windows opening, closing, minimizing and moving, as they happen (with Accessibility).
            WindowEvents.shared.listen("dock") { [weak self] event in self?.handle(event) }
            eventsLive = WindowEvents.shared.live
            readAllMinimized = true   // nothing was heard while hidden
            if !Headless.on { AppSignals.shared.start { [weak self] event in self?.heard(event) } }
            DockPanel.readTiming()
            lookAtKept(wait: true)
            refresh()
            refreshInBackground()   // the minimized windows
            watchOwn()
        } else {
            WindowEvents.shared.stopListening("dock")
            trailing?.cancel()   // a timed look waiting: none while hidden
            trailing = nil
            armedFor = nil
            setMissionControl(false)
            for panel in panels.values { panel.close() }
            panels = [:]
        }
        setPolling()
    }

    // MARK: What apps say (AppSignals)

    /// An app started or is ready, whoever opened it; one asks for the person; one quit.
    private func heard(_ event: AppSignals.Event) {
        guard shown else { return }
        switch event {
        case .starting(let path):
            let id = AppKey.of(path: path)
            guard id != DockUpgrade.finder, !Self.isPetal(id), !RunBrowsers.running(bundle: id), app.launching[id] == nil,
                  !NSRunningApplication.persons(withBundleIdentifier: id).contains(where: \.isFinishedLaunching) else { return }
            app.launching[id] = (Date(), (lastSnapshot ?? WindowList.current()).count[id] ?? 0)
            refresh(quick: true)
            setPolling()
        case .ready(let path):
            guard app.launching.removeValue(forKey: AppKey.of(path: path)) != nil else { return }
            refreshInBackground()
        case .attention(let pid, let wanted):
            guard let running = NSRunningApplication(processIdentifier: pid), !RunApps.isRun(pid), let id = AppKey.of(running) else { return }
            app.signals.attention(id, wanted && !running.isActive)
            // A hidden dock comes out for a moment, so the icon asking is seen.
            if wanted, !running.isActive, config.bool("bounce") { for panel in panels.values { panel.peek() } }
        case .gone(let path):
            let id = AppKey.of(path: path)
            app.launching[id] = nil
            app.signals.attended(id)
            refreshInBackground()
        }
    }

    static func isPetal(_ id: String) -> Bool { id == Bundle.main.bundleIdentifier }

    /// The apps in front lately, the newest last: Option-clicking an icon hides the one before it.
    private(set) var before: [String] = []

    // MARK: Looking at the windows

    /// Looks at the windows off the main thread, then refreshes with what it found. The window server can take a
    /// moment to answer (hundreds of milliseconds while apps launch), and the dock never waits for it.
    func refreshInBackground() { look(.now) }

    private var schedule = LookSchedule()
    private var trailing: DispatchWorkItem?
    private var eventsLive = false
    private var pollInterval: Double = 0
    nonisolated private static var now: Double { ProcessInfo.processInfo.systemUptime }

    /// A window opened, closed, minimized, came back, moved or resized (WindowEvents, with Accessibility).
    private func handle(_ event: WindowEvents.Event) {
        switch event.kind {
        case .created, .closed, .minimized, .unminimized:
            minimizedChanged[event.pid] = Self.now
            look(.window)
        case .moved, .resized:
            look(.movement)
        case .focused:
            // A window minimizing hands focus to another: the next look reads this app's minimized windows too, in
            // case the minimize itself went unheard.
            minimizedChanged[event.pid] = Self.now
        case .quit:
            minimizedByApp[event.pid] = nil
            minimizedChanged[event.pid] = nil
        default:
            break   // apps launching, quitting, hiding, another Desktop: the NSWorkspace observers above
        }
    }

    // MARK: Mission Control

    /// Mission Control (or App Exposé) is open. macOS's Dock always comes out there, whatever its own settings say
    /// (no setting keeps it away, and it's the Dock that draws Mission Control), so Petal's dock steps aside while
    /// it's open: one dock on the screen, not two. Comes back the moment it closes.
    /// As MissionControlWatch says (its events, and its check that macOS's Dock still has a window up).
    private(set) var missionControl = false

    /// Some screen shows a full-screen app's Space: macOS brings its Dock out there at the screen's edge, which
    /// isn't Mission Control (MissionControlWatch).
    var inFullScreen: Bool { panels.values.contains { $0.fullScreen } }

    private func setMissionControl(_ on: Bool) {
        guard on != missionControl else { return }
        missionControl = on
        if on {
            app.popups.closeAll()   // nothing of the dock's left floating over Mission Control
        }
        app.previews.hold(on)
        for panel in panels.values { panel.aside = on || stackOpen || menuOpen }
    }

    private func look(_ cause: LookSchedule.Cause) {
        guard shown else { return }
        if schedule.note(cause, at: Self.now) { startLook() }
        armTrailing()
    }

    /// One timer for the next timed look. While a drag keeps pushing it later, the timer isn't remade for every
    /// step: it fires, finds the look not due yet, and waits again. A sooner one (after the gap) remakes it.
    private func armTrailing() {
        guard let due = schedule.due else { return }
        if trailing != nil, let armed = armedFor, armed <= due + 0.001 { return }
        trailing?.cancel()
        armedFor = due
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.trailing = nil
                self.armedFor = nil
                // Hidden (macOS's Dock chosen): no looks, and no timer again for a look that can't happen. Showing
                // again looks at once.
                guard self.shown else { return }
                if self.schedule.fire(at: Self.now) { self.startLook() }
                self.armTrailing()
            }
        }
        trailing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, due - Self.now), execute: work)
    }
    private var armedFor: Double?

    /// The timer: once a second without Accessibility's events (or while an app is launching, to end its pulse on
    /// time), every 5 s with them, as a safety net. It also notices Accessibility being allowed or taken away.
    private func setPolling() {
        guard shown else {
            timer?.invalidate()
            timer = nil
            pollInterval = 0
            return
        }
        let interval = LookSchedule.interval(events: eventsLive, launching: !app.launching.isEmpty)
        guard interval != pollInterval else { return }
        pollInterval = interval
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = interval / 10
    }

    private func tick() {
        WindowEvents.shared.checkPermission()
        if WindowEvents.shared.live != eventsLive {
            // Accessibility was just allowed (or taken away): read every app's minimized windows again.
            eventsLive = WindowEvents.shared.live
            readAllMinimized = true
            look(.now)
            setPolling()
            return
        }
        // Now and then, every app's minimized windows: a minimize whose event never came is caught.
        polls += 1
        if polls % 6 == 0 { readAllMinimized = true }
        look(.poll)
    }

    private func startLook() {
        // Which apps' minimized windows to read: every app's, or those with a window event lately. Asking each
        // process whether it's a regular app costs milliseconds, so the list of apps is made off the main thread.
        let read = minimizedToRead()
        let kept = Set(config.apps)
        // macOS's Dock is asked only while it holds what Petal's does, and never while something of it is open.
        let replaced = SystemDock.isReplaced, native = replaced && !usingNative && !NativeDock.shared.working
        Self.lookQueue.async { [weak self] in
            let snapshot = WindowList.current()
            let running = Self.runningApps()
            let pids = running.values.map(\.processIdentifier).sorted()   // by launch, so minimized windows keep their order
            var minimized: [pid_t: [AppWindow]] = [:]
            for pid in pids where read.all || read.changed.contains(pid) { minimized[pid] = Windows.windows(of: pid).filter(\.minimized) }
            let said = native ? NativeDock.shared.queue.sync { NativeDock.shared.items() }.map { DockRead($0, kept: kept) } : nil
            // What it said last stands while it's only busy.
            let asks = replaced && AXIsProcessTrusted(), recent = asks ? [] : Self.recentApps()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let alive = Set(pids)
                    for (pid, windows) in minimized { self.minimizedByApp[pid] = windows }
                    self.minimizedByApp = self.minimizedByApp.filter { alive.contains($0.key) }
                    self.minimizedCache = pids.flatMap { self.minimizedByApp[$0] ?? [] }
                    self.lastRunning = running
                    if let said { self.said = said; self.recent = [] } else if !asks { self.said = nil; self.recent = recent }
                    self.refresh(with: snapshot)
                    if self.schedule.finished(at: Self.now) { self.startLook() }
                    self.armTrailing()
                    self.setPolling()
                }
            }
        }
    }

    /// What macOS's Dock last said it shows, and, when it can't be asked (no Accessibility), the apps it lists as used
    /// lately.
    private var said: DockRead?
    private var recent: [String] = []

    nonisolated private static func recentApps() -> [String] {
        DockMirror.apps(SystemDock.read("recent-apps") as? [DockMirror.Tile] ?? [])
    }

    // MARK: Minimized windows

    /// Each app's minimized windows, across Desktops. Read again only for an app whose windows opened,
    /// closed, minimized or came back (and once for every app when the events start), never by scanning every app.
    private var minimizedByApp: [pid_t: [AppWindow]] = [:]
    /// Apps with a window event lately, by when: each look in the second after reads them, so the trailing look
    /// catches a window the app listed late.
    private var minimizedChanged: [pid_t: Double] = [:]
    private var readAllMinimized = true
    private var polls = 0

    private func minimizedToRead() -> (all: Bool, changed: Set<pid_t>) {
        guard eventsLive else {
            minimizedByApp = [:]
            minimizedChanged = [:]
            readAllMinimized = true   // read every app again once the setting or Accessibility is back
            return (false, [])
        }
        let now = Self.now
        let changed = Set(minimizedChanged.keys)   // every app marked is read at least once
        minimizedChanged = minimizedChanged.filter { now - $0.value < LookSchedule.followUp + 1 }
        if readAllMinimized {
            readAllMinimized = false
            return (true, [])
        }
        return (false, changed)
    }

    /// The apps with a place in the dock, by how it knows them. Asking each running process for this costs several
    /// milliseconds, so it's done off the main thread with each look at the windows.
    static let finder = DockUpgrade.finder

    nonisolated static func runningApps() -> [String: NSRunningApplication] {
        var running: [String: NSRunningApplication] = [:]
        // Never a browser Petal started for a run (the same app as the person's, as a second process).
        for app in NSWorkspace.shared.personsApplications where app.activationPolicy == .regular {
            if let id = AppKey.of(app), running[id] == nil { running[id] = app }
        }
        return running
    }
    @ObservationIgnored private var lastRunning: [String: NSRunningApplication]?
    /// The running apps' processes, as of the last look.
    var runningPids: [(id: String, pid: pid_t)] { (lastRunning ?? [:]).map { ($0.key, $0.value.processIdentifier) } }
    nonisolated private static let lookQueue = DispatchQueue(label: "petal.windows", qos: .userInitiated)
    /// The last look at the windows, for refreshes that only change what the dock shows. Windows opening, closing
    /// and moving keep it current through Accessibility's events (without them, it's at most a second old).
    @ObservationIgnored private var lastSnapshot: WindowList?

    /// The window is on the Desktop showing (as of the last look at the windows): it can come forward at once.
    func isOnScreen(_ window: AppWindow) -> Bool {
        !window.minimized && (lastSnapshot?.onScreenFrames(pid: window.pid) ?? []).contains { $0.equalTo(window.frame, within: 4) }
    }

    /// The dock's apps that it shows. Those an older Petal kept without showing them, as they weren't on this Mac
    /// (`DockUpgrade`), stay in dock.json, in their places, until they are; from then on they're like any other.
    private var ownApps: [String] {
        let unseen = config.unseenApps
        guard !unseen.isEmpty else { return config.apps }
        let still = unseen.filter { !Apps.shows($0) }
        if still != unseen { DispatchQueue.main.async { [config] in MainActor.assumeIsolated { config.setDock("unseen", still) } } }
        return config.apps.filter { !still.contains($0) }
    }

    // MARK: Folders and files kept in the dock

    /// What each thing kept by the Trash is on the disk (read off the main thread; absent: not read yet).
    enum Kept: Equatable { case folder, file, missing }
    private(set) var keptKinds: [String: Kept] = [:]
    private var lookingAtKept = false

    /// The folders and files the dock shows by the Trash, in order (written with ~).
    var keptPaths: [String] {
        guard config.bool("stacks") else { return [] }
        return keeps.filter { keptKinds[$0] != nil && keptKinds[$0] != .missing }
    }

    /// `stackFolders`, its default screenshots folder where macOS really saves them.
    var keeps: [String] {
        config.strings("stackFolders").map { $0 == Stacks.screenshots && keptKinds[$0] == .missing ? Stacks.screenshotsFolder : $0 }
            .reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// Looks whether what's kept is still there. `wait`: now (as the dock first shows).
    func lookAtKept(wait: Bool = false) {
        let paths = config.strings("stackFolders") + [Stacks.screenshotsFolder]
        if wait {
            keptKinds = Self.kinds(paths)
            return
        }
        guard !lookingAtKept else { return }
        lookingAtKept = true
        Self.lookQueue.async { [weak self] in
            let kinds = Self.kinds(paths)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.lookingAtKept = false
                    guard kinds != self.keptKinds else { return }
                    self.keptKinds = kinds
                    self.app.signals.watch(self.keptPaths)
                    self.refresh(quick: true)
                }
            }
        }
    }

    nonisolated private static func kinds(_ paths: [String]) -> [String: Kept] {
        Dictionary(paths.map { path in
            var folder: ObjCBool = false
            let url = Stacks.url(path)
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &folder) else { return (path, .missing) }
            return (path, folder.boolValue && !NSWorkspace.shared.isFilePackage(atPath: url.path) ? .folder : .file)
        }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: Keeping the docks current

    /// `quick`: what changed is the dock's apps or a setting, not the windows, so the last look at them does.
    func refresh(quick: Bool = false) {
        refresh(with: quick ? (lastSnapshot ?? WindowList.current()) : Perf.span("refresh: window list") { WindowList.current() })
    }

    func refresh(with snapshot: WindowList) {
        guard shown else { return }
        lastSnapshot = snapshot
        AppKey.keep(config.apps)
        let screens = Screens.all
        let ids = Set(screens.compactMap(\.displayID))
        for (id, panel) in panels where !ids.contains(id) {
            panel.close()
            panels[id] = nil
        }
        let frontmost = NSWorkspace.shared.frontmostApplication.flatMap(AppKey.of)
        // The last list of running apps, less any that quit since (a quit app's dot goes at once).
        let running = Perf.span("refresh: running apps") { (lastRunning ?? Self.runningApps()).filter { !$0.value.isTerminated } }
        var minimizedCount: [String: Int] = [:]
        let byPid = Dictionary(running.map { ($0.value.processIdentifier, $0.key) }, uniquingKeysWith: { a, _ in a })
        for window in minimizedCache { if let id = byPid[window.pid] { minimizedCount[id, default: 0] += 1 } }
        // Shown as pictures; off, windows minimize into their app's icon and only its menu lists them.
        let minimized = config.bool("minimized") ? DockRules.ordered(minimizedCache, by: said?.windows ?? [], title: \.title) : []
        app.previews.stills(minimized)
        var seen: Set<String> = [Self.finder]
        let apps = ownApps.filter { seen.insert($0).inserted }
        KeptApps.keep(config.apps)
        Perf.span("refresh: launching") { app.updateLaunching(snapshot) }
        if config.strings("stackFolders").contains(where: { keptKinds[$0] == nil }) { lookAtKept() }
        // The running apps that aren't the dock's own, by launch; one starting that isn't among them yet, last.
        let starting = app.launching.keys.filter { running[$0] == nil }.sorted()
        let candidates = (running.values.sorted { $0.processIdentifier < $1.processIdentifier }.compactMap(AppKey.of) + starting)
            .reduce(into: [String]()) { list, id in if !seen.contains(id), !list.contains(id) { list.append(id) } }
        let lately = config.bool("recentApps") ? (said?.extras.filter { !candidates.contains($0) } ?? recent.filter { !candidates.contains($0) })
            .filter { !seen.contains($0) && !Self.isPetal($0) && Apps.url($0) != nil } : []
        let kept = keptPaths
        app.signals.dockSaid(progress: said?.progress ?? [:], limited: said?.limited ?? [], badges: said?.badges ?? [:])
        LiveIcons.shared.shows(config.apps + candidates + lately)

        for screen in screens {
            guard let id = screen.displayID else { continue }
            let panel = panels[id] ?? DockPanel()
            panels[id] = panel
            let dock = panel.dock
            let showing = Perf.span("refresh: desktop") { Spaces.showing(on: screen) }
            // A full-screen app's Space keeps the Desktop before it.
            if let desktop = showing.desktop, desktop != dock.desktop { dock.desktop = desktop }
            panel.fullScreen = showing.fullScreen
            panel.aside = missionControl || stackOpen || menuOpen   // a screen joining while Mission Control is open
            let here = Set(snapshot.apps(on: screen))

            func item(_ id: String, pinned: Bool) -> DockItem {
                DockItem(id: id, pinned: pinned, running: running[id] != nil || id == Self.finder, windows: snapshot.count[id] ?? 0,
                         here: here.contains(id), active: id == frontmost, missing: pinned && !Apps.shows(id))
            }
            // The dock's apps in their order; then the running ones that aren't among them, in macOS's Dock's order when
            // it says it, each keeping its place; then those used lately.
            let others = DockRules.others(candidates.map { id in
                DockRules.Running(id: id, windows: snapshot.count[id] ?? 0, here: here.contains(id), minimized: minimizedCount[id] ?? 0,
                                  hidden: running[id]?.isHidden ?? false)
            }, kept: said?.extras ?? dock.order, recent: Array(lately.prefix(said == nil ? 3 : .max)), thisDesktopOnly: config.bool("thisWorkspaceOnly"))
            dock.order = others
            let slots = Self.slots(apps: [item(Self.finder, pinned: true)] + apps.map { item($0, pinned: true) }, extras: others.map { item($0, pinned: false) },
                                   line: config.bool("recentApps"), kept: kept.map { ($0, keptKinds[$0] == .file) }, minimized: minimized,
                                   trash: config.bool("trash"), handoff: said?.handoff)
            if panel.dock.own != own { panel.dock.own = own }
            Perf.span("refresh: set items") { if slots != dock.slots { dock.slots = slots } }
            Perf.span("refresh: place panel") { panel.place(on: screen) }
        }
        Perf.span("refresh: keep windows clear") { keepWindowsClear(snapshot) }
        if SystemDock.isReplaced {
            Perf.span("refresh: mirror") { SystemDock.follow(mirror()) }
            let now = "\(config.position) \(config.autoHide) \(config.keepWindowsClear) \(mainPanel?.dock.icon ?? 0)"
            if now != room { reserveRoom() }
            room = now
        }
    }
    /// What the room macOS keeps for the dock was last worked out from.
    private var room = ""

    /// Everything from Finder to the Trash, as macOS's Dock orders it. `line`: the apps past the dock's own sit behind a
    /// line (macOS's Dock draws one only while it shows recent apps).
    static func slots(apps: [DockItem], extras: [DockItem], line: Bool, kept: [(path: String, file: Bool)], minimized: [AppWindow], trash: Bool,
                      handoff: DockRead.Handoff? = nil) -> [DockSlot] {
        var slots = apps.map(DockSlot.app)
        if !extras.isEmpty { slots += (line ? [.recents] : []) + extras.map(DockSlot.app) }
        let tail = kept.map { $0.file ? DockSlot.file($0.path) : .folder($0.path) } + minimized.map(DockSlot.window) + (trash ? [.trash] : [])
        if !tail.isEmpty { slots += [.others] + tail }
        if let handoff {
            let lines = slots.indices.filter { slots[$0].kind == .divider }
            let at = handoff.lines < lines.count ? lines[handoff.lines] : handoff.lines == 0 ? slots.count : (lines.last.map { $0 + 1 } ?? slots.count)
            slots.insert(DockSlot(id: "handoff", kind: .handoff(title: handoff.title, path: handoff.path)), at: at)
        }
        return slots
    }

    /// Petal's own buttons ahead of Finder, for who has them on. Petal AI's shows for everyone while it's at work or waits
    /// for the person, as an app that's open does: its preview says what it's doing.
    var own: [String] {
        var own: [String] = []
        if !app.providers.isEmpty, config.bool("aiButton") || app.claude.looseWorking || app.claude.needsYou || !app.previews.noteItems.isEmpty { own.append("claude") }
        if config.bool("notes"), config.bool("notesPad") { own.append(DockView.padSlot) }
        if config.bool("addButton") { own.append("add") }
        if config.bool("nowPlaying"), app.signals.nowPlaying != nil { own.append("media") }
        return own
    }

    /// They come and go by themselves too (Petal AI starting or finishing, a song): the dock follows.
    private func watchOwn() {
        guard shown, !watchingOwn, !Headless.on else { return }
        watchingOwn = true
        withObservationTracking { _ = own } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.watchingOwn = false
                    guard self.shown else { return }
                    if self.panels.values.contains(where: { $0.dock.own != self.own }) { self.refresh(quick: true) }
                    self.watchOwn()
                }
            }
        }
    }

    private var watchingOwn = false

    // MARK: macOS's Dock, behind this one

    /// Something of macOS's Dock's is open over Petal's (an icon's menu, a folder's fan or grid).
    var usingNative = false {
        didSet {
            guard !usingNative, let next = afterNative else { return }
            afterNative = nil
            DispatchQueue.main.async { MainActor.assumeIsolated { next() } }
        }
    }
    /// An icon right-clicked while another's menu is open: its own opens once that one has closed.
    var afterNative: (@MainActor () -> Void)?
    /// A folder's fan or grid of macOS's Dock's: that Dock stays out while it's open, so Petal's steps aside.
    var stackOpen = false {
        didSet {
            guard stackOpen != oldValue else { return }
            for panel in panels.values { panel.aside = missionControl || stackOpen || menuOpen }
        }
    }
    /// The same for an icon's menu, when nothing keeps macOS's Dock out of sight meanwhile (DockCover).
    var menuOpen = false {
        didSet {
            guard menuOpen != oldValue else { return }
            for panel in panels.values { panel.aside = missionControl || stackOpen || menuOpen }
        }
    }

    /// The dock on the screen macOS's Dock is on.
    var mainPanel: DockPanel? { Screens.all.first?.displayID.flatMap { panels[$0] } ?? panels.values.first }

    /// What this dock holds and how it looks, for macOS's hidden one to be the same.
    func mirror() -> SystemDock.Want {
        let apps = ownApps.filter { $0 != Self.finder }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.map { id in
            DockMirror.App(id: id, path: Sites.isWeb(id) ? nil : Apps.url(id)?.path, name: Apps.name(id))
        }
        let views = config.folderViews
        let others = keptPaths.map { path in
            let folder = keptKinds[path] == .folder
            return DockMirror.Other(path: Stacks.url(path).path, name: (path as NSString).lastPathComponent, folder: folder,
                                    view: folder ? views[path] ?? DockMirror.FolderView() : nil)
        }
        var looks = SystemDock.Looks()
        looks.tile = Double(mainPanel?.dock.asked ?? min(128, max(16, config.number("iconSize"))))
        looks.position = config.position
        looks.autoHide = config.autoHide
        looks.magnifies = config.bool("magnification")
        looks.large = DockMirror.large(amount: Double(Magnifier.amount), tile: mainPanel.map { Double($0.dock.icon) } ?? looks.tile)
        looks.intoIcon = !config.bool("minimized")
        looks.recents = config.bool("recentApps")
        looks.effect = config.string("minimizeEffect") == "scale" ? "scale" : "genie"
        looks.bounces = config.bool("launchBounce")
        looks.dots = config.bool("dots")
        return SystemDock.Want(apps: apps, others: others, looks: looks)
    }

    /// Tells macOS where the dock is, so apps end their windows by it; a dock that hides keeps no room.
    func reserveRoom() {
        guard shown, !Headless.on, let panel = mainPanel, let screen = panel.screenRef else { return }
        guard !config.autoHide, config.keepWindowsClear else { return NativeDock.shared.reserve(nil, position: config.position) }
        let glass = panel.glassFrame, area = screen.frame, top = Screens.all.first?.frame.maxY ?? area.maxY
        let bar: CGRect = switch config.position {
        case "left": CGRect(x: area.minX, y: glass.minY, width: glass.maxX - area.minX, height: glass.height)
        case "right": CGRect(x: glass.minX, y: glass.minY, width: area.maxX - glass.minX, height: glass.height)
        default: CGRect(x: glass.minX, y: area.minY, width: glass.width, height: glass.maxY - area.minY)
        }
        NativeDock.shared.reserve(CGRect(x: bar.minX, y: top - bar.maxY, width: bar.width, height: bar.height), position: config.position)
    }

    /// macOS keeps no room for a dock other than its own, so windows would run under Petal's. While auto-hide is
    /// off, a window reaching into the dock's strip is shortened to end where the dock's glass begins (or narrowed,
    /// for a side dock); one too small to shorten, or one the person moved there at its own size, is moved out
    /// instead.
    ///
    /// Petal remembers each window's frame from before it touched it. A new position (or icon size) starts again
    /// from that frame, so windows never shrink step by step as the dock moves around; turning this off, or
    /// auto-hide on, or the window's screen going full screen, gives it back. A window moved or resized since is
    /// the person's, and forgotten.
    private func keepWindowsClear(_ snapshot: WindowList) {
        guard Windows.trusted else { return }
        let on = config.keepWindowsClear && !config.autoHide
        guard on || !clearing.isEmpty else { return }
        let top = Screens.all.first?.frame.maxY ?? 0
        let docks = panels.values.compactMap { panel -> DockRules.ClearDock? in
            guard let area = panel.screenRef?.frame else { return nil }
            // Top-left origin, as Accessibility counts.
            return DockRules.ClearDock(screen: CGRect(x: area.minX, y: top - area.maxY, width: area.width, height: area.height),
                                       reach: panel.reach, fullScreen: panel.fullScreen)
        }
        let windows = snapshot.onScreenWindows
        let pids = Dictionary(windows.map { ($0.number, $0.pid) }, uniquingKeysWith: { a, _ in a })
        let moves = clearing.look(windows.map { (number: $0.number, frame: $0.frame) }, alive: snapshot.numbers, docks: docks, on: on,
                                  position: config.position)
        guard !moves.isEmpty else { return }
        // Accessibility waits on each app: never on the main thread.
        Self.clearQueue.async {
            for move in moves {
                guard let pid = pids[move.number] else { continue }
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, 0.3)
                let list: [AXUIElement] = Windows.value(app, kAXWindowsAttribute) ?? []
                // Still where it was when this was decided: moved since (by the person, a newer look), it's left
                // alone, and weighed again at the next look.
                var actual: CGRect?
                if let element = list.first(where: { Windows.id(of: $0) == move.number }),
                   let there = Windows.frame(of: element), there.equalTo(move.from, within: 4) {
                    actual = Windows.place(element, pid: pid, move.to)
                }
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        // Where the app let it go (an app may keep a minimum size), which is now Petal's frame for it.
                        PetalApp.shared.docks?.clearing.landed(move.number, asked: move.to, at: actual)
                    }
                }
            }
        }
    }

    /// Windows kept clear of the dock, and every window's frame at the last look (DockRules.ClearLedger).
    private var clearing = DockRules.ClearLedger()
    nonisolated private static let clearQueue = DispatchQueue(label: "petal.windows.clear", qos: .userInitiated)

    /// How far the dock on `screen` reaches in from its edge: where windows kept clear of it end.
    func reach(on screen: NSScreen?) -> CGFloat? {
        guard shown, let screen, let id = screen.displayID, let panel = panels[id], !panel.fullScreen else { return nil }
        return panel.reach
    }

    func dock(for screen: NSScreen?) -> ScreenDock? {
        guard let id = (screen ?? Screens.main)?.displayID else { return panels.values.first?.dock }
        return panels[id]?.dock ?? panels.values.first?.dock
    }

    /// The dock on the screen with the window in front: where cards go.
    /// The dock on the screen of the window in front. One screen has one dock; with more, the last look at the
    /// windows says where the window in front is, so asking costs nothing.
    var focusedDock: ScreenDock? {
        if panels.count == 1 { return panels.values.first?.dock }
        guard let front = NSWorkspace.shared.frontmostApplication,
              let frame = (lastSnapshot ?? WindowList.current()).onScreenFrames(pid: front.processIdentifier).first
        else { return dock(for: Screens.main) }
        let top = Screens.all.first?.frame.maxY ?? 0
        let center = CGPoint(x: frame.midX, y: top - frame.midY)
        return dock(for: Screens.all.first { $0.frame.contains(center) })
    }

    func revealAll() {
        for panel in panels.values { panel.reveal() }
    }

    // MARK: Opening apps

    /// A click on an app, as on macOS's Dock: it opens, or comes forward as macOS brings it (a window where the person is
    /// before one on another Desktop, a minimized one back when it's all there is, a new one when there's none: the app
    /// itself decides, told the way macOS's Dock tells it). With `windowCycling`, clicking the app in front brings its
    /// next window. The pointer never moves.
    func activate(_ item: DockItem) {
        Windows.focusing.cancel()   // first, whatever this click turns out to be: an earlier one's focus stands down
        app.signals.attended(item.id)
        if Sites.isWeb(item.id) { Sites.open(item.id); return }
        guard !item.missing || item.running else { return Menus.missing(item) }   // (one deleted or replaced while it's open still comes forward)
        guard item.running, let running = NSRunningApplication.persons(withBundleIdentifier: item.id).first else {
            launch(item.id)
            return
        }
        guard item.active, config.bool("windowCycling") else { return Windows.bringForward(running) }
        // Decided here from what the dock already knows; the app's windows are listed (Accessibility, which waits on
        // a busy app) on the focus queue, and a newer click makes this one stand down.
        let pid = running.processIdentifier
        let onScreen = (lastSnapshot ?? WindowList.current()).onScreenFrames(pid: pid)
        let ticket = Windows.focusing.next()
        Windows.focusQueue.async {
            guard Windows.focusing.current(ticket) else { return }
            let windows = Windows.windows(of: pid)
            func rank(_ w: AppWindow) -> Int { w.minimized ? 1 : (onScreen.contains { $0.equalTo(w.frame, within: 4) } ? 0 : 2) }
            // The window in front now: the next one along comes forward (clicking again cycles through them all).
            let app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.3)
            let focused: AXUIElement? = windows.isEmpty ? nil : Windows.value(app, kAXFocusedWindowAttribute)
            let weighed = windows.map { DockRules.Window(rank: rank($0), number: Windows.id(of: $0.element), title: $0.title, minimized: $0.minimized) }
            let pick = DockRules.pick(weighed, focused: focused.flatMap { Windows.id(of: $0) },
                                      focusedTitle: focused.flatMap { Windows.value($0, kAXTitleAttribute) } ?? "").map { windows[$0] }
            let onIt = pick.map { rank($0) == 0 } ?? false
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard Windows.focusing.current(ticket) else { return }
                    guard let pick else { return Windows.bringForward(running) }
                    Windows.focus(pick, onScreen: onIt)
                }
            }
        }
    }

    func launch(_ id: String, files: [URL] = []) {
        guard let url = Apps.url(id) else { return }
        // The icon bounces only while an app starts: a file opened in one already running (maybe as a tab) isn't.
        if NSRunningApplication.persons(withBundleIdentifier: id).isEmpty {
            app.launching[id] = (Date(), (lastSnapshot ?? WindowList.current()).count[id] ?? 0)
            setPolling()   // once a second until its window shows
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        // While a run has a browser of its own going, macOS would take that copy for the app: the person's own is
        // opened as a new one.
        if RunBrowsers.running(bundle: id) { configuration.createsNewApplicationInstance = true }
        let done: @Sendable (NSRunningApplication?, (any Error)?) -> Void = { _, error in
            // (macOS says itself why it can't open an app, as it does from its own Dock.)
            guard error != nil else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { PetalApp.shared.launching[id] = nil } }
        }
        if files.isEmpty {
            NSWorkspace.shared.openApplication(at: url, configuration: configuration, completionHandler: done)
        } else {
            NSWorkspace.shared.open(files, withApplicationAt: url, configuration: configuration, completionHandler: done)
        }
    }

    /// Hides every other app, bringing this one forward (Option-Command-click).
    func hideOthers(_ item: DockItem) {
        activate(item)
        let keep = Set(NSRunningApplication.persons(withBundleIdentifier: item.id).map(\.processIdentifier))
        for app in NSWorkspace.shared.personsApplications where app.activationPolicy == .regular && !keep.contains(app.processIdentifier) { app.hide() }
    }

    /// Hides the app that was in front as this one comes forward (Option-click).
    func hidePrevious(_ item: DockItem) {
        let front = NSWorkspace.shared.frontmostApplication
        activate(item)
        if let front, AppKey.of(front) != item.id, front.activationPolicy == .regular { front.hide() }
    }

    /// New window: the app comes forward and gets ⌘N, as its own File menu would.
    func newWindow(_ id: String) {
        Windows.focusing.cancel()   // an earlier click's focus still on its way would come in front of the new window
        if Sites.isWeb(id) { Sites.open(id); return }
        guard let running = NSRunningApplication.persons(withBundleIdentifier: id).first else { launch(id); return }
        Windows.bringForward(running)
        let pid = running.processIdentifier
        // The app's own menu item for ⌘N (File › New Window, in any language), pressed through Accessibility; an
        // app without one gets the keystroke, once it's in front.
        DispatchQueue.global(qos: .userInitiated).async {
            guard !Windows.pressMenuItem(pid: pid, key: "N") else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                let source = CGEventSource(stateID: .combinedSessionState)
                for down in [true, false] {
                    let event = CGEvent(keyboardEventSource: source, virtualKey: 0x2D, keyDown: down)   // N
                    event?.flags = .maskCommand
                    event?.postToPid(pid)
                }
            }
        }
    }

    func quit(_ id: String) {
        for app in NSRunningApplication.persons(withBundleIdentifier: id) { app.terminate() }
    }

    func forceQuit(_ id: String) {
        for app in NSRunningApplication.persons(withBundleIdentifier: id) { app.forceTerminate() }
    }

    func minimizeAll(_ id: String) {
        let pids = NSRunningApplication.persons(withBundleIdentifier: id).map(\.processIdentifier)
        DispatchQueue.global(qos: .userInitiated).async {   // listing the windows waits on the app too
            for pid in pids {
                for window in Windows.windows(of: pid) where !window.minimized { Windows.minimize(window) }
            }
        }
    }

    func hide(_ id: String) {
        for app in NSRunningApplication.persons(withBundleIdentifier: id) { app.hide() }
    }
}

/// Which apps have normal windows, and where: from the window server, which needs no permission for owners and
/// frames (never titles or contents).
struct WindowList {
    var count: [String: Int] = [:]
    var order: [String] = []                      // apps by their first window
    /// Every app window's number, on any Desktop or minimized.
    var numbers: Set<CGWindowID> = []
    private var onScreen: [(bundleID: String, pid: pid_t, frame: CGRect, number: CGWindowID)] = []

    static func current() -> WindowList {
        var list = WindowList()
        let info = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let me = ProcessInfo.processInfo.processIdentifier
        var ids: [pid_t: String] = [:]
        for window in info.reversed() {
            guard window[kCGWindowLayer as String] as? Int == 0,
                  let pid = window[kCGWindowOwnerPID as String] as? pid_t, pid != me, !RunBrowsers.isRun(pid),
                  let boundsInfo = window[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsInfo),
                  bounds.width > 60, bounds.height > 60,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
            let bundleID: String
            if let known = ids[pid] { bundleID = known } else {
                if let app = NSRunningApplication(processIdentifier: pid), app.activationPolicy == .regular, let id = AppKey.of(app) {
                    bundleID = id
                } else {
                    bundleID = ""
                }
                ids[pid] = bundleID
            }
            guard !bundleID.isEmpty else { continue }
            let isOnScreen = window[kCGWindowIsOnscreen as String] as? Bool ?? false
            let number = window[kCGWindowNumber as String] as? CGWindowID ?? 0
            list.count[bundleID, default: 0] += 1
            list.numbers.insert(number)
            if isOnScreen { list.onScreen.append((bundleID, pid, bounds, number)) }
            if !list.order.contains(bundleID) { list.order.append(bundleID) }
        }
        return list
    }

    /// Apps with a window on the Desktop `screen` shows. Window frames count from the top of the main screen.
    func apps(on screen: NSScreen) -> [String] {
        let top = Screens.all.first?.frame.maxY ?? 0
        var result: [String] = []
        for window in onScreen {
            let center = CGPoint(x: window.frame.midX, y: top - window.frame.midY)
            if screen.frame.contains(center), !result.contains(window.bundleID) { result.append(window.bundleID) }
        }
        return result
    }

    func onScreenFrames(pid: pid_t) -> [CGRect] { onScreen.filter { $0.pid == pid }.map(\.frame) }

    /// Every app window on screen, top-left origin as Accessibility counts.
    var onScreenWindows: [(pid: pid_t, frame: CGRect, number: CGWindowID)] { onScreen.map { ($0.pid, $0.frame, $0.number) } }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID }
}
