import Foundation

// Checks DockMirror.swift and DockMetrics.swift: macOS's hidden Dock gets the same things as Petal's in the same order,
// what the person changes in it comes back to Petal's, and the two bars land on the same points. Run with
// macos/checks/run.sh.
@main
struct DockMirrorCheck {
    nonisolated(unsafe) static var failures = 0
    nonisolated(unsafe) static var passed = 0

    static func expect(_ ok: Bool, _ what: String, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1 } else { failures += 1; print("FAIL \(what) \(detail())") }
    }

    static func near(_ a: CGFloat, _ b: CGFloat, _ by: CGFloat = 0.02) -> Bool { abs(a - b) <= by }

    static func main() {
        mirror()
        metrics()
        layout()
        print(failures == 0 ? "ok: \(passed) dock mirror and measurement checks" : "\(failures) failed, \(passed) passed")
        exit(failures == 0 ? 0 : 1)
    }

    static func mirror() {
        typealias M = DockMirror
        let own: [M.Tile] = [
            ["GUID": 7, "tile-type": "file-tile", "tile-data": ["bundle-identifier": "com.apple.mail", "dock-extra": 1,
                                                               "file-data": ["_CFURLString": "file:///System/Applications/Mail.app/", "_CFURLStringType": 15]]],
            ["GUID": 8, "tile-type": "file-tile", "tile-data": ["file-data": ["_CFURLString": "file:///Applications/Old%20Thing.app/", "_CFURLStringType": 15]]],
        ]
        expect(M.apps(own) == ["com.apple.mail", "/Applications/Old Thing.app"], "an app with no identifier is known by where it is", "\(M.apps(own))")
        let tiles = M.tiles([.init(id: "com.apple.Notes", path: "/System/Applications/Notes.app", name: "Notes"),
                             .init(id: "https://github.com", path: nil, name: "github.com"),
                             .init(id: "com.apple.mail", path: "/System/Applications/Mail.app", name: "Mail"),
                             .init(id: "/Applications/Old Thing.app", path: "/Applications/Old Thing.app", name: "Old Thing")], known: own)
        expect(M.apps(tiles) == ["com.apple.Notes", "com.apple.mail", "/Applications/Old Thing.app"], "every app is there, in Petal's order", "\(M.apps(tiles))")
        expect(tiles[1]["tile-type"] as? String == "spacer-tile", "a website takes an empty tile, so what follows lines up")
        expect(tiles[2]["GUID"] as? Int == 7 && tiles[3]["GUID"] as? Int == 8, "a tile the Dock had stays as it was")
        expect(M.path(tiles[0]) == "/System/Applications/Notes.app", "a new tile points at the app", M.path(tiles[0]) ?? "none")
        expect(PropertyListSerialization.propertyList(tiles, isValidFor: .binary), "the tiles can be written as the Dock's settings")

        let folder: M.Tile = ["GUID": 9, "tile-type": "directory-tile", "tile-data": ["arrangement": 1, "displayas": 1, "showas": 3,
            "file-data": ["_CFURLString": "file:///Users/me/My%20Things/", "_CFURLStringType": 15]]]
        let others = M.tiles([.init(path: "/Users/me/Downloads", name: "Downloads", folder: true, view: nil),
                              .init(path: "/Users/me/My Things", name: "My Things", folder: true, view: nil),
                              .init(path: "/Users/me/a.pdf", name: "a.pdf", folder: false, view: nil)], known: [folder])
        let read = M.others(others)
        expect(read.map(\.path) == ["/Users/me/Downloads", "/Users/me/My Things", "/Users/me/a.pdf"], "folders and files, in order", "\(read.map(\.path))")
        expect(read[1].view == M.FolderView(sort: 1, display: 1, view: 3), "a folder keeps how the person had it show")
        expect(read[0].view == M.FolderView(sort: 2, display: 0, view: 0), "a new folder shows its files, newest first")
        expect(read[2].view == nil, "a file has no folder view")
        let changed = M.tiles([.init(path: "/Users/me/My Things", name: "My Things", folder: true, view: .init(sort: 5, display: 0, view: 2))], known: [folder])
        expect(M.others(changed)[0].view == M.FolderView(sort: 5, display: 0, view: 2), "a folder's view as Petal has it wins")
        expect(M.same(others, others) && !M.same([folder], changed), "the same tiles are the same, a changed view isn't")
        expect(M.FolderView(sort: 99, display: 7, view: -1) == M.FolderView(), "numbers macOS doesn't have become its defaults")

        // The person's changes in macOS's Dock.
        let mine = ["a", "https://x.com", "b", "gone", "c"], given = ["a", "b", "c"]
        expect(M.adopt(mine, before: given, after: given) == mine, "nothing changed, nothing moves")
        expect(M.adopt(mine, before: given, after: ["a", "c"]) == ["a", "https://x.com", "gone", "c"], "Remove from Dock takes one out", "\(M.adopt(mine, before: given, after: ["a", "c"]))")
        expect(M.adopt(mine, before: given, after: ["a", "b", "c", "d"]) == mine + ["d"], "Keep in Dock adds one", "\(M.adopt(mine, before: given, after: ["a", "b", "c", "d"]))")
        expect(M.adopt(mine, before: given, after: ["c", "a", "b"]) == ["c", "a", "https://x.com", "b", "gone"], "a new order is taken, websites staying by their neighbour",
               "\(M.adopt(mine, before: given, after: ["c", "a", "b"]))")
        expect(M.adopt(["https://x.com", "a"], before: ["a"], after: []) == ["https://x.com"], "the last app gone leaves the website")
        for seed in 0..<400 {   // whatever changes, nothing doubles and nothing of Petal's own is lost
            var random = SystemRandomNumberGenerator()
            let all = (0..<10).map { "app\($0)" }
            let before = all.filter { _ in Bool.random(using: &random) }.shuffled()
            let mine = (before + ["https://\(seed).com", "gone\(seed)"]).shuffled()
            let mineOrder = mine.filter(before.contains)
            let after = all.filter { _ in Bool.random(using: &random) }.shuffled()
            let result = M.adopt(mine, before: mineOrder, after: after)
            if mineOrder != after {
                expect(Set(result).count == result.count && result.filter { !$0.hasPrefix("https") && !$0.hasPrefix("gone") } == after
                       && result.contains("https://\(seed).com") && result.contains("gone\(seed)"), "adopting keeps everything once", "\(mine) \(after) \(result)")
            }
        }
        expect(M.autoHide(now: true, fromSettings: true) == false && M.autoHide(now: false, fromSettings: true) == false, "off in System Settings is off")
        expect(M.autoHide(now: true, fromSettings: false) == false && M.autoHide(now: false, fromSettings: false) == true, "⌥⌘D flips it")
        expect(M.amount(large: 72, tile: 48) == 0.5 && M.large(amount: 0.5, tile: 48) == 72, "magnification there and back")
        expect(M.amount(large: 128, tile: 16) == 1 && M.amount(large: 40, tile: 48) == 0.1, "magnification within what Petal has")
    }

    /// Against what macOS 27.3's Dock had on a 1920-point screen.
    static func metrics() {
        let small = DockMetrics(tile: 40), large = DockMetrics(tile: 60)
        expect(small.pitch == 42 && small.thickness == 54 && small.side == 3 && near(small.divider, 18.9), "a 40-point dock")
        expect(large.pitch == 64 && large.thickness == 80 && large.side == 8, "a 60-point dock")
        // 40 points: Finder, two apps, an empty tile, twelve more, a line, two folders and the Trash.
        let slots = Array(repeating: DockMetrics.Slot.tile, count: 14) + [.divider, .tile, .tile, .tile]
        let laid = small.lay(slots)
        expect(near(laid.length, 17 * 42 + 18.9), "its length", "\(laid.length)")
        expect(near(laid.spans[15].start, 14 * 42 + 18.9), "a slot past a line", "\(laid.spans[15].start)")
        // Asked for 128 points with 19 things in it: 92.84, as macOS makes it.
        let fitted = DockMetrics.fitted(128, count: 19, length: 1920)
        expect(near(fitted, 92.842), "too long, it shrinks to fit", "\(fitted)")
        expect(near(DockMetrics(tile: fitted).pitch, 96.842), "and its slots with it")
        expect(DockMetrics.fitted(40, count: 19, length: 1920) == 40, "one that fits stays")
        expect(DockMetrics.fitted(48, count: 300, length: 1920) == DockMetrics.smallest, "never under 16 points")
        for count in 1...120 {
            for wanted in stride(from: CGFloat(16), through: 128, by: 7) {
                let tile = DockMetrics.fitted(wanted, count: count, length: 1512)
                let total = DockMetrics(tile: tile).pitch * CGFloat(count)
                expect(tile <= wanted + 0.001 && (total <= 1512 - DockMetrics.margins + 0.01 || tile == DockMetrics.smallest), "it always fits", "\(count) \(wanted) \(tile)")
            }
        }
        // What macOS's Dock is asked for, so its icons are as large: the setting where it shrinks them by itself, and
        // the size here where Petal's own buttons take room too. What it then says isn't taken for the person's change.
        for (own, count) in [(0, 12), (0, 34), (3, 12), (3, 34), (3, 40)] {
            let tile = DockLayout.tile(40, padding: -1, own: own, cells: count, missing: 0, length: 1050)
            let asked = DockLayout.asked(40, tile: tile, cells: count, length: 1050)
            expect(near(DockMetrics.fitted(asked, count: count, length: 1050), tile), "its icons are as large as here", "\(own) \(count) \(tile) \(asked)")
            expect(own > 0 && tile < 40 ? asked == tile : asked == 40, "the person's size is what it's told where it can be", "\(own) \(count) \(asked)")
            expect(!DockMirror.resized(Double(asked.rounded(.down)), given: Double(asked)), "and rounded by it, it's still what it was given")
        }
        // A long dock with Petal's own buttons keeps the room macOS's Dock keeps at both ends of the screen.
        for (own, count) in [(1, 30), (3, 26), (3, 34), (3, 60)] {
            let metrics = DockMetrics(tile: DockLayout.tile(64, padding: -1, own: own, cells: count, missing: 0, length: 1920))
            let ids = (0..<own).map { "own\($0)" }
            let layout = DockLayout(metrics: metrics, position: "bottom", panel: CGSize(width: 1920, height: 120), gap: 5, own: ids, cells: (0..<count).map { .tile("a\($0)") })
            expect(layout.glass.minX >= DockMetrics.margins / 2 - metrics.side, "clear of the screen's edge", "\(own) \(count) \(layout.glass)")
        }
        expect(DockMirror.resized(41, given: 40) && DockMirror.resized(64, given: 26.53), "another size is the person's")
        // Petal's own buttons ahead of Finder, and no Trash: Finder still where macOS's Dock has it.
        for (before, after) in [(CGFloat(0), CGFloat(0)), (150, 0), (0, -42), (150, -42)] {
            let apple: CGFloat = 900, whole = apple + before + after
            let shift = DockMetrics.shift(apple: apple, before: before, whole: whole, length: 1920)
            expect(near((1920 - whole) / 2 + shift + before, (1920 - apple) / 2), "Finder stays put", "\(before) \(after)")
        }
        let full = DockMetrics.shift(apple: 1840, before: 60, whole: 1900, length: 1920)
        expect(abs(full) <= 6.01, "never off the screen", "\(full)")
    }

    /// The whole layout, on every edge.
    static func layout() {
        typealias L = DockLayout
        let row: [L.Cell] = [.tile("finder"), .tile("a"), .tile("b"), .divider("divider:others"), .tile("downloads"), .tile("trash")]
        let metrics = DockMetrics(tile: 48)
        for position in ["bottom", "left", "right"] {
            let panel = position == "bottom" ? CGSize(width: 1512, height: 120) : CGSize(width: 120, height: 900)
            let plain = L(metrics: metrics, position: position, panel: panel, gap: 5, own: [], cells: row)
            let own = L(metrics: metrics, position: position, panel: panel, gap: 5, own: ["claude", "add"], cells: row)
            let noTrash = L(metrics: metrics, position: position, panel: panel, gap: 5, own: [], cells: Array(row.dropLast()), missing: [.tile])
            for id in ["finder", "a", "b", "downloads"] {
                expect([own, noTrash].allSatisfy { near($0.slots[id]!.minX, plain.slots[id]!.minX) && near($0.slots[id]!.minY, plain.slots[id]!.minY) }, "\(position): \(id) never moves for Petal's own buttons or no Trash",
                       "\(String(describing: plain.slots[id])) \(String(describing: own.slots[id])) \(String(describing: noTrash.slots[id]))")
            }
            expect(own.slots["claude"].map { own.along($0.origin) < own.along(own.slots["finder"]!.origin) } == true, "\(position): Petal's own buttons come first")
            let edge = position == "bottom" ? panel.height - plain.glass.maxY : position == "left" ? plain.glass.minX : panel.width - plain.glass.maxX
            expect(near(edge, 5), "\(position): 5 points from the edge", "\(edge)")
            for layout in [plain, own, noTrash] {
                expect(layout.slots.values.allSatisfy { layout.glass.insetBy(dx: -0.01, dy: -0.01).contains($0) }, "\(position): everything is on the glass")
                let sorted = layout.slots.values.sorted { layout.along($0.origin) < layout.along($1.origin) }
                expect(zip(sorted, sorted.dropFirst()).allSatisfy { near(layout.along(CGPoint(x: $0.maxX, y: $0.maxY)), layout.along($1.origin)) }, "\(position): slot by slot, no gaps")
            }
            // Let go over the second app: between Finder and it, at its place; past the last, after it.
            let b = plain.slots["b"]!
            expect(plain.index(at: plain.along(CGPoint(x: b.midX, y: b.midY)), from: 1, through: 3) == 2, "\(position): dropped where it's let go")
            expect(plain.index(at: -50, from: 1, through: 3) == 1 && plain.index(at: 5000, from: 1, through: 3) == 3, "\(position): never outside its part")
        }
        expect(L.tile(48, padding: -1, own: 3, cells: 10, missing: 0, length: 1920) == 48, "it fits as asked")
        let crowded = L.tile(64, padding: -1, own: 3, cells: 27, missing: 0, length: 1920)
        let laid = L(metrics: DockMetrics(tile: crowded), position: "bottom", panel: CGSize(width: 1920, height: 100), gap: 5, own: ["1", "2", "3"], cells: (0..<27).map { .tile("t\($0)") })
        expect(laid.glass.minX >= 0 && laid.glass.maxX <= 1920, "with Petal's own buttons, all of it on the screen", "\(laid.glass)")
    }
}
