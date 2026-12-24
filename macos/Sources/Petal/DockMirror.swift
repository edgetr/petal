import Foundation

/// macOS's own Dock, hidden behind Petal's, holds the same things in the same order: its menus, stacks and its bar in
/// Mission Control then line up with Petal's icons, and what the person changes in one of them ("Keep in Dock", a
/// folder's "Sort by") reaches Petal's dock. What its tiles say and how a change in them is taken, as rules without
/// AppKit (checked by checks/DockMirrorCheck.swift); SystemDock.swift reads and writes the Dock's settings.
enum DockMirror {
    typealias Tile = [String: Any]

    /// One of Petal's apps, as macOS's Dock needs it. `path` nil: a website, or an app that isn't on this Mac, which
    /// gets an empty tile so everything after it still lines up.
    struct App: Equatable {
        var id: String
        var path: String?
        var name: String
    }

    /// A folder or file on the dock's other side. `path` in full.
    struct Other: Equatable {
        var path: String
        var name: String
        var folder: Bool
        var view: FolderView?
    }

    /// How a folder shows, as its menu sets it ("Sort by", "Display as", "View content as"), in the Dock's numbers.
    struct FolderView: Equatable {
        /// 1 name, 2 date added, 3 date modified, 4 date created, 5 kind.
        var sort = 2
        /// 0 its files in a pile, 1 the folder.
        var display = 0
        /// 0 automatic, 1 fan, 2 grid, 3 list.
        var view = 0

        var dictionary: [String: Int] { ["sort": sort, "display": display, "view": view] }

        init(sort: Int = 2, display: Int = 0, view: Int = 0) {
            self.sort = (1...5).contains(sort) ? sort : 2
            self.display = display == 1 ? 1 : 0
            self.view = (0...3).contains(view) ? view : 0
        }

        init(_ dictionary: [String: Any]) {
            self.init(sort: dictionary["sort"] as? Int ?? 2, display: dictionary["display"] as? Int ?? 0, view: dictionary["view"] as? Int ?? 0)
        }

        init(tile data: [String: Any]) {
            self.init(sort: data["arrangement"] as? Int ?? 2, display: data["displayas"] as? Int ?? 0, view: data["showas"] as? Int ?? 0)
        }
    }

    // MARK: Reading tiles

    static func data(_ tile: Tile) -> [String: Any] { tile["tile-data"] as? [String: Any] ?? [:] }

    /// Where a tile points, without a trailing slash.
    static func path(_ tile: Tile) -> String? {
        guard let file = data(tile)["file-data"] as? [String: Any], let text = file["_CFURLString"] as? String, !text.isEmpty else { return nil }
        let path: String
        if text.hasPrefix("/") { path = text } else {
            guard let url = URL(string: text), url.isFileURL else { return nil }
            path = url.path(percentEncoded: false)
        }
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }

    /// The app a tile is: its bundle identifier, or where it is when it has none.
    static func app(_ tile: Tile) -> String? {
        if let id = data(tile)["bundle-identifier"] as? String, !id.isEmpty { return id }
        guard let path = path(tile), path.lowercased().hasSuffix(".app") else { return nil }
        return path
    }

    static func apps(_ tiles: [Tile]) -> [String] {
        tiles.compactMap(app).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// The folders and files, in order, with how each folder shows.
    static func others(_ tiles: [Tile]) -> [(path: String, view: FolderView?)] {
        tiles.compactMap { tile in
            path(tile).map { ($0, tile["tile-type"] as? String == "directory-tile" ? FolderView(tile: data(tile)) : nil) }
        }
    }

    // MARK: Writing tiles

    /// `apps` as the Dock's tiles. One the Dock already had (`known`: the person's own, what's there now) keeps its
    /// tile as it was.
    static func tiles(_ apps: [App], known: [Tile]) -> [Tile] {
        apps.map { app in
            if let tile = known.first(where: { Self.app($0) == app.id || (app.path != nil && path($0) == app.path) }) { return tile }
            guard let path = app.path else { return ["tile-data": [String: Any](), "tile-type": "spacer-tile"] }
            var data: [String: Any] = ["file-data": place(path, folder: true), "file-label": app.name, "file-type": 41]
            if !app.id.hasPrefix("/") { data["bundle-identifier"] = app.id }
            return ["tile-data": data, "tile-type": "file-tile"]
        }
    }

    static func tiles(_ others: [Other], known: [Tile]) -> [Tile] {
        others.map { other in
            var tile = known.first { path($0) == other.path } ?? (other.folder
                ? ["tile-data": ["file-data": place(other.path, folder: true), "file-label": other.name, "file-type": 2], "tile-type": "directory-tile"]
                : ["tile-data": ["file-data": place(other.path, folder: false), "file-label": other.name], "tile-type": "file-tile"])
            if other.folder {
                let view = other.view ?? (tile["tile-data"].flatMap { ($0 as? [String: Any])?["arrangement"] } != nil ? FolderView(tile: data(tile)) : FolderView())
                var data = data(tile)
                data["arrangement"] = view.sort
                data["displayas"] = view.display
                data["showas"] = view.view
                tile["tile-data"] = data
            }
            return tile
        }
    }

    private static func place(_ path: String, folder: Bool) -> [String: Any] {
        ["_CFURLString": URL(fileURLWithPath: path, isDirectory: folder).absoluteString, "_CFURLStringType": 15]
    }

    /// Two lists of tiles that show the same things the same way: nothing for the Dock to be told.
    static func same(_ a: [Tile], _ b: [Tile]) -> Bool {
        func gist(_ tiles: [Tile]) -> [String] {
            tiles.map { tile in
                let kind = tile["tile-type"] as? String ?? ""
                let view = kind == "directory-tile" ? FolderView(tile: data(tile)) : nil
                return "\(kind)|\(app(tile) ?? path(tile) ?? "")|\(view.map { "\($0.sort)\($0.display)\($0.view)" } ?? "")"
            }
        }
        return gist(a) == gist(b)
    }

    // MARK: Taking the person's change

    /// Petal's list (`mine`) after the person changed macOS's Dock from `before` (what Petal gave it) to `after`: what
    /// went from it goes, what's new comes in where it is there, and its order is taken. What only Petal's dock has (a
    /// website, an app that isn't on this Mac) stays beside the one it followed.
    static func adopt(_ mine: [String], before: [String], after: [String]) -> [String] {
        guard before != after else { return mine }
        var result = after.filter { !before.contains($0) || mine.contains($0) }
        var last: String?
        for id in mine {
            if before.contains(id) {
                if result.contains(id) { last = id }
                continue
            }
            guard !result.contains(id) else { last = id; continue }
            let index = last.flatMap { result.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
            result.insert(id, at: index)
            last = id
        }
        return result
    }

    // MARK: Auto-hide, turned off outside Petal

    /// macOS's Dock always has its hiding on while Petal is the dock. Turned off, that was the person, meaning the dock
    /// they see: from System Settings ("Automatically hide and show the Dock", always shown on there), Petal's goes
    /// off; from ⌥⌘D, which flips it, Petal's flips.
    static func autoHide(now: Bool, fromSettings: Bool) -> Bool { fromSettings ? false : !now }

    /// The Dock's size says something else than it was given: the person changed it. (It writes what it's given in whole
    /// points: less than one is only that.)
    static func resized(_ now: Double, given: Double) -> Bool { abs(now - given) >= 1 }

    /// Magnification as Petal keeps it (how much an icon grows, 0.1 to 1) from the Dock's own large size, and back.
    static func amount(large: Double, tile: Double) -> Double {
        guard tile > 0 else { return 0.5 }
        return min(1, max(0.1, ((large / tile - 1) * 100).rounded() / 100))
    }

    static func large(amount: Double, tile: Double) -> Double { min(128, (tile * (1 + amount)).rounded()) }
}
