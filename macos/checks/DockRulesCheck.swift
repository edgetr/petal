import CoreGraphics
import Foundation

// Checks DockRules.swift: the dock's own decisions about clicks, drags and drops. Run with macos/checks/run.sh.
@main
struct DockRulesCheck {
    nonisolated(unsafe) static var failures = 0
    nonisolated(unsafe) static var passed = 0

    static func expect(_ ok: Bool, _ what: String, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1 } else { failures += 1; print("FAIL \(what) \(detail())") }
    }

    static func main() {
        typealias W = DockRules.Window
        // The window in front isn't one of its own (a panel): its frontmost window here, then minimized, then elsewhere.
        let here = [W(rank: 2, number: 5, title: "far"), W(rank: 0, number: 30, title: "A"), W(rank: 1, number: 7, title: "min", minimized: true),
                    W(rank: 0, number: 10, title: "B")]
        expect(DockRules.pick(here, focused: nil, focusedTitle: "") == 1, "with none of its windows in front, its frontmost here")
        expect(DockRules.pick([W(rank: 1, number: 7, title: "m", minimized: true), W(rank: 2, number: 3, title: "x")], focused: nil, focusedTitle: "") == 0,
               "with none here, a minimized one comes before one elsewhere")
        expect(DockRules.pick([], focused: nil, focusedTitle: "") == nil, "no windows, nothing to pick")

        // In front: clicking again goes through every window, whatever order the app lists them in as they come forward.
        var windows = [W(rank: 0, number: 30, title: "A"), W(rank: 0, number: 10, title: "B"), W(rank: 0, number: 20, title: "C")]
        var focused: UInt32 = 30
        var seen: [UInt32] = [focused]
        for _ in 0..<3 {
            let title = windows.first { $0.number == focused }?.title ?? ""
            guard let index = DockRules.pick(windows, focused: focused, focusedTitle: title) else { break }
            focused = windows[index].number!
            seen.append(focused)
            // The app lists the window that just came forward first (front to back).
            let picked = windows.remove(at: index)
            windows.insert(picked, at: 0)
        }
        expect(Set(seen.prefix(3)) == [10, 20, 30] && seen.last == seen.first, "three clicks go through all three windows and back", "\(seen)")

        // Two windows with the same title: the one in front is known by its number.
        let twins = [W(rank: 0, number: 8, title: "Untitled"), W(rank: 0, number: 4, title: "Untitled"), W(rank: 0, number: 6, title: "Notes")]
        // (By number: 4, 6, 8; after 8 comes 4 again.)
        let twin = DockRules.pick(twins, focused: 8, focusedTitle: "Untitled")
        expect(twin == 1, "after the window in front comes the next by number, even with the same title", "\(String(describing: twin))")
        // No number known: by title, as before.
        let untitled = [W(rank: 0, number: nil, title: "One"), W(rank: 0, number: nil, title: "Two")]
        expect(DockRules.pick(untitled, focused: nil, focusedTitle: "One") == 1, "without numbers, the window in front is known by its title")
        // The window in front isn't one of its windows (a panel): its frontmost, as when it isn't in front.
        expect(DockRules.pick(here, focused: 99, focusedTitle: "panel") == 1, "an unknown window in front picks the frontmost")
        // Minimized windows come into the round after the ones here.
        let mixed = [W(rank: 0, number: 2, title: "a"), W(rank: 1, number: 1, title: "m", minimized: true)]
        expect(DockRules.pick(mixed, focused: 2, focusedTitle: "a") == 1, "after the last window here comes a minimized one")

        // Which running apps that aren't the dock's own it lists: every one, but (only from this Desktop) one whose
        // windows are all on another Desktop. Hidden, only minimized, or with no window, it stays.
        typealias R = DockRules.Running
        let running = [R(id: "here", windows: 2, here: true), R(id: "elsewhere", windows: 1), R(id: "hidden", windows: 1, hidden: true),
                       R(id: "minimized", windows: 1, minimized: 1), R(id: "none"), R(id: "split", windows: 2, minimized: 1)]
        let shown = DockRules.others(running, kept: [], thisDesktopOnly: true)
        expect(shown == ["here", "hidden", "minimized", "none", "split"], "a running app stays unless its windows are all on another Desktop", "\(shown)")
        expect(DockRules.others(running, kept: [], thisDesktopOnly: false).count == 6, "with every Desktop, every running app shows")
        expect(DockRules.others(running, kept: ["none", "gone", "here"], thisDesktopOnly: true) == ["none", "here", "hidden", "minimized", "split"],
               "each keeps its slot for the session, new ones after, gone ones out")

        // Those used lately come after the running ones, each only once, and one that opens keeps its place.
        let two = [R(id: "a", windows: 1, here: true), R(id: "b", windows: 1, here: true)]
        expect(DockRules.others(two, kept: [], recent: ["b", "c", "d"], thisDesktopOnly: false) == ["a", "b", "c", "d"], "used lately after the running ones, once each")
        expect(DockRules.others(two, kept: ["b", "c"], recent: ["c"], thisDesktopOnly: false) == ["b", "a", "c"], "a new one before those only used lately")
        expect(DockRules.others(two, kept: ["c", "a", "b"], recent: ["d"], thisDesktopOnly: false) == ["a", "b", "d"], "one neither running nor used lately any more goes")

        // Minimized windows, in macOS's Dock's order by their titles, twins and unknown ones included.
        expect(DockRules.ordered(["x", "y", "z", "y"], by: ["y", "gone", "x"], title: { $0 }) == ["y", "x", "z", "y"], "minimized windows in the order said, the rest after")

        // Dragging in the dock: Finder stays first, an app goes among the dock's own, a folder or a file by the Trash.
        typealias P = DockRules.Place
        let row: [P] = [.finder, .own, .own, .line, .extra, .line, .kept, .kept, .other]
        expect(DockRules.room(row, folder: false) == 1...3 && DockRules.room(row, folder: true) == 6...8, "where an app and a folder can go")
        expect(DockRules.room([.finder, .extra, .line, .other], folder: false) == 1...1, "an app into a dock with none of its own: after Finder")
        expect(DockRules.room([.finder, .own, .line, .other, .other], folder: true) == 3...3, "the first folder: before the windows and the Trash")
        expect(DockRules.room([.finder, .own], folder: true) == 2...2, "with nothing by the Trash, and no Trash: at the end")
        let slot = 44.0
        expect(DockRules.isOut(inward: slot + 1, slot: slot) && !DockRules.isOut(inward: slot - 1, slot: slot), "out means past the glass by more than a slot")
        expect(DockRules.placed(["c"], before: "a", after: nil, in: ["a", "b", "c"]) == ["c", "a", "b"], "put before another")
        expect(DockRules.placed(["a"], before: nil, after: "c", in: ["a", "b", "c", "gone"]) == ["b", "c", "a", "gone"], "put last of what shows, before what doesn't")
        expect(DockRules.placed(["new"], before: nil, after: nil, in: []) == ["new"], "the first of all")
        expect(DockRules.placed(["x", "y"], before: "b", after: "a", in: ["a", "b"]) == ["a", "x", "y", "b"], "several dropped at once stay together, in order")
        expect(DockRules.placed(["b"], before: "d", after: "c", in: ["a", "b", "c", "d"]) == ["a", "c", "b", "d"], "one it had already moves there")
        // Put back: beside what it was beside, in the dock as it is by then.
        expect(DockRules.putBack(["b"], as: ["a", "b", "c"], into: ["a", "c"]) == ["a", "b", "c"], "put back where it was")
        expect(DockRules.putBack(["b"], as: ["a", "b", "c"], into: ["c", "new", "a"]) == ["b", "c", "new", "a"], "what was changed meanwhile stays")
        expect(DockRules.putBack(["c"], as: ["a", "c"], into: ["a", "new"]) == ["a", "c", "new"], "the last one, after the one before it")
        expect(DockRules.putBack(["b"], as: ["a", "b"], into: ["b", "a"]) == ["b", "a"], "back already")
        expect(DockRules.putBack(["b"], as: ["b"], into: []) == ["b"], "into an empty dock")
        expect(DockRules.onto(0.5) && !DockRules.onto(0.1) && !DockRules.onto(0.95), "over the middle of an icon is into it, by its edges beside it")

        // Dropped on the dock: what each thing is.
        let app = DockRules.dropped(path: "/Applications/Slack.app", web: nil, isDirectory: true)!
        let folder = DockRules.dropped(path: "/Users/x/Projects", web: nil, isDirectory: true)!
        let site = DockRules.dropped(path: nil, web: "https://example.com", isDirectory: false)!
        let document = DockRules.dropped(path: "/Users/x/a.pdf", web: nil, isDirectory: false)!
        expect(app == .app("/Applications/Slack.app") && folder == .folder("/Users/x/Projects") && site == .site("https://example.com")
               && document == .document("/Users/x/a.pdf"), "what each dropped thing is")

        // Windows kept clear of a dock at the bottom of a 1000-point screen, reaching 80 in.
        let screen = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        let tall = CGRect(x: 100, y: 200, width: 800, height: 760)   // ends at 960, past 920
        expect(DockRules.clear(tall, screen: screen, reach: 80, position: "bottom") == CGRect(x: 100, y: 200, width: 800, height: 720),
               "a window opened or resized into the strip is shortened")
        expect(DockRules.clear(tall, screen: screen, reach: 80, position: "bottom", moved: true) == CGRect(x: 100, y: 160, width: 800, height: 760),
               "one moved there at its own size is moved back up at that size")
        let huge = CGRect(x: 0, y: 40, width: 800, height: 940)
        expect(DockRules.clear(huge, screen: screen, reach: 80, position: "bottom", moved: true).height == 880,
               "one too tall to fit above the dock is shortened even when moved")
        expect(DockRules.clear(CGRect(x: 10, y: 0, width: 500, height: 500), screen: screen, reach: 70, position: "left", moved: true).minX == 70,
               "a side dock: moved out sideways")

        // Look after look: a window dragged into the strip at its size goes back up at that size and stays so; an
        // app that keeps its window taller than asked is asked once, then moved out at its size, and left there.
        let docks = [DockRules.ClearDock(screen: screen, reach: 80)]
        var ledger = DockRules.ClearLedger()
        let resting = CGRect(x: 100, y: 300, width: 800, height: 600)   // ends at 900, clear of 920
        _ = ledger.look([(number: 7, frame: resting)], alive: [7], docks: docks, on: true, position: "bottom")
        let dropped = resting.offsetBy(dx: 0, dy: 80)   // dragged down to end at 980
        let up = ledger.look([(number: 7, frame: dropped)], alive: [7], docks: docks, on: true, position: "bottom")
        expect(up.map(\.to) == [CGRect(x: 100, y: 320, width: 800, height: 600)], "dragged into the strip at its size: moved back up", "\(up)")
        ledger.landed(7, asked: up[0].to, at: up[0].to)
        let again = ledger.look([(number: 7, frame: up[0].to)], alive: [7], docks: docks, on: true, position: "bottom")
        expect(again.isEmpty, "and on the next look it stays as it is, never shortened back down", "\(again)")
        var stubborn = DockRules.ClearLedger()
        let opened = CGRect(x: 100, y: 300, width: 800, height: 700)   // ends at 1000; the app keeps it 700 tall
        let first = stubborn.look([(number: 3, frame: opened)], alive: [3], docks: docks, on: true, position: "bottom")
        stubborn.landed(3, asked: first[0].to, at: opened)
        let out = stubborn.look([(number: 3, frame: opened)], alive: [3], docks: docks, on: true, position: "bottom")
        expect(first.map(\.to.height) == [620] && out.map(\.to) == [CGRect(x: 100, y: 220, width: 800, height: 700)],
               "a window its app keeps taller than asked is moved out at its size", "\(first) \(out)")
        stubborn.landed(3, asked: out[0].to, at: out[0].to)
        let rest = (0..<3).flatMap { _ in stubborn.look([(number: 3, frame: out[0].to)], alive: [3], docks: docks, on: true, position: "bottom") }
        expect(rest.isEmpty, "and then left alone, never asked again look after look", "\(rest)")

        ruleSweeps()
        clearSequences()

        print("dock rules: \(passed) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }

    // MARK: Generated sets

    /// The rules for which apps show and where a dragged one can go, over generated inputs: a running app is listed once
    /// and only while it's running, every one with only every Desktop asked for, each keeps its slot for the session; what's
    /// dragged can go only among its own kind, and is saved exactly between what it was let go between.
    static func ruleSweeps() {
        var dice = Dice(state: 7)
        var problems: [String] = []
        for _ in 0..<5000 {
            let ids = (0..<dice.int(0...12)).map { "app\($0)" }
            let running = ids.map { id in
                DockRules.Running(id: id, windows: dice.int(0...3), here: dice.chance(0.5), minimized: dice.int(0...2), hidden: dice.chance(0.2))
            }.map { app -> DockRules.Running in
                var app = app
                if app.windows == 0 { app.here = false; app.minimized = 0 }   // (as the window list counts them)
                app.minimized = min(app.minimized, app.windows)
                return app
            }
            let kept = (0..<dice.int(0...8)).map { _ in "app\(dice.int(0...15))" }.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            for only in [false, true] {
                let shown = DockRules.others(running, kept: kept, thisDesktopOnly: only)
                if Set(shown).count != shown.count { problems.append("listed twice: \(shown)") }
                if !shown.allSatisfy(ids.contains) { problems.append("not running, listed: \(shown)") }
                if !only && shown.count != ids.count { problems.append("every Desktop, yet \(shown.count) of \(ids.count)") }
                let elsewhereOnly = running.filter { $0.windows > 0 && !$0.here && !$0.hidden && $0.minimized == 0 }.map(\.id)
                if only && (shown.contains { elsewhereOnly.contains($0) } || ids.count - elsewhereOnly.count != shown.count) {
                    problems.append("this Desktop only: \(shown) with \(elsewhereOnly) elsewhere")
                }
                let stayed = kept.filter(shown.contains)
                if Array(shown.prefix(stayed.count)) != stayed { problems.append("slots not kept: \(kept) → \(shown)") }
            }
            // A row as the dock has it, something of it dragged to a place it can go: the saved list then shows it there.
            let own = (0..<dice.int(0...8)).map { "o\($0)" }, extras = dice.int(0...3), folders = (0..<dice.int(0...4)).map { "f\($0)" }, trash = dice.chance(0.8)
            // (Some of what's saved doesn't show: an app that's gone with its disk.)
            let hidden = Set(own.filter { _ in dice.chance(0.2) })
            let shownOwn = own.filter { !hidden.contains($0) }
            var row: [(DockRules.Place, String?)] = [(.finder, nil)] + shownOwn.map { (.own, $0) }
            row += extras > 0 ? [(.line, nil)] + (0..<extras).map { _ in (.extra, nil) } : []
            if !folders.isEmpty || trash { row += [(.line, nil)] + folders.map { (.kept, $0) } + (trash ? [(.other, nil)] : []) }
            let isFolder = dice.chance(0.5), list = isFolder ? folders : own
            let moving = (isFolder ? folders : shownOwn).isEmpty || dice.chance(0.2) ? "new" : (isFolder ? folders : shownOwn)[dice.int(0...((isFolder ? folders : shownOwn).count - 1))]
            let rest = row.filter { $0.1 != moving || $0.1 == nil }
            let range = DockRules.room(rest.map(\.0), folder: isFolder)
            let at = dice.int(range)
            func beside(_ index: Int) -> String? { rest.indices.contains(index) && rest[index].0 == (isFolder ? .kept : .own) ? rest[index].1 : nil }
            let saved = DockRules.placed([moving], before: beside(at), after: beside(at - 1), in: list)
            if Set(saved) != Set(list + [moving]) || saved.count != Set(saved).count { problems.append("lost or doubled: \(list) → \(saved)") }
            let now = saved.filter { !hidden.contains($0) }
            var wanted = rest.map(\.1)
            wanted.insert(moving, at: at)
            if now != wanted.compactMap({ $0 }).filter({ isFolder ? !own.contains($0) : !folders.contains($0) }) { problems.append("\(moving) let go at \(at) of \(rest.map { $0.1 ?? "-" }): saved \(now)") }
        }
        expect(problems.isEmpty, "which apps show and where a dragged one goes hold over 5000 generated sets", problems.prefix(5).joined(separator: "\n  "))
    }

    // MARK: Windows kept clear of the dock, look after look

    /// A small generator that gives the same sequences every run.
    struct Dice {
        var state: UInt64
        mutating func next() -> UInt64 {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return state >> 33
        }
        mutating func int(_ range: ClosedRange<Int>) -> Int { range.lowerBound + Int(next() % UInt64(range.count)) }
        mutating func real(_ low: Double, _ high: Double) -> CGFloat { CGFloat(low + (high - low) * Double(next() % 10_000) / 10_000) }
        mutating func chance(_ p: Double) -> Bool { Double(next() % 10_000) / 10_000 < p }
    }

    /// The window `frame` keeps out of the dock's strip on `dock` (as far as its size lets it).
    static func reachesIn(_ frame: CGRect, _ dock: DockRules.ClearDock, _ position: String) -> Bool {
        switch position {
        case "left": frame.minX < dock.screen.minX + dock.reach - 2 && frame.maxX > dock.screen.minX + dock.reach
        case "right": frame.maxX > dock.screen.maxX - dock.reach + 2 && frame.minX < dock.screen.maxX - dock.reach
        default: frame.maxY > dock.screen.maxY - dock.reach + 2 && frame.minY < dock.screen.maxY - dock.reach
        }
    }

    /// The ledger driven the way the dock drives it, over generated screens, windows and people: looks at the windows
    /// (some a moment old, from before a move landed), moves that land later (or find the window moved meanwhile),
    /// apps that keep a minimum size, the person dragging a window into the strip at its size, resizing into it,
    /// opening and closing windows, the dock's reach changing and the setting going off and on. Whatever happened,
    /// once the person stops: Petal stops moving windows within a few looks; a window keeps clear of the strip where
    /// its size lets it; a window dragged in at its size goes back out at that size and is never shortened later; a
    /// window that was on its screen stays on it; the same settings give the same frames (nothing creeps); and with
    /// the setting off every window Petal touched is back at the person's frame.
    static func clearSequences() {
        var dice = Dice(state: 20261113)
        var problems: [String] = []
        let layouts: [[CGRect]] = [
            [CGRect(x: 0, y: 0, width: 1440, height: 900)],
            [CGRect(x: 0, y: 0, width: 1280, height: 800)],
            [CGRect(x: 0, y: 0, width: 1512, height: 982), CGRect(x: -1920, y: -100, width: 1920, height: 1080)],   // one to the left
            [CGRect(x: 0, y: 0, width: 1728, height: 1117), CGRect(x: 200, y: -1440, width: 2560, height: 1440)],   // one above
            [CGRect(x: 0, y: 0, width: 1024, height: 640), CGRect(x: 1024, y: 0, width: 1024, height: 640)],
        ]
        var runs = 0, steps = 0, moves = 0
        for run in 0..<1500 {
            runs += 1
            let screens = layouts[run % layouts.count]
            let position = ["bottom", "left", "right"][dice.int(0...2)]
            var reach = dice.real(40, 130)
            var on = true
            var fullScreen = Set<Int>()
            func docks() -> [DockRules.ClearDock] {
                screens.enumerated().map { DockRules.ClearDock(screen: $0.element, reach: reach, fullScreen: fullScreen.contains($0.offset)) }
            }
            // The app's own rule: never under its minimum size.
            var minimum: [UInt32: CGSize] = [:]
            var world: [UInt32: CGRect] = [:]
            // The person's own frame for each window (what giving back returns to), and whether it was dragged in at
            // its size.
            var person: [UInt32: CGRect] = [:]
            var draggedIn: Set<UInt32> = []
            var next: UInt32 = 1
            func apply(_ number: UInt32, _ frame: CGRect) -> CGRect {
                let least = minimum[number] ?? .zero
                return CGRect(x: frame.minX, y: frame.minY, width: max(frame.width, least.width), height: max(frame.height, least.height))
            }
            func open(into strip: Bool) {
                let screen = screens[dice.int(0...(screens.count - 1))]
                let least = dice.chance(0.4) ? CGSize(width: dice.real(200, 900), height: dice.real(150, 900)) : .zero
                var size = CGSize(width: dice.real(120, Double(screen.width)), height: dice.real(100, Double(screen.height - 30)))
                size = CGSize(width: max(size.width, min(least.width, screen.width)), height: max(size.height, min(least.height, screen.height - 30)))
                var origin = CGPoint(x: screen.minX + dice.real(0, Double(screen.width - size.width)),
                                     y: screen.minY + 30 + dice.real(0, Double(screen.height - 30 - size.height)))
                if strip {   // opened reaching into the strip, at the screen's far edge
                    switch position {
                    case "left": origin.x = screen.minX
                    case "right": origin.x = screen.maxX - size.width
                    default: origin.y = screen.maxY - size.height
                    }
                }
                let number = next
                next += 1
                minimum[number] = CGSize(width: min(least.width, size.width), height: min(least.height, size.height))
                world[number] = CGRect(origin: origin, size: size)
                person[number] = world[number]
            }
            for _ in 0..<dice.int(1...5) { open(into: dice.chance(0.5)) }
            var ledger = DockRules.ClearLedger()
            var pending: [DockRules.ClearLedger.Move] = []
            var old = world   // a look from a moment ago
            var lastSeen: [UInt32: CGRect] = [:]   // what the last look saw
            // Dragged at its size, until a look sees it: in the strip only where something is kept clear then.
            var awaiting: Set<UInt32> = []
            // (Dictionaries' order differs from run to run: picked from the numbers in order.)
            func pick() -> UInt32? { world.isEmpty ? nil : world.keys.sorted()[dice.int(0...(world.count - 1))] }
            func look(stale: Bool) {
                let seen = (stale ? old : world).sorted { $0.key < $1.key }.map { (number: $0.key, frame: $0.value) }
                old = world
                lastSeen = Dictionary(seen.map { ($0.number, $0.frame) }, uniquingKeysWith: { a, _ in a })
                if !stale {
                    for number in awaiting {
                        let frame = world[number] ?? .zero
                        let index = screens.firstIndex { $0.contains(CGPoint(x: frame.midX, y: frame.midY)) }
                        if on, let index, !fullScreen.contains(index) { draggedIn.insert(number) } else { draggedIn.remove(number) }
                    }
                    awaiting = []
                }
                pending += ledger.look(seen, alive: Set(world.keys), docks: docks(), on: on, position: position)
            }
            func land() {
                for move in pending {
                    moves += 1
                    // As Dock.swift does: only while the window is still where the look saw it.
                    if let now = world[move.number], now.equalTo(move.from, within: 4) {
                        let actual = apply(move.number, move.to)
                        world[move.number] = actual
                        lastSeen[move.number] = actual
                        ledger.landed(move.number, asked: move.to, at: actual)
                    } else {
                        ledger.landed(move.number, asked: move.to, at: nil)
                    }
                }
                pending = []
            }
            // What happens, in any order.
            for _ in 0..<dice.int(4...30) {
                steps += 1
                switch dice.int(0...11) {
                case 0...3: look(stale: dice.chance(0.25)); if dice.chance(0.7) { land() }
                case 4: land()
                case 5:   // dragged at its size, often into the strip
                    guard let number = pick(), let frame = world[number],
                          let screen = screens.first(where: { $0.contains(CGPoint(x: frame.midX, y: frame.midY)) }) else { break }
                    var moved = frame
                    if dice.chance(0.7) {
                        switch position {
                        case "left": moved.origin.x = screen.minX + dice.real(0, Double(reach) - 6)
                        case "right": moved.origin.x = screen.maxX - frame.width - dice.real(0, Double(reach) - 6)
                        default: moved.origin.y = screen.maxY - frame.height - dice.real(0, Double(reach) - 6)
                        }
                    } else {
                        moved.origin.x = screen.minX + dice.real(0, Double(max(0, screen.width - frame.width)))
                    }
                    // (A move of a few points, or to within a few points of a frame Petal just gave it, can't be told
                    // from Petal's own: a person's is more.)
                    guard screen.contains(moved.insetBy(dx: 1, dy: 1)) || !screen.contains(frame.insetBy(dx: 1, dy: 1)),
                          !moved.equalTo(frame, within: 6), !(ledger.cleared[number]?.knows(moved) ?? false) else { break }
                    world[number] = moved
                    person[number] = moved
                    // (Moved at its size, as a look can tell only from the frame the last look saw.)
                    draggedIn.remove(number)
                    if let last = lastSeen[number], abs(last.width - frame.width) < 1, abs(last.height - frame.height) < 1 { awaiting.insert(number) }
                    else { awaiting.remove(number) }
                case 6:   // resized, often into the strip
                    guard let number = pick(), var frame = world[number],
                          let screen = screens.first(where: { $0.contains(CGPoint(x: frame.midX, y: frame.midY)) }) else { break }
                    switch position {
                    case "left": frame = CGRect(x: screen.minX, y: frame.minY, width: frame.maxX - screen.minX, height: frame.height)
                    case "right": frame.size.width = screen.maxX - frame.minX
                    default: frame.size.height = screen.maxY - frame.minY
                    }
                    frame = apply(number, frame)
                    guard !frame.equalTo(world[number]!, within: 6), !(ledger.cleared[number]?.knows(frame) ?? false) else { break }
                    world[number] = frame
                    person[number] = frame
                    draggedIn.remove(number)
                    awaiting.remove(number)
                case 7: open(into: dice.chance(0.7))
                case 8:
                    if world.count > 1, let number = pick() {
                        world[number] = nil
                        person[number] = nil
                    }
                case 9: reach = dice.real(40, 130)
                case 10: on.toggle()
                default:
                    if dice.chance(0.5) { fullScreen.insert(dice.int(0...(screens.count - 1))) } else { fullScreen = [] }
                }
            }
            // The person stops. Petal settles within a few looks, some of them a moment old.
            func settle(_ what: String) -> Bool {
                for round in 0..<8 {
                    look(stale: round == 0 && dice.chance(0.5))
                    if pending.isEmpty && round >= 1 { return true }
                    land()
                }
                problems.append("run \(run) (\(position), \(what)): still moving windows after 8 looks")
                return false
            }
            guard settle("first") else { continue }
            let settled = world, wasOn = on
            for (number, frame) in world {
                guard let index = screens.firstIndex(where: { $0.contains(CGPoint(x: (person[number] ?? frame).midX, y: (person[number] ?? frame).midY)) })
                else { continue }
                let dock = docks()[index]
                let mine = person[number] ?? frame
                if !on || dock.fullScreen {
                    if !frame.equalTo(mine, within: 5) { problems.append("run \(run) (\(position)): with nothing to keep clear, \(mine) is at \(frame)") }
                    continue
                }
                let least = minimum[number] ?? .zero
                // Where the size the app keeps can't fit beside the strip, it may still reach in.
                let room: CGFloat = position == "bottom" ? dock.screen.height - dock.reach - 30 : dock.screen.width - dock.reach
                let need = position == "bottom" ? least.height : least.width
                if reachesIn(frame, dock, position) && need <= room - 1 {
                    problems.append("run \(run) (\(position)): \(mine) (at least \(least)) left in the strip at \(frame), reach \(dock.reach)")
                }
                if screens[index].contains(mine.insetBy(dx: 1, dy: 1)) && !screens[index].insetBy(dx: -1, dy: -1).contains(frame) {
                    problems.append("run \(run) (\(position)): \(mine) moved off its screen to \(frame)")
                }
                // Dragged in at its size: back out at that size where it fits, never shortened.
                let fits = (position == "bottom" ? mine.height : mine.width) <= room - 1
                if draggedIn.contains(number), fits, reachesIn(mine, dock, position),
                   abs(frame.width - mine.width) > 2 || abs(frame.height - mine.height) > 2 {
                    problems.append("run \(run) (\(position)): dragged in at \(mine.size), shortened to \(frame.size)")
                }
            }
            // Nothing creeps: looking again and again changes nothing.
            for _ in 0..<3 { look(stale: false); land() }
            if world != settled { problems.append("run \(run) (\(position)): frames crept after settling") }
            // The setting off: every window back at the person's frame.
            on = false
            guard settle("given back") else { continue }
            for (number, frame) in world where !frame.equalTo(person[number] ?? frame, within: 5) {
                problems.append("run \(run) (\(position)): not given back: \(person[number]!) is at \(frame)")
            }
            // And on again: the same frames as before.
            on = true
            guard settle("on again") else { continue }
            for (number, frame) in world where wasOn && settled[number].map({ !$0.equalTo(frame, within: 2) }) ?? false {
                problems.append("run \(run) (\(position)): on again, \(settled[number]!) became \(frame)")
            }
        }
        expect(problems.isEmpty, "windows kept clear of the dock settle, keep clear where they fit, never shrink step by step and come back (\(runs) runs, \(steps) steps, \(moves) moves)",
               problems.prefix(6).joined(separator: "\n  "))
    }
}
