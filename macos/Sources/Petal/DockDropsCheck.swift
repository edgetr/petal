import AppKit

/// `Petal --bench-dock`'s drop step: what a drag over the dock holds is weighed from its URLs alone, never from the
/// disk on the main thread (`DockDrops`). One line, "ok" or "FAIL"; the number of failures is returned.
@MainActor
enum DockDropsCheck {
    static func run() -> Int {
        var problems: [String] = []
        // Said by the URL alone: these paths don't exist, so a read of the disk would say otherwise.
        let missing = "/petal-check-\(getpid())/nowhere"
        let said = DockDrops.items([URL(fileURLWithPath: missing + "/Folder", isDirectory: true),
                                    URL(fileURLWithPath: missing + "/Slack.app", isDirectory: true),
                                    URL(fileURLWithPath: missing + "/Notes.pdf", isDirectory: false),
                                    URL(string: "https://example.com/page")!])
        let expected: [DockRules.Dropped] = [.folder(missing + "/Folder"), .app(missing + "/Slack.app"), .document(missing + "/Notes.pdf"),
                                             .site("https://example.com/page")]
        if said != expected { problems.append("weighed \(said)") }
        // A mail link or another app's link dragged from a page or a message is no website shortcut; a web address is.
        let links = ["mailto:someone@example.com", "mailto:someone@example.com?subject=Hi", "tel:+1.555.0100", "slack://open",
                     "someone@example.com", "ftp://files.example.com/a"].compactMap { URL(string: $0) }
        let taken = DockDrops.items(links)
        if !taken.isEmpty { problems.append("links taken as sites: \(taken)") }
        let sites = DockDrops.items([URL(string: "http://example.com")!, URL(string: "https://example.com/a?b=c")!])
        if sites != [.site("http://example.com"), .site("https://example.com/a?b=c")] { problems.append("addresses \(sites)") }
        // A real folder whose URL doesn't say it's one: a document at first, a folder once it was looked at off the
        // main thread.
        let folder = SettingsBench.scratch.appending(path: "dropped-folder")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bare = URL(fileURLWithPath: folder.path, isDirectory: false)
        let first = DockDrops.items([bare])
        let deadline = Date().addingTimeInterval(5)
        var later = first
        while Date() < deadline, later == first {
            RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            later = DockDrops.items([bare])
        }
        if first != [.document(folder.path)] { problems.append("first \(first)") }
        if later != [.folder(folder.path)] { problems.append("later \(later)") }
        // Weighing a drag of 200 items takes no time worth noticing.
        let many = (0..<200).map { URL(fileURLWithPath: missing + "/\($0)/", isDirectory: true) }
        let start = DispatchTime.now().uptimeNanoseconds
        for _ in 0..<10 { _ = DockDrops.items(many) }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 / 10
        print(String(format: "drops: %@ weighed from their URLs (200 items in %.2f ms)%@", problems.isEmpty ? "ok  " : "FAIL", ms,
                     problems.isEmpty ? "" : "; " + problems.joined(separator: ", ")))
        return (problems.isEmpty ? 0 : 1) + replaces() + searchStacks()
    }

    /// "Replace" never loses what was there: not when what's put there is inside it, nor when it can't be put there.
    private static func replaces() -> Int {
        let files = FileManager.default, root = SettingsBench.scratch.appending(path: "replaced"), old = root.appending(path: "Foo"), inside = old.appending(path: "Foo")
        try? files.createDirectory(at: inside, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        var problems: [String] = []
        for (what, url) in [("what's inside it", inside), ("what isn't there", root.appending(path: "gone").appending(path: "Foo"))] {
            for copying in [false, true] {
                if (try? DockDrops.replace(old, with: url, copying: copying)) != nil { problems.append("replaced by \(what)") }
                if !files.fileExists(atPath: inside.path) { problems.append("gone, to be replaced by \(what)") }
            }
        }
        if (try? files.contentsOfDirectory(atPath: root.path)) != ["Foo"] { problems.append("something was left beside it") }
        print("replace in a folder: \(problems.isEmpty ? "ok  " : "FAIL") what was there stays when the new one can't take its place\(problems.isEmpty ? "" : "; " + problems.joined(separator: ", "))")
        return problems.isEmpty ? 0 : 1
    }

    /// The "+" search knows a stack by the folder it shows, worked out off the main thread: a row drawn before that's
    /// in reads "+ Stack", and once it's in, the stack reads as added; a change of the setting is worked out again.
    private static func searchStacks() -> Int {
        let config = PetalApp.shared.config
        let was = config.strings("stackFolders")
        defer { config.set("stackFolders", was) }
        let folder = SettingsBench.scratch.appending(path: "stack-folder")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        config.set("stackFolders", [folder.path])
        let search = AppSearch()
        let row = AppSearch.Result(id: "folder:" + folder.path, name: folder.lastPathComponent, isFolder: true, path: folder.path)
        var problems: [String] = []
        if search.added(row) { problems.append("added before it was worked out") }
        func waitFor(_ wanted: Bool) -> Bool {
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                if search.added(row) == wanted { return true }
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            return false
        }
        if !waitFor(true) { problems.append("never seen as added") }
        config.set("stackFolders", [String]())
        if !waitFor(false) { problems.append("still added once the setting dropped it") }
        print("search stacks: \(problems.isEmpty ? "ok  " : "FAIL") worked out off the main thread\(problems.isEmpty ? "" : "; " + problems.joined(separator: ", "))")
        return problems.isEmpty ? 0 : 1
    }
}
