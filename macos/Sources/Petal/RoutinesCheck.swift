import AppKit

/// `Petal --routines-check [--ai]`: runs routines on throwaway folders in the temporary folder, without the rest of
/// Petal (no dock, no settings, nothing in ~/.config/petal): making one through Petal AI's tool, a dry run, tidying
/// what's there, putting it back, new files settling (a growing file, a Chrome and a Firefox download), a second,
/// pickier routine winning, the file-name patterns and times, links (a subfolder that is a link never filed into, a
/// link among the files left alone, a named folder that really is elsewhere), the card before a routine that opens
/// something or runs a Shortcut is saved, changed or run by hand (answered by the check; nothing is opened or run),
/// what open takes, routines saved when the Mac had modes (kept as written, never run), and routines written by hand
/// with a folder outside the home folder (never run). With --ai, sorting asks Claude Haiku (the person's own `claude`, a few quick calls); without,
/// it sorts by kind.
@MainActor
enum RoutinesCheck {
    static func run(ai: Bool) -> Never {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "petal-routines-check-\(getpid())").resolvingSymlinksInPath()
        let state = root.appending(path: "state"), inbox = root.appending(path: "Inbox")
        setenv("PETAL_ROUTINES", state.path, 1)
        try? fm.createDirectory(at: inbox, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        var failures = 0
        func check(_ ok: Bool, _ what: String) {
            print((ok ? "ok    " : "FAIL  ") + what)
            if !ok { failures += 1 }
        }
        @discardableResult
        func wait(_ seconds: Double, until done: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end {
                if done() { return true }
                RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            }
            return done()
        }
        func there(_ path: String) -> Bool { fm.fileExists(atPath: inbox.appending(path: path).path) }
        func write(_ name: String, _ bytes: Int) { fm.createFile(atPath: inbox.appending(path: name).path, contents: Data(repeating: 65, count: bytes)) }
        func top() -> [String] { Routines.files(in: inbox).map(\.lastPathComponent).sorted() }
        func tool(_ name: String, _ args: [String: Any], _ routines: Routines) -> [String: Any] {
            var reply: [String: Any]?
            routines.handle(name, args, { reply = ($0 as? [String: Any]) ?? ["result": $0] }, { reply = ["error": $0] })
            wait(ai ? 120 : 15) { reply != nil }
            return reply ?? ["error": "no answer"]
        }

        // Pure parts.
        check(Routines.pattern("Screenshot 2026-11-06 at 10.22.33.png") == "screenshot #-#-# at #.#.#.png", "name pattern: screenshots")
        check(Routines.pattern("invoice_ACME_1234 (1).pdf") == "invoice_acme_#.pdf", "name pattern: copies of an invoice")
        check(Routines.pattern("1234.pdf") == "1234.pdf", "name pattern: too little left keeps the name")
        check(Routines.kind(of: URL(fileURLWithPath: "/x/a.HEIC")) == "Images" && Routines.kind(of: URL(fileURLWithPath: "/x/a.dmg")) == "Installers"
              && Routines.kind(of: URL(fileURLWithPath: "/x/a.zip")) == "Archives", "kinds without AI")
        check(Routines.folderName("../Receipts/2026", among: ["receipts"]) == "Receipts 2026"
              && Routines.folderName("receipts", among: ["Receipts"]) == "Receipts" && Routines.folderName(NSNull(), among: []) == nil, "folder names made safe")
        check(!Routines.allowed(URL(fileURLWithPath: NSHomeDirectory())) && !Routines.allowed(URL(fileURLWithPath: NSHomeDirectory() + "/Library/Caches"))
              && !Routines.allowed(URL(fileURLWithPath: NSHomeDirectory() + "/library/LaunchAgents"))
              && Routines.allowed(URL(fileURLWithPath: NSHomeDirectory() + "/Downloads")) && !Routines.allowed(URL(fileURLWithPath: "/etc")), "only folders in home")
        var at = Routines.Trigger()
        at.on = "time"; at.at = "18:00"; at.days = [1, 2, 3, 4, 5]
        let monday = Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 18, minute: 10))!
        check(Routines.due(at, now: monday, last: nil) && !Routines.due(at, now: monday, last: monday.addingTimeInterval(-60))
              && !Routines.due(at, now: monday.addingTimeInterval(-3600), last: nil) && !Routines.due(at, now: monday.addingTimeInterval(5 * 86400), last: nil),
              "times: due once after its time, on its days")

        // A run can still put files back even when forty newer events push it out of the first list.
        let opened = Routines.Entry(id: "opened", routine: "1", name: "Planner", text: "Opened", at: monday, moves: [], made: [])
        var moved = Routines.Entry(id: "moved", routine: "2", name: "Tidy", text: "Moved", at: monday,
                                   moves: [.init(from: "a", to: "b")], made: [])
        let history = Array(repeating: opened, count: 40) + [moved]
        check(RoutineLog.entries(history, onlyMoves: false).count == 40 && RoutineLog.entries(history, onlyMoves: true) == [moved],
              "history filters moves before taking the latest forty runs")
        moved.undone = true
        check(RoutineLog.entries([moved], onlyMoves: true).isEmpty, "a move already put back leaves the filter")

        // Files there before the routine.
        write("old photo.png", 300)
        write("notes.txt", 120)
        write("Invoice 2291.pdf", 500)
        let routines = Routines()
        routines.standalone = true
        if ai { routines.quickCall = quickClaude }
        var started = false
        routines.start { started = true }
        wait(5) { started }

        let saved = tool("petal_routine_save", ["words": "Keep this inbox tidy", "trigger": ["on": "file", "folder": inbox.path],
                                                "actions": [["do": "sort", "by": ai ? "ai" : "kind"]]], routines)
        let id = (saved["saved"] as? [String: Any])?["id"] as? String ?? ""
        check(!id.isEmpty && saved["filesThereNow"] as? Int == 3, "saved through the tool, sees the 3 files there: \(saved["does"] ?? saved)")
        check(tool("petal_routine_save", ["words": "x", "trigger": ["on": "file", "folder": "/"], "actions": [["do": "sort"]]], routines)["error"] != nil,
              "refuses a folder outside the home folder")

        let dry = tool("petal_routine_run", ["id": id, "dryRun": true], routines)
        check(dry["wouldMove"] as? Int == 3 && top().count == 3, "dry run moves nothing: \(dry["into"] ?? dry)")
        let ran = tool("petal_routine_run", ["id": id], routines)
        check(ran["moved"] as? Int == 3 && top().isEmpty, "tidies what's there: \(ran["into"] ?? ran)")
        if !ai { check(there("Images/old photo.png") && there("PDFs/Invoice 2291.pdf") && there("Documents/notes.txt"), "by kind: Images, PDFs, Documents") }
        var back: [String]?
        routines.undo { back = $0 }
        wait(5) { back != nil }
        check(back?.count == 3 && top().count == 3, "put back: \(top())")
        RunLoop.main.run(until: Date().addingTimeInterval(5))
        check(top().count == 3 && routines.log.count == 1, "what's put back stays put, not sorted again")
        check(!there("Images") && !there("PDFs") && !there("Documents"), "folders it made are gone again once empty")

        // A pickier routine: PDFs with "receipt" in the name go to Receipts.
        let receipts = tool("petal_routine_save", ["words": "File receipts under Receipts", "name": "Receipts",
                                                   "trigger": ["on": "file", "folder": inbox.path, "types": ["pdf"], "named": ["receipt"]],
                                                   "actions": [["do": "move", "to": "Receipts"]]], routines)
        check(receipts["error"] == nil, "a second routine on the same folder: \(receipts["does"] ?? receipts)")
        RunLoop.main.run(until: Date().addingTimeInterval(1))   // its watcher starts

        // New files: one written in three parts, a Chrome download, a Firefox download, a receipt.
        let shot = "Screenshot 2026-11-06 at 10.00.00.png"
        fm.createFile(atPath: inbox.appending(path: shot).path, contents: Data(repeating: 1, count: 100))
        for _ in 0..<2 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            if let handle = try? FileHandle(forWritingTo: inbox.appending(path: shot)) { handle.seekToEndOfFile(); handle.write(Data(repeating: 2, count: 100)); try? handle.close() }
        }
        write("movie.mp4.crdownload", 400)
        write("song.mp3", 0)
        write("song.mp3.part", 200)
        write("receipt-4411.pdf", 300)
        let shotLanded = { () -> URL? in
            let found = fm.enumerator(at: inbox, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.first { $0.lastPathComponent == shot }
            return found?.deletingLastPathComponent().lastPathComponent == "Inbox" ? nil : found
        }
        wait(ai ? 90 : 15) { shotLanded() != nil && there("Receipts/receipt-4411.pdf") }
        let landed = shotLanded()
        check(landed != nil && (try? landed!.resourceValues(forKeys: [.fileSizeKey]).fileSize) == 300,
              "a file still being written moves once whole: \(landed.map { $0.deletingLastPathComponent().lastPathComponent } ?? "not moved")")
        check(there("Receipts/receipt-4411.pdf"), "the pickier routine takes the receipt")
        check(there("movie.mp4.crdownload") && there("song.mp3") && there("song.mp3.part"), "downloads under way stay put")
        try? fm.moveItem(at: inbox.appending(path: "movie.mp4.crdownload"), to: inbox.appending(path: "movie.mp4"))
        try? fm.removeItem(at: inbox.appending(path: "song.mp3"))
        try? fm.moveItem(at: inbox.appending(path: "song.mp3.part"), to: inbox.appending(path: "song.mp3"))
        wait(ai ? 90 : 15) { !there("movie.mp4") && !there("song.mp3") }
        check(!there("movie.mp4") && !there("song.mp3"), "finished downloads move: " + (ai ? "\(Routines.survey(inbox).map(\.name))" : "\(there("Videos/movie.mp4") && there("Audio/song.mp3"))"))

        // A file named like one sorted before goes where that one went, without asking again.
        let shot2 = "Screenshot 2026-11-07 at 09.30.12.png"
        write(shot2, 200)
        let folder = landed?.deletingLastPathComponent().lastPathComponent ?? "?"
        wait(15) { there("\(folder)/\(shot2)") }
        check(there("\(folder)/\(shot2)"), "a file named like an earlier one joins it in \(folder)")

        // Putting the latest back: it stays put, not sorted again.
        let latest = routines.log.first { $0.canUndo }
        var returned: [String]?
        routines.undo { returned = $0 }
        wait(5) { returned != nil }
        let name = latest.flatMap { $0.moves.first }.map { URL(fileURLWithPath: $0.from).lastPathComponent } ?? "?"
        RunLoop.main.run(until: Date().addingTimeInterval(5))
        check(returned?.count == 1 && there(name), "put back “\(name)”, and it stays put")
        let listed = tool("petal_routines", [:], routines)
        check((listed["routines"] as? [Any])?.count == 2 && ((listed["history"] as? [Any])?.count ?? 0) >= 4, "lists routines and what they did")
        print(routines.log.map { "  \($0.undone ? "(put back) " : "")\($0.text)" }.joined(separator: "\n"))
        _ = tool("petal_routine_delete", ["id": id], routines)
        check(routines.list.count == 1, "deletes one")

        // With no AI, a routine in the person's own words keeps its rules: what it learned before, and the rest
        // waits where it is (never kind folders it wasn't asked for).
        if !ai {
            let words = root.appending(path: "Words")
            try? fm.createDirectory(at: words, withIntermediateDirectories: true)
            fm.createFile(atPath: words.appending(path: "invoice 77.pdf").path, contents: Data(repeating: 65, count: 100))
            fm.createFile(atPath: words.appending(path: "random.png").path, contents: Data(repeating: 65, count: 100))
            let made = tool("petal_routine_save", ["words": "File invoices under Receipts; leave the rest", "trigger": ["on": "file", "folder": words.path],
                                                  "actions": [["do": "sort", "by": "ai"]]], routines)
            let wid = (made["saved"] as? [String: Any])?["id"] as? String ?? ""
            routines.learn(wid, [Routines.pattern("invoice 77.pdf"): "Receipts"])
            let sorted = tool("petal_routine_run", ["id": wid], routines)
            let inWords = { (path: String) in fm.fileExists(atPath: words.appending(path: path).path) }
            check(inWords("Receipts/invoice 77.pdf") && inWords("random.png") && !inWords("Images") && sorted["waitingForAI"] as? Int == 1,
                  "no AI: learned answers first, the rest waits for the AI: \(sorted)")

            // A changed rule forgets what it learned: the invoice isn't sent to Receipts again without asking.
            fm.createFile(atPath: words.appending(path: "invoice 78.pdf").path, contents: Data(repeating: 65, count: 100))
            _ = tool("petal_routine_save", ["id": wid, "words": "File invoices under Taxes; leave the rest"], routines)
            let after = tool("petal_routine_run", ["id": wid], routines)
            check(inWords("invoice 78.pdf") && after["waitingForAI"] as? Int == 2, "a changed rule asks again: \(after)")

            // Each file action is planned when the run gets to it: a file that arrives after the dry run (an
            // export) is sorted too.
            let later = root.appending(path: "Later")
            try? fm.createDirectory(at: later, withIntermediateDirectories: true)
            fm.createFile(atPath: later.appending(path: "a.png").path, contents: Data(repeating: 65, count: 100))
            let byKind = tool("petal_routine_save", ["words": "Sort by kind", "trigger": ["on": "time", "at": "03:00"],
                                                    "actions": [["do": "sort", "by": "kind", "folder": later.path]]], routines)
            let kid = (byKind["saved"] as? [String: Any])?["id"] as? String ?? ""
            let shown = tool("petal_routine_run", ["id": kid, "dryRun": true], routines)
            fm.createFile(atPath: later.appending(path: "b.pdf").path, contents: Data(repeating: 65, count: 100))
            let done = tool("petal_routine_run", ["id": kid], routines)
            let inLater = { (path: String) in fm.fileExists(atPath: later.appending(path: path).path) }
            check(shown["wouldMove"] as? Int == 1 && done["moved"] as? Int == 2 && inLater("Images/a.png") && inLater("PDFs/b.pdf"),
                  "planned when it runs, not from the dry run: \(done)")
            _ = tool("petal_routine_delete", ["id": kid], routines)
            _ = tool("petal_routine_delete", ["id": wid], routines)
        }
        // Links. A subfolder Petal would file into that is a link is never followed, wherever it leads; the rest of
        // the folder is still tidied.
        let links = root.appending(path: "Links"), elsewhere = root.appending(path: "Elsewhere")
        try? fm.createDirectory(at: links, withIntermediateDirectories: true)
        try? fm.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let inLinks = { (path: String) in fm.fileExists(atPath: links.appending(path: path).path) }
        let isLink = { (url: URL) in (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true }
        try? fm.createSymbolicLink(atPath: links.appending(path: "Images").path, withDestinationPath: elsewhere.path)
        fm.createFile(atPath: links.appending(path: "a.png").path, contents: Data(repeating: 65, count: 100))
        fm.createFile(atPath: links.appending(path: "b.pdf").path, contents: Data(repeating: 65, count: 100))
        let linked = tool("petal_routine_save", ["words": "Sort these by kind", "trigger": ["on": "file", "folder": links.path],
                                                 "actions": [["do": "sort", "by": "kind"]]], routines)
        let lid = (linked["saved"] as? [String: Any])?["id"] as? String ?? ""
        let sortedLinks = tool("petal_routine_run", ["id": lid], routines)
        check(inLinks("a.png") && ((try? fm.contentsOfDirectory(atPath: elsewhere.path)) ?? ["?"]).isEmpty && inLinks("PDFs/b.pdf"),
              "a kind folder that is a link is never filed into; the rest is tidied: \(sortedLinks)")
        // A link that arrives among the files is left where it is: the files that arrive after it are sorted, it isn't.
        RunLoop.main.run(until: Date().addingTimeInterval(1))   // its watcher starts
        try? fm.createSymbolicLink(atPath: links.appending(path: "c.txt").path, withDestinationPath: links.appending(path: "PDFs/b.pdf").path)
        fm.createFile(atPath: links.appending(path: "d.pdf").path, contents: Data(repeating: 65, count: 100))
        wait(15) { inLinks("PDFs/d.pdf") }
        fm.createFile(atPath: links.appending(path: "e.pdf").path, contents: Data(repeating: 65, count: 100))
        wait(15) { inLinks("PDFs/e.pdf") }
        check(inLinks("PDFs/d.pdf") && inLinks("PDFs/e.pdf") && isLink(links.appending(path: "c.txt")) && !inLinks("Documents"),
              "a link among the files that arrive is left where it is")
        _ = tool("petal_routine_delete", ["id": lid], routines)
        // The folder a routine names may be a link, but only to somewhere routines file into: one that really is a
        // hidden folder gets nothing.
        let kept2 = root.appending(path: ".kept/Filed"), filing = root.appending(path: "Filing")
        try? fm.createDirectory(at: kept2, withIntermediateDirectories: true)
        try? fm.createDirectory(at: filing, withIntermediateDirectories: true)
        try? fm.createSymbolicLink(atPath: root.appending(path: "Filed").path, withDestinationPath: kept2.path)
        try? fm.createSymbolicLink(atPath: root.appending(path: "Shelf").path, withDestinationPath: elsewhere.path)
        fm.createFile(atPath: filing.appending(path: "f.pdf").path, contents: Data(repeating: 65, count: 100))
        let hiding = tool("petal_routine_save", ["words": "File these away", "trigger": ["on": "time", "at": "03:00"],
                                                 "actions": [["do": "move", "folder": filing.path, "to": root.appending(path: "Filed").path]]], routines)
        let hid = (hiding["saved"] as? [String: Any])?["id"] as? String ?? ""
        let hidden = tool("petal_routine_run", ["id": hid], routines)
        check(fm.fileExists(atPath: filing.appending(path: "f.pdf").path) && ((try? fm.contentsOfDirectory(atPath: kept2.path)) ?? ["?"]).isEmpty,
              "a named folder that really is a hidden one gets nothing: \(hidden)")
        _ = tool("petal_routine_save", ["id": hid, "words": "File these on the shelf",
                                        "actions": [["do": "move", "folder": filing.path, "to": root.appending(path: "Shelf").path]]], routines)
        let shelved = tool("petal_routine_run", ["id": hid], routines)
        check(fm.fileExists(atPath: elsewhere.appending(path: "f.pdf").path) && shelved["moved"] as? Int == 1,
              "a named folder that is a link to a folder routines may use still works: \(shelved)")
        _ = tool("petal_routine_delete", ["id": hid], routines)
        // A routine that opens something or runs a Shortcut asks the person first, when Petal AI saves or changes it
        // and when it's run by hand (the card is answered here in the person's place; nothing is opened or run in
        // this check).
        var asked: [(kind: String, title: String, detail: String)] = []
        var answer = false
        routines.answering = { kind, title, detail in
            asked.append((kind, title, detail))
            return answer
        }
        let before = routines.list.count
        let morning: [String: Any] = ["words": "Send my report and open the plan every morning", "name": "Morning", "trigger": ["on": "time", "at": "09:00"],
                                      "actions": [["do": "shortcut", "name": "Send Weekly Report"], ["do": "open", "apps": ["https://example.com/plan"]]]]
        let declined = tool("petal_routine_save", morning, routines)
        check(asked.count == 1 && asked.first?.kind == "routine" && asked.first?.title.contains("Morning") == true
              && asked.first?.detail.contains("Send Weekly Report") == true && asked.first?.detail.contains("example.com") == true,
              "saving a routine that runs a Shortcut and opens something asks first, saying what it does: \(asked.first.map { "\($0.title) \($0.detail)" } ?? "not asked")")
        check(declined["declined"] != nil && declined["saved"] == nil && routines.list.count == before, "Don't: nothing is saved")
        answer = true
        let allowed = tool("petal_routine_save", morning, routines)
        let oid = (allowed["saved"] as? [String: Any])?["id"] as? String ?? ""
        check(asked.count == 2 && !oid.isEmpty && routines.list.count == before + 1, "Allow: it's saved")
        _ = tool("petal_routine_save", ["id": oid, "name": "Mornings"], routines)
        _ = tool("petal_routine_save", ["id": oid, "on": false], routines)
        check(asked.count == 2 && routines.list.first { $0.id == oid }?.name == "Mornings" && routines.list.first { $0.id == oid }?.on == false,
              "a new name, or turning it off, isn't asked again")
        _ = tool("petal_routine_save", ["id": oid, "on": true], routines)
        check(asked.count == 3 && asked.last?.title.contains("Change") == true, "turning it back on asks")
        answer = false
        let unchanged = tool("petal_routine_save", ["id": oid, "actions": [["do": "open", "apps": ["https://example.org/other"]]]], routines)
        check(asked.count == 4 && unchanged["declined"] != nil && routines.list.first { $0.id == oid }?.actions.count == 2, "changing what it opens asks again; Don't keeps it as it was")
        let notRun = tool("petal_routine_run", ["id": oid], routines)
        check(asked.count == 5 && asked.last?.title.contains("Run") == true && notRun["declined"] != nil && notRun["ran"] == nil, "running it by hand asks; Don't: it doesn't run")
        answer = true
        let didRun = tool("petal_routine_run", ["id": oid], routines)
        check(asked.count == 6 && didRun["ran"] != nil, "Allow: it runs")
        let wouldDo = tool("petal_routine_run", ["id": oid, "dryRun": true], routines)
        check(asked.count == 6 && wouldDo["wouldDo"] != nil, "a dry run does nothing, so it isn't asked")
        let hides = tool("petal_routine_save", ["words": "Hide Mail at ten", "trigger": ["on": "time", "at": "10:00"], "actions": [["do": "hide", "apps": ["Mail"]]]], routines)
        let hideID = (hides["saved"] as? [String: Any])?["id"] as? String ?? ""
        _ = tool("petal_routine_run", ["id": hideID], routines)
        check(asked.count == 6 && !hideID.isEmpty, "a routine that opens nothing and runs no Shortcut is never asked about")
        // What open takes: apps, web addresses and documents. A script, a program or another kind of address is
        // refused when the routine is saved.
        let starter = root.appending(path: "Start.command"), plan = root.appending(path: "Plan.pdf")
        fm.createFile(atPath: starter.path, contents: Data("#!/bin/sh\necho hi\n".utf8))
        fm.createFile(atPath: plan.path, contents: Data("%PDF-1.4\n%%EOF\n".utf8))
        let opening = { (item: String) -> [String: Any] in
            tool("petal_routine_save", ["words": "Open it at eleven", "trigger": ["on": "time", "at": "11:00"], "actions": [["do": "open", "apps": [item]]]], routines)
        }
        let script = opening(starter.path), link = opening("shortcuts://run-shortcut?name=Send%20Weekly%20Report"), mail = opening("mailto:someone@example.com")
        check(script["error"] != nil && link["error"] != nil && mail["error"] != nil && asked.count == 6,
              "open refuses a script and addresses that aren't web addresses, before anything is asked: \(script["error"] ?? script)")
        let document = opening(plan.path)
        check(document["saved"] != nil && asked.count == 7, "open takes a document by its path")
        for made in [oid, hideID, (document["saved"] as? [String: Any])?["id"] as? String ?? ""] { _ = tool("petal_routine_delete", ["id": made], routines) }
        // One that opens something, written into routines.json by hand (not through Petal AI's tool): kept off, in
        // the file too, until the person says yes on the card; with a yes it's on.
        Routines.flush()
        // At a time twelve hours away: never due while the check runs, so nothing is ever opened.
        let never = String(format: "%02d:00", (Calendar.current.component(.hour, from: Date()) + 12) % 24)
        func handWrite(on: Bool) {
            var all = (Config.parse(Routines.file)?["routines"] as? [[String: Any]]) ?? []
            all.removeAll { $0["id"] as? String == "byhand" }
            all.append(["id": "byhand", "name": "By hand", "words": "open the plan at nine", "on": on, "lastResult": "",
                        "trigger": ["on": "time", "at": never], "actions": [["do": "open", "apps": ["https://example.com/plan"]]]])
            Config.writeObject(["routines": all], to: Routines.file)
            routines.readFile()
        }
        // What the deletions above handed back to the main thread taken in first: the file as Petal last wrote it.
        wait(1) { false }
        let handAsked = asked.count
        answer = false
        handWrite(on: true)
        wait(15) { asked.count > handAsked && routines.list.contains { $0.id == "byhand" } }
        Routines.flush()
        let onDisk = ((Config.parse(Routines.file)?["routines"] as? [[String: Any]]) ?? []).first { $0["id"] as? String == "byhand" }
        check(asked.count == handAsked + 1 && asked.last?.title.contains("routines.json") == true
              && routines.list.first { $0.id == "byhand" }?.on == false && onDisk?["on"] as? Bool == false,
              "a routine that opens something, added to routines.json by hand, stays off (there too) and asks: \(asked.count - handAsked) card(s), \(asked.last?.title ?? "not asked")")
        answer = true
        wait(1) { false }
        handWrite(on: true)
        wait(15) { routines.list.first { $0.id == "byhand" }?.on == true }
        check(asked.count == handAsked + 2 && routines.list.first { $0.id == "byhand" }?.on == true, "turned on there again and allowed: it's on")
        _ = tool("petal_routine_delete", ["id": "byhand"], routines)
        routines.answering = nil
        Routines.flush()
        check(fm.fileExists(atPath: Routines.file.path) && Routines.file.path.hasPrefix(state.path), "kept in the test's own folder")
        routines.stop()

        // Routines saved when the Mac had modes (started by one, or switching to one): listed, never run, and
        // written back as they were.
        let old = root.appending(path: "Old")
        try? fm.createDirectory(at: old, withIntermediateDirectories: true)
        let entered: [String: Any] = ["id": "m1", "name": "Tidy in Social", "words": "when I go to Social, tidy this", "on": true, "lastResult": "",
                                      "trigger": ["on": "mode", "mode": "social"], "actions": [["do": "sort", "by": "kind", "folder": old.path, "into": ""]]]
        let switches: [String: Any] = ["id": "m2", "name": "Design files", "words": "sort these and switch to Design", "on": true, "lastResult": "",
                                       "trigger": ["on": "file", "folder": old.path, "types": [String](), "named": [String]()],
                                       "actions": [["do": "mode", "mode": "design"], ["do": "sort", "by": "kind", "folder": "", "into": ""]]]
        Config.writeObject(["routines": [entered, switches]], to: Routines.file)
        let kept = Routines()
        kept.standalone = true
        var keptStarted = false
        kept.start { keptStarted = true }
        wait(5) { keptStarted }
        check(kept.list.map(\.id) == ["m1", "m2"] && kept.list.allSatisfy(\.usesModes), "routines that used modes are still listed")
        let told = (tool("petal_routines", [:], kept)["routines"] as? [[String: Any]]) ?? []
        check(told.count == 2 && told.allSatisfy { ($0["skipped"] as? String)?.contains("modes") == true }, "each says it's skipped, and why")
        fm.createFile(atPath: old.appending(path: "left alone.png").path, contents: Data(repeating: 65, count: 100))
        check(tool("petal_routine_run", ["id": "m1"], kept)["error"] != nil && tool("petal_routine_run", ["id": "m2", "dryRun": true], kept)["error"] != nil,
              "running one by hand is refused")
        RunLoop.main.run(until: Date().addingTimeInterval(6))   // long past a new file settling
        check(fm.fileExists(atPath: old.appending(path: "left alone.png").path) && kept.log.count == routines.log.count, "a file landing starts neither: nothing moved")
        check(tool("petal_routine_save", ["words": "x", "trigger": ["on": "mode", "mode": "social"], "actions": [["do": "hide", "apps": ["Mail"]]]], kept)["error"] != nil
              && tool("petal_routine_save", ["words": "x", "trigger": ["on": "time", "at": "09:00"], "actions": [["do": "mode", "mode": "design"]]], kept)["error"] != nil,
              "a new routine can't start with a mode or switch to one")
        // Another routine saved beside them writes the file again: theirs come back as they were written.
        _ = tool("petal_routine_save", ["words": "Hide Mail at nine", "trigger": ["on": "time", "at": "09:00"], "actions": [["do": "hide", "apps": ["Mail"]]]], kept)
        Routines.flush()
        let written = (Config.parse(Routines.file)?["routines"] as? [[String: Any]]) ?? []
        check(written.count == 3 && (written.first { $0["id"] as? String == "m1" }?["trigger"] as? NSDictionary) == (entered["trigger"] as? NSDictionary)
              && ((written.first { $0["id"] as? String == "m2" }?["actions"] as? [NSDictionary])?.first) == (["do": "mode", "mode": "design"] as NSDictionary),
              "and they're written back as they were")
        kept.stop()

        // Routines written into routines.json by hand with a folder routines don't tidy (outside the home folder):
        // listed, each saying why, never run and never read, as one saved through the tool could never be.
        let nowhere = "/System/petal-routines-check"
        let outward: [String: Any] = ["id": "o1", "name": "Out", "words": "move these out", "on": true, "lastResult": "",
                                      "trigger": ["on": "time", "at": "03:00", "days": [Int]()],
                                      "actions": [["do": "move", "folder": old.path, "to": nowhere]]]
        let inward: [String: Any] = ["id": "o2", "name": "In", "words": "bring those in", "on": true, "lastResult": "",
                                     "trigger": ["on": "file", "folder": "/System/Library", "types": [String](), "named": [String]()],
                                     "actions": [["do": "move", "folder": "", "to": old.path]]]
        let fine: [String: Any] = ["id": "o3", "name": "Fine", "words": "sort these", "on": true, "lastResult": "",
                                   "trigger": ["on": "time", "at": "03:00", "days": [Int]()],
                                   "actions": [["do": "sort", "by": "kind", "folder": old.path, "into": ""]]]
        Config.writeObject(["routines": [outward, inward, fine]], to: Routines.file)
        let bounds = Routines()
        bounds.standalone = true
        var boundsStarted = false
        bounds.start { boundsStarted = true }
        wait(5) { boundsStarted }
        let listedBounds = (tool("petal_routines", [:], bounds)["routines"] as? [[String: Any]]) ?? []
        let skips = Dictionary(uniqueKeysWithValues: listedBounds.map { ($0["id"] as? String ?? "", $0["skipped"] as? String ?? "") })
        check(listedBounds.count == 3 && skips["o1"]?.contains("doesn’t run") == true && skips["o2"]?.contains("doesn’t run") == true && skips["o3"] == "",
              "routines with a folder outside the home folder are listed, each saying it doesn't run: \(skips)")
        check(Routines.outOfBounds(bounds.list[0]) && Routines.outOfBounds(bounds.list[1]) && !Routines.outOfBounds(bounds.list[2]),
              "by the same rule a saved routine's folders go by")
        let outRun = tool("petal_routine_run", ["id": "o1"], bounds), outDry = tool("petal_routine_run", ["id": "o1", "dryRun": true], bounds)
        let inDry = tool("petal_routine_run", ["id": "o2", "dryRun": true], bounds)
        check(outRun["error"] != nil && outDry["error"] != nil && inDry["error"] != nil && fm.fileExists(atPath: old.appending(path: "left alone.png").path)
              && !fm.fileExists(atPath: nowhere), "running one by hand is refused, and nothing is listed or moved: \(outRun)")
        let fineRun = tool("petal_routine_run", ["id": "o3"], bounds)
        check(fineRun["moved"] as? Int == 1 && fm.fileExists(atPath: old.appending(path: "Images/left alone.png").path), "the one in bounds beside them still runs: \(fineRun)")
        bounds.stop()
        print(failures == 0 ? "routines: all good" : "routines: \(failures) failed")
        try? fm.removeItem(at: root)
        exit(failures == 0 ? 0 : 1)
    }

    /// Claude Haiku through the person's own `claude`, as Brain asks it.
    static func quickClaude(_ prompt: String, _ key: String, _ done: @escaping ([String: Any]?) -> Void) {
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map { "\($0)/claude" } + [NSHomeDirectory() + "/.local/bin/claude"]
        guard let path = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else { return done(nil) }
        DispatchQueue.global().async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = Provider.claude.quickArguments
            let input = Pipe(), output = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            var answer: [String: Any]?
            if (try? process.run()) != nil {
                try? input.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
                try? input.fileHandleForWriting.close()
                let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") {
                    answer = try? JSONSerialization.jsonObject(with: Data(text[start...end].utf8)) as? [String: Any]
                }
            }
            print("  AI: \(answer.map { "\($0)" } ?? "no answer")")
            DispatchQueue.main.async { done(answer) }
        }
    }
}
