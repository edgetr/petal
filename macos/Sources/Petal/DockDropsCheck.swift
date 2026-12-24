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

    /// "Replace" never loses what was there or what takes its place: not when that's inside it, nor when it can't be put
    /// there, nor when the Trash won't have the old one. (The Trash here is the check's own.)
    private static func replaces() -> Int {
        let files = FileManager.default, root = SettingsBench.scratch.appending(path: "replaced")
        let there = root.appending(path: "there"), old = there.appending(path: "Foo"), new = root.appending(path: "Foo"), gone = root.appending(path: "gone")
        defer { try? files.removeItem(at: root) }
        var problems: [String] = []
        /// A folder "Foo" with one file in it, named for which it is.
        func make(_ url: URL, _ name: String) {
            try? files.createDirectory(at: url, withIntermediateDirectories: true)
            try? Data(name.utf8).write(to: url.appending(path: name))
        }
        func what(_ url: URL) -> String { ((try? files.contentsOfDirectory(atPath: url.path)) ?? ["nothing"]).sorted().joined(separator: " ") }
        func expect(_ now: String, _ wanted: String, _ name: String) { if now != wanted { problems.append("\(name): \(now), not \(wanted)") } }
        for copying in [false, true] {
            func start() {
                try? files.removeItem(at: root)
                make(old, "old")
                make(new, "new")
                try? files.createDirectory(at: gone, withIntermediateDirectories: true)
            }
            let trash: (URL) throws -> Void = { try files.moveItem(at: $0, to: gone.appending(path: $0.lastPathComponent)) }
            let name = copying ? "copied" : "moved"
            start()
            do { if try DockDrops.replace(old, with: new, copying: copying, trash: trash) != nil { problems.append("\(name): the Trash refused") } } catch { problems.append("\(name): \(error)") }
            expect(what(old), "new", "\(name) in its place")
            expect(what(gone.appending(path: "Foo")), "old", "\(name), the old one in the Trash")
            expect(what(new), copying ? "new" : "nothing", "\(name), where it came from")
            // A Trash that refuses: the old one is beside it.
            start()
            let refused = try? DockDrops.replace(old, with: new, copying: copying) { _ in throw CocoaError(.fileWriteNoPermission) }
            if refused == nil { problems.append("\(name): the Trash refusing isn't said") }
            expect(what(there), "Foo Foo 2", "\(name), the Trash refusing")
            expect(what(there.appending(path: "Foo 2")), "old", "\(name), the Trash refusing, the old one")
            // A disk without one: for good, as in Finder.
            start()
            _ = try? DockDrops.replace(old, with: new, copying: copying) { _ in throw CocoaError(.featureUnsupported) }
            expect(what(there), "Foo", "\(name), no Trash")
            expect(what(old), "new", "\(name), no Trash, in its place")
            // Inside it, or not there: nothing changes.
            for (from, why) in [(old.appending(path: "Foo"), "from inside it"), (root.appending(path: "missing").appending(path: "Foo"), "that isn't there")] {
                start()
                if why == "from inside it" { make(from, "inner") }
                let before = what(old)
                var stopped = false
                do { _ = try DockDrops.replace(old, with: from, copying: copying, trash: trash) } catch { stopped = true }
                if !stopped { problems.append("\(name): replaced by one \(why)") }
                expect(what(there) + ": " + what(old), "Foo: " + before, "\(name), one \(why)")
            }
        }
        print("replace in a folder: \(problems.isEmpty ? "ok  " : "FAIL") neither what was there nor what takes its place is ever lost\(problems.isEmpty ? "" : "; " + problems.joined(separator: ", "))")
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
