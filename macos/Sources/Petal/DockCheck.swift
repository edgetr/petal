import AppKit
import QuartzCore
import SwiftUI

/// `Petal --dock-check`: the real dock (a `DockPanel` that's never shown) driven headless, on folders of its own (its
/// own settings and Application Support; never the person's), with made-up apps.
///
/// Where clicks go: a dense grid of points over and under every slot, at every position, magnification off and on, with
/// and without Petal's own buttons, is hit-tested against the real panel: every point from a slot's icon down to the
/// screen's edge (and, at the dock's ends, along to the glass's end) must be taken by the panel (`DockPanel.takesMouse`,
/// what the window server is told) and reach that slot, and no point off the glass may be taken. Then the same while
/// things change, at every frame: an app appearing with the pointer already over the Trash, an app going, the panel's own
/// move as auto-hide brings it out, and a full-screen Space coming and going.
///
/// How it moves: an app coming or going moves everything once, together; a refresh that changes nothing moves nothing;
/// an icon lifted off the row leaves a place that follows the pointer, and the order it's let go in is the one kept.
///
/// One line per case, "ok" or "FAIL"; exits non-zero when any fails.
@MainActor
enum DockCheck {
    static func run() -> Never {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "petal-dock-check-\(getpid())")
        let config = root.appending(path: "config"), support = root.appending(path: "support")
        for folder in [config, support] { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        setenv("PETAL_CONFIG_DIR", config.path, 1)
        setenv("PETAL_SUPPORT_DIR", support.path, 1)
        Headless.on = true
        guard Config.folder.path == config.path else {
            print("FAIL  set up: Petal's folders were read before the check could point them at its own; nothing was run")
            exit(1)
        }
        // A full dock: 24 apps of its own at 34 points, magnification off, hover lift on.
        let installed = Apps.installed().map(\.id).filter { $0 != DockController.finder }
        let kept = Array(installed.prefix(24))
        let loose = Array(installed.dropFirst(24).prefix(3))
        try? JSONSerialization.data(withJSONObject: ["aiProviders": ["claude"], "notes": true, "iconSize": 34,
                                                     "magnification": false, "hoverLift": true, "nowPlaying": false] as [String: Any])
            .write(to: config.appending(path: "settings.json"))
        try? JSONSerialization.data(withJSONObject: ["apps": kept, "position": "bottom", "autoHide": false, "dock": "petal"] as [String: Any])
            .write(to: config.appending(path: "dock.json"))
        let app = PetalApp()
        guard let screen = Screens.main else {
            print("FAIL  no screen to lay the dock out for")
            exit(1)
        }
        let checker = Checker(app: app, screen: screen, kept: kept, loose: loose)
        let failures = checker.run()
        try? FileManager.default.removeItem(at: root)
        exit(failures == 0 ? 0 : 1)
    }
}

@MainActor
private final class Checker {
    let app: PetalApp
    let screen: NSScreen
    let kept: [String]
    let loose: [String]
    var failures = 0

    init(app: PetalApp, screen: NSScreen, kept: [String], loose: [String]) {
        self.app = app
        self.screen = screen
        self.kept = kept
        self.loose = loose
    }

    var config: Config { app.config }

    func report(_ name: String, _ problems: [String], _ detail: String = "") {
        if problems.isEmpty {
            print("ok    \(name)\(detail.isEmpty ? "" : ": " + detail)")
        } else {
            failures += 1
            let labels = problems.map { String($0.prefix { $0 != ":" }) }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            print("FAIL  \(name): " + problems.prefix(4).joined(separator: "; ") + (problems.count > 4 ? " (\(problems.count) in all, at \(labels.prefix(12).joined(separator: ", ")))" : ""))
        }
    }

    func run() -> Int {
        print("Where clicks go:")
        for position in ["bottom", "left", "right"] {
            for magnified in [false, true] {
                grid(position: position, magnified: magnified, own: [])
                grid(position: position, magnified: magnified, own: ["claude", DockView.padSlot, "add"])
            }
        }
        change("an app appears, the pointer still over the dock", from: kept + loose.prefix(1), to: kept + loose.prefix(2))
        change("an app goes, the pointer still over the dock", from: kept + loose, to: Array(kept.prefix(5) + kept.dropFirst(6) + loose))
        revealed()
        fullScreen()
        print("How the dock moves:")
        for magnified in [false, true] { trace(magnified: magnified) }
        shrinks()
        for position in ["bottom", "left", "right"] { lifts(position: position) }
        for line in [true, false] { nudges(line: line) }
        return failures
    }

    // MARK: The panel

    func items(_ ids: [String]) -> [DockItem] {
        ids.enumerated().map { index, id in
            DockItem(id: id, pinned: !loose.contains(id), running: index % 3 != 1, windows: index % 3 == 1 ? 0 : 1, here: true, active: index == 0)
        }
    }

    /// Fills the dock as a refresh does: its own apps, the running ones past them, two folders and the Trash.
    func fill(_ panel: DockPanel, _ ids: [String], own: [String] = []) {
        let all = items(ids)
        panel.dock.picture(all.filter { !loose.contains($0.id) }, extras: all.filter { loose.contains($0.id) },
                           kept: [("~/Downloads", false), ("~/Documents", false)], own: own, length: panel.dock.place.length)
    }

    func make(position: String = "bottom", magnified: Bool = false, ids: [String], own: [String] = []) -> DockPanel {
        config.setDock("position", position)
        config.set("magnification", magnified)
        config.set("magnificationAmount", 0.5)
        let panel = DockPanel()
        panel.dock.desktop = 1
        panel.place(on: screen)
        fill(panel, ids, own: own)
        for _ in 0..<4 { draw(panel) }
        RunLoop.main.run(until: Date().addingTimeInterval(ScreenDock.glassAnimation + 0.15))   // (filled, it grew to hold them)
        draw(panel)
        return panel
    }

    /// Lays the panel out and draws it, as a frame would (placed first, as a refresh places it).
    func draw(_ panel: DockPanel, place: Bool = true) {
        if place { panel.place(on: screen) }
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        CATransaction.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.008))
    }

    /// Every slot, in order along the dock, in panel coordinates (top-left origin). (The line after Petal's own buttons
    /// is the glass's.)
    func slots(_ panel: DockPanel) -> [(id: String, rect: CGRect)] {
        let layout = panel.dock.layout
        return (panel.dock.own + layout.cells.compactMap(\.id)).compactMap { id in layout.slots[id].map { (id, $0) } }
    }

    func screenPoint(_ point: CGPoint, _ panel: DockPanel) -> CGPoint {
        CGPoint(x: panel.frame.minX + point.x, y: panel.frame.maxY - point.y)
    }

    func hit(_ point: CGPoint, _ panel: DockPanel) -> NSView? {
        panel.contentView.flatMap { $0.hitTest(NSPoint(x: point.x, y: $0.bounds.height - point.y)) }
    }

    /// Which slot a click at `point` (panel coordinates) reaches: what the icons' view has there, or Petal's own button
    /// whose mouse took it (known by where its slot is).
    func reached(_ point: CGPoint, _ panel: DockPanel) -> String? {
        let vertical = panel.dock.vertical
        var view = hit(point, panel)
        while let current = view {
            if let strip = current as? AppStripView { return strip.slot(at: point) }
            if current is SlotMouse.MouseView, let content = panel.contentView {
                let frame = current.convert(current.bounds, to: nil)
                let rect = CGRect(x: frame.minX, y: content.bounds.height - frame.maxY, width: frame.width, height: frame.height)
                return panel.dock.own.first { id in
                    guard let slot = panel.dock.layout.slots[id] else { return false }
                    return vertical ? rect.minY <= slot.midY && slot.midY <= rect.maxY : rect.minX <= slot.midX && slot.midX <= rect.maxX
                }
            }
            view = current.superview
        }
        return nil
    }

    func short(_ id: String) -> String { id.split(separator: ".").last.map(String.init) ?? id }

    // MARK: Where clicks go

    /// Points over each slot, from its far side down to the panel's edge on the screen's side, and at the dock's ends
    /// along to the glass's end: each must be taken and reach that slot. Then points off the glass: none taken.
    func sweep(_ panel: DockPanel, label: String, steps: Int = 7, problems: inout [String]) {
        let dock = panel.dock, all = slots(panel), glass = dock.glassNow, vertical = dock.vertical, position = config.position
        guard !all.isEmpty, glass.width > 0 else {
            problems.append("\(label): nothing laid out")
            return
        }
        for (index, slot) in all.enumerated() {
            var along = vertical ? (slot.rect.minY, slot.rect.maxY) : (slot.rect.minX, slot.rect.maxX)
            if index == 0 { along.0 = vertical ? glass.minY : glass.minX }
            if index == all.count - 1 { along.1 = vertical ? glass.maxY : glass.maxX }
            let across: (CGFloat, CGFloat) = switch position {
            case "left": (0, slot.rect.maxX)
            case "right": (slot.rect.minX, panel.frame.width)
            default: (slot.rect.minY, panel.frame.height)
            }
            for i in 0..<steps {
                for j in 0..<steps {
                    let a = along.0 + 0.6 + (along.1 - along.0 - 1.2) * CGFloat(i) / CGFloat(steps - 1)
                    let b = across.0 + 0.6 + (across.1 - across.0 - 1.2) * CGFloat(j) / CGFloat(steps - 1)
                    let point = vertical ? CGPoint(x: b, y: a) : CGPoint(x: a, y: b)
                    let taken = panel.takesMouse(at: screenPoint(point, panel)), to = reached(point, panel)
                    if !taken || to != slot.id {
                        problems.append("\(label): \(short(slot.id)) at \(Int(point.x)),\(Int(point.y)) → \(taken ? (to.map(short) ?? "nothing (\(hit(point, panel).map { String(describing: type(of: $0)) } ?? "none"))") : "the desktop")")
                    }
                }
            }
        }
        // Off the glass: past its ends, and past it inward (beyond any icon drawn over it).
        let inward = (dock.magnifier.on ? dock.icon * Magnifier.amount : dock.icon * 0.2) + 3
        for k in 0..<9 {
            let t = CGFloat(k) / 8
            var outside: [CGPoint] = []
            if vertical {
                outside = [CGPoint(x: position == "left" ? glass.maxX + inward : glass.minX - inward, y: glass.minY + glass.height * t),
                           CGPoint(x: glass.minX + glass.width * t, y: glass.minY - 3), CGPoint(x: glass.minX + glass.width * t, y: glass.maxY + 3)]
            } else {
                outside = [CGPoint(x: glass.minX + glass.width * t, y: glass.minY - inward),
                           CGPoint(x: glass.minX - 3, y: glass.minY + glass.height * t), CGPoint(x: glass.maxX + 3, y: glass.minY + glass.height * t)]
            }
            for point in outside where panel.takesMouse(at: screenPoint(point, panel)) {
                problems.append("\(label): off the glass at \(Int(point.x)),\(Int(point.y)) taken")
            }
        }
    }

    func grid(position: String, magnified: Bool, own: [String]) {
        let name = "\(position), magnification \(magnified ? "on" : "off")\(own.isEmpty ? "" : ", with Petal's own buttons")"
        let panel = make(position: position, magnified: magnified, ids: kept + loose, own: own)
        defer { panel.close() }
        var problems: [String] = []
        sweep(panel, label: "at rest", steps: 9, problems: &problems)
        if magnified, let slot = panel.dock.layout.slots[kept[kept.count / 2]] {
            // Grown under a pointer held over the middle app.
            let mouse = screenPoint(CGPoint(x: slot.midX, y: slot.midY), panel)
            for _ in 0..<60 {
                panel.dock.magnifier.advance(mouse: mouse, dt: 1.0 / 120)
                draw(panel)
            }
            for id in kept[(kept.count / 2 - 2)...(kept.count / 2 + 2)] {
                guard let rect = panel.dock.strip?.drawnRect(of: id) else { problems.append("grown \(short(id)) not drawn"); continue }
                let point = CGPoint(x: rect.midX, y: rect.midY)
                if !panel.takesMouse(at: screenPoint(point, panel)) { problems.append("grown \(short(id)) not taken") }
            }
            for _ in 0..<90 {
                panel.dock.magnifier.advance(mouse: CGPoint(x: screen.frame.midX, y: screen.frame.midY), dt: 1.0 / 120)
                draw(panel)
            }
        }
        report(name, problems, "\(slots(panel).count) slots, icons \(Int(panel.dock.icon)) pt")
    }

    /// One frame of a change: every point over every icon as drawn is taken and reaches that icon, nothing past the
    /// dock's drawn ends is taken, and the glass the panel goes by holds them all.
    func frameCheck(_ panel: DockPanel, label: String, problems: inout [String]) {
        guard let strip = panel.dock.strip else { return }
        let bounds = CGRect(origin: .zero, size: panel.frame.size)
        let parts = strip.shownOrder.filter { panel.dock.slot($0)?.kind != .divider }.compactMap { id in strip.drawnRect(of: id, now: true).map { (id: id, rect: $0) } }
        for part in parts {
            let rect = part.rect.intersection(bounds)
            guard rect.width > 2, rect.height > 2 else { continue }
            for i in 0..<3 {
                for j in 0..<3 {
                    let point = CGPoint(x: rect.minX + 1 + (rect.width - 2) * CGFloat(i) / 2, y: rect.minY + 1 + (rect.height - 2) * CGFloat(j) / 2)
                    guard panel.takesMouse(at: screenPoint(point, panel)) else {
                        problems.append("\(label): \(short(part.id)) at \(Int(point.x)),\(Int(point.y)) goes to the desktop")
                        continue
                    }
                    // (Two icons may overlap for a moment as one grows in or shrinks away.)
                    let to = reached(point, panel)
                    if to != part.id, !parts.contains(where: { $0.id == to && $0.rect.insetBy(dx: -4, dy: -4).contains(point) }) {
                        problems.append("\(label): \(short(part.id)) at \(Int(point.x)),\(Int(point.y)) reaches \(to.map(short) ?? "nothing")")
                    }
                }
            }
        }
        guard let low = parts.map(\.rect.minX).min(), let high = parts.map(\.rect.maxX).max() else { return }
        let glass = panel.dock.glassNow, reach = panel.dock.layout.metrics.pitch + panel.dock.layout.metrics.side
        if glass.minX > low + 1.5 || glass.maxX < high - 1.5 {
            problems.append("\(label): the glass gone by (\(Int(glass.minX))–\(Int(glass.maxX))) is inside the drawn ends (\(Int(low))–\(Int(high)))")
        }
        if glass.minX < low - reach || glass.maxX > high + reach {
            problems.append("\(label): the glass gone by (\(Int(glass.minX))–\(Int(glass.maxX))) reaches past the drawn ends (\(Int(low))–\(Int(high)))")
        }
        for x in [glass.minX - 3, glass.maxX + 3] where panel.takesMouse(at: screenPoint(CGPoint(x: x, y: glass.midY), panel)) {
            problems.append("\(label): past the drawn end at \(Int(x)) taken")
        }
    }

    /// The dock changes while the pointer stays where it is, drawn frame by frame through its animation and after.
    func change(_ label: String, from: [String], to: [String]) {
        let panel = make(ids: from)
        defer { panel.close() }
        var problems: [String] = []
        fill(panel, to)
        panel.place(on: screen)
        for frame in 0..<45 {
            draw(panel, place: frame % 15 == 14)   // placed again only now and then, as looks come
            frameCheck(panel, label: "frame \(frame)", problems: &problems)
        }
        sweep(panel, label: "after", steps: 5, problems: &problems)
        report(label, problems, "45 frames")
    }

    /// Auto-hide: tucked away, nothing is the dock's; brought out, every slot is, at every frame.
    func revealed() {
        let panel = make(ids: kept + loose)
        defer {
            panel.close()
            config.setDock("autoHide", false)
        }
        var problems: [String] = []
        config.setDock("autoHide", true)
        panel.dock.revealed = false
        for _ in 0..<3 { draw(panel) }
        if let trash = panel.dock.layout.slots["trash"], panel.takesMouse(at: screenPoint(CGPoint(x: trash.midX, y: trash.midY), panel)) {
            problems.append("tucked away, the Trash still takes the click")
        }
        panel.reveal()
        for frame in 0..<30 {
            draw(panel)
            frameCheck(panel, label: "frame \(frame)", problems: &problems)
        }
        report("auto-hide: brought out, every slot the dock's at every frame", problems)
    }

    /// A full-screen app's Space comes and goes (the dock steps aside, then comes back).
    func fullScreen() {
        let panel = make(ids: kept + loose)
        defer { panel.close() }
        var problems: [String] = []
        panel.fullScreen = true
        for _ in 0..<3 { draw(panel) }
        if let trash = panel.dock.layout.slots["trash"], panel.takesMouse(at: screenPoint(CGPoint(x: trash.midX, y: trash.midY), panel)) {
            problems.append("on a full-screen app's Space, the hidden dock still takes the click")
        }
        panel.fullScreen = false
        for frame in 0..<20 {
            draw(panel)
            frameCheck(panel, label: "frame \(frame)", problems: &problems)
        }
        report("a full-screen Space comes and goes", problems)
    }

    // MARK: How the dock moves

    /// Where everything is drawn now, in screen coordinates: each icon as Core Animation draws it this moment, the glass as
    /// the panel goes by it, and the panel.
    func snapshot(_ panel: DockPanel) -> [String: CGRect] {
        var out: [String: CGRect] = [:]
        func onScreen(_ rect: CGRect) -> CGRect { CGRect(x: panel.frame.minX + rect.minX, y: panel.frame.maxY - rect.maxY, width: rect.width, height: rect.height) }
        if let strip = panel.dock.strip {
            for id in strip.shownOrder where panel.dock.slot(id)?.kind != .divider { out[id] = strip.drawnRect(of: id, now: true).map(onScreen) }
        }
        out["glass"] = onScreen(panel.dock.glassNow)
        out["panel"] = panel.frame
        return out
    }

    /// Drives each change and records every part, frame by frame, for half a second: whether each part moves once (one
    /// path, from where it was to where it ends, never back), whether they move together, and whether anything moves
    /// when nothing shown changed.
    func trace(magnified: Bool) {
        let panel = make(magnified: magnified, ids: kept + loose.prefix(1))
        defer { panel.close() }
        func record(_ change: () -> Void) -> [[String: CGRect]] {
            var frames = [snapshot(panel)]
            change()
            panel.place(on: screen)
            for _ in 0..<60 {
                draw(panel, place: false)
                frames.append(snapshot(panel))
            }
            return frames
        }
        /// Each part's path along the dock: how many times it changes direction or jumps, and when it stops.
        func judge(_ label: String, _ frames: [[String: CGRect]], still: Bool) {
            var problems: [String] = []
            for id in frames.last!.keys.filter({ $0 != "panel" }).sorted() {
                let path = frames.compactMap { $0[id].map { $0.midX } }, widths = frames.compactMap { $0[id].map { $0.width } }
                guard path.count == frames.count else { continue }   // appeared or went: its own animation
                let moves = zip(path, path.dropFirst()).map { $1 - $0 }.filter { abs($0) > 0.25 }
                if still {
                    if !moves.isEmpty || Set(widths.map { Int($0) }).count > 1 { problems.append("\(short(id)) moved by \(Int(moves.reduce(0, +)))") }
                    continue
                }
                let turns = zip(moves, moves.dropFirst()).filter { ($0 > 0) != ($1 > 0) }.count
                let jump = moves.map(abs).max() ?? 0
                if turns > 0 { problems.append("\(short(id)) went back and forth (\(turns) turns: \(path.map { Int($0) }.reduce(into: [Int]()) { if $0.last != $1 { $0.append($1) } }))") }
                if jump > 12, moves.count < 3 { problems.append("\(short(id)) jumped \(Int(jump)) at once") }
            }
            report("magnification \(magnified ? "on" : "off"): \(label)", problems)
        }
        judge("an app appears at the end", record { fill(panel, kept + loose.prefix(2)) }, still: false)
        let fewer = kept.prefix(5) + kept.dropFirst(6) + loose.prefix(2)
        judge("an app in the middle goes", record { fill(panel, Array(fewer)) }, still: false)
        judge("a window opens, another app comes forward", record {
            panel.dock.slots = panel.dock.slots.enumerated().map { index, slot in
                guard var item = slot.item else { return slot }
                if index == 3 { item.windows += 1 }
                if index == 4 { item.active.toggle() }
                return .app(item)
            }
        }, still: true)
        judge("a refresh that changes nothing", record { panel.dock.slots = panel.dock.slots }, still: true)
    }

    /// A dock just full enough that one more app makes every icon shrink to fit the screen's edge: the app appearing
    /// and the icons shrinking are one move, in the same frames, never the shrink a moment later.
    func shrinks() {
        let name = "one more app makes the icons shrink to fit"
        let all = Apps.installed().map(\.id).filter { $0 != DockController.finder && !loose.contains($0) }
        // The fewest apps at which the icons shrink.
        var count = 0
        let probe = make(ids: Array(all.prefix(20)))
        for n in stride(from: 20, through: min(90, all.count), by: 1) {
            fill(probe, Array(all.prefix(n)))
            if probe.dock.icon < 34 { count = n; break }
        }
        probe.close()
        guard count > 20 else { return report(name, [], "not reached on this screen with the apps installed") }
        let panel = make(ids: Array(all.prefix(count - 1)))
        defer { panel.close() }
        var problems: [String] = [], icons = [panel.dock.icon], panels = [panel.frame]
        fill(panel, Array(all.prefix(count)))
        panel.place(on: screen)   // as a refresh places it
        for _ in 0..<60 {
            draw(panel, place: false)
            icons.append(panel.dock.icon)
            panels.append(panel.frame)
        }
        let changes = zip(icons, icons.dropFirst()).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset)
        if changes.count != 1 || (changes.first ?? 99) > 1 { problems.append("the icons' size changed at frames \(changes)") }
        let moved = zip(panels, panels.dropFirst()).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset)
        if moved.count > 1 || (moved.first ?? 0) > 1 { problems.append("the panel moved at frames \(moved)") }
        report(name, problems, String(format: "at %d apps, %.1f → %.1f pt", count, icons.first!, icons.last!))
    }

    /// An app lifted off the row: the others make room where the pointer is, never past the dock's own apps, off the dock
    /// they close up, and let go it's kept in the new place (or back where it was when it's let go where it began).
    func lifts(position: String) {
        let name = "\(position): an app dragged along the dock, off it and back"
        config.setApps(kept)
        let panel = make(position: position, ids: kept + loose)
        defer { panel.close() }
        var problems: [String] = []
        let dock = panel.dock, id = kept[2]
        guard let strip = dock.strip, let slot = dock.slot(id), let from = panel.screenFrame(of: id), let target = panel.screenFrame(of: kept[8]),
              let tile = strip.lifted(id) else { return report(name, ["nothing to lift"]) }
        let start = CGPoint(x: from.midX, y: from.midY)
        guard strip.drag.lift(slot, at: start, picture: tile) else { return report(name, ["it couldn't be lifted"]) }
        strip.drag.moved(to: start)
        if dock.room != 3 { problems.append("lifted, its place is \(dock.room.map(String.init) ?? "gone"), not 3") }   // (Finder is 0)
        let there = CGPoint(x: target.midX, y: target.midY)
        strip.drag.moved(to: there)
        if dock.room != 9 { problems.append("over the ninth, its place is \(dock.room.map(String.init) ?? "gone"), not 9") }
        // Past the dock's own apps it stays the last of them; before Finder, the first.
        if let trash = panel.screenFrame(of: "trash") { strip.drag.moved(to: CGPoint(x: trash.midX, y: trash.midY)) }
        if dock.room != kept.count { problems.append("over the Trash, its place is \(dock.room.map(String.init) ?? "gone"), not \(kept.count)") }
        if let finder = panel.screenFrame(of: DockController.finder) { strip.drag.moved(to: CGPoint(x: finder.midX, y: finder.midY)) }
        if dock.room != 1 { problems.append("over Finder, its place is \(dock.room.map(String.init) ?? "gone"), not 1") }
        strip.drag.moved(to: CGPoint(x: screen.frame.midX, y: screen.frame.midY))
        if dock.room != nil { problems.append("off the dock, its place is still kept") }
        strip.drag.moved(to: there)
        strip.drag.letGo(at: there)
        var wanted = kept
        wanted.remove(at: 2)
        wanted.insert(id, at: 8)
        if config.apps != wanted { problems.append("kept as \(config.apps.prefix(10).map(short))") }
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        if dock.lifted != nil || dock.room != nil { problems.append("it never landed") }
        report(name, problems)
        config.setApps(kept)
    }

    /// An app that's only running, nudged and let go where it is, isn't kept and stays there, whether or not a line is
    /// drawn before its part of the dock; let go among the dock's own, it's kept there.
    func nudges(line: Bool) {
        let name = "a running app nudged where it is\(line ? "" : ", no line drawn")"
        config.setApps(kept)
        config.set("recentApps", line)
        defer { config.set("recentApps", true) }
        let panel = make(ids: kept + loose)
        defer { panel.close() }
        let dock = panel.dock
        var problems: [String] = []
        for id in loose {
            guard let strip = dock.strip, let slot = dock.slot(id), let from = panel.screenFrame(of: id), let tile = strip.lifted(id) else { problems.append("\(short(id)): nothing to lift"); continue }
            let start = CGPoint(x: from.midX, y: from.midY), home = dock.slots.firstIndex { $0.id == id }
            guard strip.drag.lift(slot, at: start, picture: tile) else { problems.append("\(short(id)): it couldn't be lifted"); continue }
            for step in [5.0, -5, 0] {
                strip.drag.moved(to: CGPoint(x: start.x + step, y: start.y))
                if dock.room != home { problems.append("\(short(id)): nudged by \(Int(step)), its place is \(dock.room.map(String.init) ?? "gone"), not \(home ?? -1)") }
            }
            strip.drag.letGo(at: start)
            if config.apps != kept { problems.append("\(short(id)): it was kept") }
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        }
        if let id = loose.last, let strip = dock.strip, let slot = dock.slot(id), let from = panel.screenFrame(of: id), let target = panel.screenFrame(of: kept[4]), let tile = strip.lifted(id) {
            _ = strip.drag.lift(slot, at: CGPoint(x: from.midX, y: from.midY), picture: tile)
            strip.drag.moved(to: CGPoint(x: target.midX, y: target.midY))
            strip.drag.letGo(at: CGPoint(x: target.midX, y: target.midY))
            if config.apps.firstIndex(of: id) != 4 { problems.append("\(short(id)): let go over the fifth, it's kept at \(config.apps.firstIndex(of: id) ?? -1)") }
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        }
        report(name, problems)
        config.setApps(kept)
    }
}
