import AppKit
import PDFKit
import SwiftUI

/// `Petal --snapshot`'s viewer: made-up documents drawn here (nothing of the person's is read), with made-up notes
/// in the margin, as the sketch's Viewer scene has them: a PDF with margin notes and highlights, a slide deck with
/// notes per slide, and versions on copies under the document.
extension Snapshot {
    @MainActor static func viewer(app: PetalApp, folder: String) {
        let root = FileManager.default.temporaryDirectory.appending(path: "petal-snapshot-notes")
        let day = Date().addingTimeInterval(-86400)
        let blue = "#007aff", green = "#62ba46", purple = "#a550a7"
        let books = [Notebook(name: "Inbox", folder: root.appending(path: "Inbox"), color: blue, cover: nil, count: 2),
                     Notebook(name: "Reading", folder: root.appending(path: "Reading"), color: green, cover: nil, count: 2),
                     Notebook(name: "Team", folder: root.appending(path: "Team"), color: purple, cover: nil, count: 3)]
        let size = ViewerLook.size

        // A PDF: notes lined up with their passages, a dashed line to each highlight.
        let pdf = ViewerModel(url: URL(fileURLWithPath: "/Users/someone/Documents/Field guide.pdf"), kind: .pdf)
        pdf.preview(pages: (0..<6).map { samplePage($0) }, current: 0)
        // Made-up places, nothing on disk to resolve: taken as on the file by their path (snapshots only).
        let pdfPath = pdf.url.path
        pdf.previewOnFile = { $0.path == pdfPath }
        func file(_ model: ViewerModel, page: Int? = nil, slide: Int? = nil, bounds: [Double]? = nil, quote: String = "") -> NoteStick {
            var stick = NoteStick(kind: .file)
            stick.path = model.url.path
            stick.page = page
            stick.slide = slide
            stick.bounds = bounds
            stick.quote = quote
            return stick
        }
        var first = NoteFile(id: "V1", created: day, body: "Check this against last year's numbers before the review.\n- [ ] Ask for the source table")
        first.places = [file(pdf, page: 1, bounds: [72, 560, 300, 16], quote: "Growth held steady through the second half")]
        var second = NoteFile(id: "V2", created: day, body: "Good summary to quote in the intro")
        second.places = [file(pdf, page: 1, bounds: [72, 380, 260, 16], quote: "Three changes made the difference")]
        var whole = NoteFile(id: "V3", created: day, body: "Read before Thursday")
        whole.places = [file(pdf)]
        let notesPDF = [PaperNote(file: first, url: root.appending(path: "Reading/Numbers.md"), notebook: "Reading"),
                        PaperNote(file: second, url: root.appending(path: "Reading/Intro.md"), notebook: "Reading"),
                        PaperNote(file: whole, url: root.appending(path: "Inbox/Thursday.md"), notebook: "Inbox")]
        app.paper.store.preview(notesPDF, notebooks: books)
        // The passages as the viewer finds them again by their words on the page drawn above.
        pdf.preview(pages: (0..<6).map { samplePage($0) }, current: 0,
                    passages: [notesPDF[0].key: .found(page: 0, bounds: CGRect(x: 72, y: 558, width: 300, height: 16), lines: [CGRect(x: 72, y: 558, width: 300, height: 16)]),
                               notesPDF[1].key: .found(page: 0, bounds: CGRect(x: 72, y: 378, width: 260, height: 16), lines: [CGRect(x: 72, y: 378, width: 260, height: 16)])])
        pdf.openKey = notesPDF[0].key
        pdf.heights = [notesPDF[0].key: 214, notesPDF[1].key: PaperLook.folded, notesPDF[2].key: PaperLook.folded]
        lay(pdf, size: size, strip: false)
        write(render(AnyView(ViewerView(model: pdf)), app: app, size: size), name: "viewer-pdf", folder: folder)

        // A slide deck through Quick Look: notes per slide, the one shown open.
        let deck = ViewerModel(url: URL(fileURLWithPath: "/Users/someone/Documents/Quarterly plan.pptx"), kind: .quickLook(.slide))
        deck.preview(pages: (0..<9).map { sampleSlide($0) }, current: 2, app: "PowerPoint")
        let deckPath = deck.url.path
        deck.previewOnFile = { $0.path == deckPath }
        var three = NoteFile(id: "D1", created: day, body: "Make the title shorter and give the chart room\n> Two versions are below the slide, made on copies.")
        three.places = [file(deck, slide: 3)]
        var five = NoteFile(id: "D2", created: day, body: "The chart still has last quarter's figures")
        five.places = [file(deck, slide: 5)]
        var seven = NoteFile(id: "D3", created: day, body: "Swap in the new screenshot")
        seven.places = [file(deck, slide: 7)]
        let notesDeck = [PaperNote(file: three, url: root.appending(path: "Team/Slide three.md"), notebook: "Team"),
                         PaperNote(file: five, url: root.appending(path: "Team/Chart.md"), notebook: "Team"),
                         PaperNote(file: seven, url: root.appending(path: "Team/Screenshot.md"), notebook: "Team")]
        app.paper.store.preview(notesDeck, notebooks: books)
        deck.openKey = notesDeck[0].key
        deck.heights = [notesDeck[0].key: 190, notesDeck[1].key: PaperLook.folded, notesDeck[2].key: PaperLook.folded]
        lay(deck, size: size, strip: false)
        write(render(AnyView(ViewerView(model: deck)), app: app, size: size), name: "viewer-slides", folder: folder)

        // Versions on copies under the slide, each with Use this.
        let set = ViewerVersionSet(id: "sample", asker: "snapshot", folder: root, versions: [
            ViewerVersion(id: "v1", label: "Short title", url: root.appending(path: "Quarterly plan (Short title).pptx"), thumb: sampleSlide(2, title: "Plan: faster")),
            ViewerVersion(id: "v2", label: "With figures", url: root.appending(path: "Quarterly plan (With figures).pptx"), thumb: sampleSlide(2, title: "Plan: five wins in a row", dark: true)),
        ])
        set.base = deck.loadedBase
        set.viewer = deck
        deck.versions = set
        lay(deck, size: size, strip: true)
        write(render(AnyView(ViewerView(model: deck)), app: app, size: size), name: "viewer-versions", folder: folder)
    }

    /// Where the snapshot's pages, highlights and page tops are (PDFKit's view draws nothing in a snapshot): the same
    /// layout ViewerPagesPicture draws.
    @MainActor private static func lay(_ model: ViewerModel, size: CGSize, strip: Bool) {
        let origin = CGPoint(x: ViewerLook.rail, y: ViewerLook.bar)
        let area = CGSize(width: size.width - ViewerLook.rail - ViewerLook.margin, height: size.height - ViewerLook.bar - (strip ? 170 : 0))
        let frames = ViewerSnapshotPages.frames(model, area: area).mapValues { $0.offsetBy(dx: origin.x, dy: origin.y) }
        model.documentFrame = CGRect(origin: origin, size: area)
        model.pageTops = frames.mapValues(\.minY)
        var highlights: [String: CGRect] = [:]
        for (paper, place) in model.notes {
            let spot = model.spot(paper, place)
            guard let index = spot.page, let frame = frames[index], let b = spot.bounds else { continue }
            let scale = frame.width / 612
            highlights[paper.key] = CGRect(x: frame.minX + b.minX * scale, y: frame.minY + (792 - b.maxY) * scale, width: b.width * scale, height: b.height * scale)
        }
        model.highlights = highlights
        model.highlightLines = highlights.mapValues { [$0] }
    }

    /// A made-up page of a report: a heading and lines of grey "text", with the passages the notes are on in dark.
    static func samplePage(_ index: Int) -> NSImage {
        NSImage(size: NSSize(width: 1224, height: 1584), flipped: true) { rect in
            NSColor.white.setFill()
            rect.fill()
            let scale: CGFloat = 2
            let ink = NSColor(white: 0.12, alpha: 1)
            let title = index == 0 ? "Field guide" : "Part \(index + 1)"
            (title as NSString).draw(at: NSPoint(x: 72 * scale, y: 72 * scale), withAttributes: [.font: NSFont.systemFont(ofSize: 22 * scale, weight: .bold), .foregroundColor: ink])
            var y: CGFloat = 130
            var row = 0
            while y < 740 {
                if index == 0, y >= 216, y < 236 {
                    ("Growth held steady through the second half" as NSString).draw(at: NSPoint(x: 72 * scale, y: 218 * scale), withAttributes: [.font: NSFont.systemFont(ofSize: 11 * scale), .foregroundColor: ink])
                } else if index == 0, y >= 396, y < 416 {
                    ("Three changes made the difference" as NSString).draw(at: NSPoint(x: 72 * scale, y: 398 * scale), withAttributes: [.font: NSFont.systemFont(ofSize: 11 * scale), .foregroundColor: ink])
                } else {
                    NSColor(white: 0.9, alpha: 1).setFill()
                    let width: CGFloat = row % 5 == 4 ? 260 : 468 - CGFloat((row * 37) % 60)
                    NSBezierPath(roundedRect: NSRect(x: 72 * scale, y: (y + 4) * scale, width: width * scale, height: 7 * scale), xRadius: 6, yRadius: 6).fill()
                }
                y += row % 6 == 5 ? 30 : 18
                row += 1
            }
            return true
        }
    }

    /// A made-up slide: a title, a line under it and a bar chart in the Mac's accent color.
    static func sampleSlide(_ index: Int, title: String? = nil, dark: Bool = false) -> NSImage {
        NSImage(size: NSSize(width: 1280, height: 720), flipped: true) { rect in
            (dark ? NSColor(white: 0.07, alpha: 1) : NSColor.white).setFill()
            rect.fill()
            let ink = dark ? NSColor.white : NSColor(white: 0.07, alpha: 1)
            let titles = ["Quarterly plan", "Where we are", "Plan: faster everywhere", "What we heard", "The numbers", "Next quarter", "Screens", "Team", "Thank you"]
            ((title ?? titles[index % titles.count]) as NSString).draw(at: NSPoint(x: 80, y: 68), withAttributes: [.font: NSFont.systemFont(ofSize: 52, weight: .bold), .foregroundColor: ink])
            ("Slide \(index + 1)" as NSString).draw(at: NSPoint(x: 80, y: 140), withAttributes: [.font: NSFont.systemFont(ofSize: 28), .foregroundColor: NSColor(white: 0.45, alpha: 1)])
            for bar in 0..<5 {
                (bar < 3 ? NSColor.controlAccentColor : NSColor(srgbRed: 0.79, green: 0.79, blue: 0.81, alpha: 1)).setFill()
                let height = CGFloat(120 + bar * 80 + (index * 23) % 40)
                NSBezierPath(roundedRect: NSRect(x: 100 + CGFloat(bar) * 200, y: 640 - height, width: 120, height: height), xRadius: 8, yRadius: 8).fill()
            }
            return true
        }
    }
}

/// `Petal --viewer-check [<file>…] [--out <folder>]` (given no file, it makes its own: ViewerSamples): the viewer's loading as the window does it, without showing
/// anything: each file checked (ViewerPath), read off the main thread, its pages exported through Quick Look where
/// it isn't a PDF, and for a PDF its notes written as comments into a copy beside it (made-up notes). Then, on
/// throwaway copies in a folder of its own: a comment write refused when the PDF changed under it (into a copy and
/// into the original) and when its asker hung up; a Quick Look export cleaned up when its result is dropped; a
/// preview with a remote picture loading nothing from the network (and, without the rule list, a request seen, so
/// the check means something); and an off-screen viewer window (a selection, a passage found again by its words
/// whatever coordinates it was saved with, its highlight on them, its paper lined up, the margin and pages in step).
/// Run it on throwaway files only: it writes beside a PDF it's given.
@MainActor
enum ViewerCheck {
    static func run(_ arguments: [String]) {
        Headless.on = true
        VaultStore.standIn([])
        // Versions' copies in a throwaway root of the check's own (never a folder a running Petal keeps), set
        // before anything opens the store.
        let versionsRoot = FileManager.default.temporaryDirectory.appending(path: "petal-viewer-versions-\(UUID().uuidString)")
        ViewerVersionStore.location = versionsRoot
        // Someone's work from a removed set of versions goes to a throwaway "Trash", never the person's.
        let trashed = FileManager.default.temporaryDirectory.appending(path: "petal-viewer-trash-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: trashed, withIntermediateDirectories: true)
        Self.trashed = trashed
        ViewerVersionStore.trash = { url in
            (try? FileManager.default.moveItem(at: url, to: trashed.appending(path: UUID().uuidString + "-" + url.lastPathComponent))) != nil
        }
        // The throwaway files (the samples, the checks' own folders) stand outside the real home folder: one folder
        // above both stands in for it (the path rule's own checks point it at their folders).
        ViewerPath.home = "/private"
        var files: [String] = []
        var out: String?
        var words = arguments.drop { $0 != "--viewer-check" }.dropFirst().makeIterator()
        while let word = words.next() {
            if word == "--out" { out = words.next() } else { files.append(word) }
        }
        // Given no files, it makes its own (ViewerSamples: a PDF, a Word document, a deck), in a folder that goes
        // with the run.
        var samples: URL?
        if files.isEmpty {
            let folder = scratch()
            guard let made = ViewerSamples.make(in: folder) else { exit(1) }
            files = [made.pdf.path, made.document.path, made.deck.path]
            samples = folder
        }
        var failed = false
        for file in files {
            var done = false
            check(file, out: out) { ok in
                failed = failed || !ok
                done = true
            }
            wait(90) { done }
            if !done { print("\(file): timed out"); failed = true }
        }
        if let pdf = files.first(where: { ViewerKind.of($0) == .pdf }), case .success(let url) = ViewerPath.check(pdf) {
            let app = PetalApp()
            // A note's file renamed or given an id reaches the viewer's margins as in the app (the rest of the desk
            // isn't started here).
            app.paper.hookStore()
            failed = !writes(url) || failed
            failed = !places(url, app: app) || failed
            failed = !opening(url, app: app) || failed
            failed = !answers(url, app: app) || failed
            failed = !versions(url, app: app) || failed
            failed = !sixth(url, app: app) || failed
            failed = !seventh(url, app: app) || failed
            failed = !eighth(url, app: app) || failed
            failed = !ninth(url, app: app) || failed
            failed = !tenth(url, app: app) || failed
            failed = !eleventh(url, app: app) || failed
            failed = !twelfth(url, app: app) || failed
            failed = !thirteenth(url, app: app) || failed
            failed = !fourteenth(url, app: app) || failed
            failed = !fifteenth(url, app: app) || failed
            failed = !sixteenth(url, app: app) || failed
            failed = !seventeenth(url, app: app) || failed
            failed = !eighteenth(url, app: app) || failed
            failed = !nineteenth(url, app: app) || failed
            failed = !pagingThenClosing(url, app: app) || failed
            failed = !twentyfirst(url, app: app, versionsRoot: versionsRoot) || failed
            failed = !twentysecond(url, app: app) || failed
            failed = !twentythird(url, app: app) || failed
            failed = !twentyfourth(url, app: app) || failed
            failed = !twentyfifth(url, app: app) || failed
            failed = !gate(url, app: app) || failed
            failed = !window(url, app: app) || failed
        }
        if let deck = files.first(where: { ViewerKind.of($0) == .quickLook(.slide) }), case .success(let url) = ViewerPath.check(deck) {
            failed = !cleanup(url) || failed
            failed = !closingMidExport(url, app: PetalApp.shared) || failed
            failed = !twentieth(deck: url, app: PetalApp.shared) || failed
            failed = !refusedMidConversion(deck: url, app: PetalApp.shared) || failed
            failed = !outsideBetweenTries(deck: url) || failed
        }
        failed = !remote() || failed
        failed = !madePage() || failed
        try? FileManager.default.removeItem(at: trashed)
        try? FileManager.default.removeItem(at: versionsRoot)
        if let samples { try? FileManager.default.removeItem(at: samples) }
        if let own { try? FileManager.default.removeItem(at: own) }
        print(failed ? "viewer-check: failed" : "viewer-check: all passed")
        exit(failed ? 1 : 0)
    }

    /// Folders of the run's own for Petal's settings, state and notes, wherever the run doesn't point them
    /// elsewhere: never the person's, and never a copy of theirs. Before anything reads a setting or a file.
    static func isolate() {
        Headless.on = true
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "petal-viewer-check-own-\(getpid())")
        for (variable, name) in [("PETAL_CONFIG_DIR", "config"), ("PETAL_SUPPORT_DIR", "support"), ("PETAL_NOTES", "notes")]
        where ProcessInfo.processInfo.environment[variable]?.isEmpty != false {
            let folder = root.appending(path: name)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            setenv(variable, folder.path, 1)
            own = root
        }
    }
    private static var own: URL?

    /// How long a wait may last before the run gives up on it: only so a real failure ends the run. A step never
    /// passes or fails by how quick this Mac is, or how busy.
    private static let patience: TimeInterval = 120

    /// The main thread turned until `done` holds. `seconds` is only how long the step expects that to take: the
    /// wait lasts as long as it needs (up to `patience`), and says so when what it waited for never came.
    private static func wait(_ seconds: Double, line: Int = #line, until done: () -> Bool) {
        let limit = max(seconds, patience)
        let until = Date().addingTimeInterval(limit)
        while !done() {
            guard Date() < until else { return print("  (line \(line): waited \(Int(limit)) s for something that never came)") }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    /// The main thread turned for `seconds`: only where a step shows that something does not happen (after work a
    /// hook slowed on purpose), never to give something time to happen.
    private static func pause(_ seconds: Double) {
        let until = Date().addingTimeInterval(seconds)
        while Date() < until { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
    }

    private static func check(_ file: String, out: String?, _ done: @escaping @MainActor (Bool) -> Void) {
        let checked = ViewerPath.check(file)
        guard case .success(let url) = checked else {
            if case .failure(let refusal) = checked { print("\(file): refused: \(refusal.description)") }
            return done(false)
        }
        let kind = ViewerKind.of(url.path) ?? .quickLook(.page)
        Viewers.queue.async {
            let read = ViewerLoader.read(url, kind: kind)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let report = { (data: Data?, how: String) in
                        guard read.bookmark != nil else { print("\(url.lastPathComponent): FAIL no bookmark made with the read"); return done(false) }
                        guard let data, let document = PDFDocument(data: data) else {
                            print("\(url.lastPathComponent): \(how), no pages (shown through Quick Look's own view); opens in \(read.appName)")
                            return done(how == "live")
                        }
                        let text = (document.page(at: 0)?.string ?? "").replacingOccurrences(of: "\n", with: " ").prefix(60)
                        print("\(url.lastPathComponent): \(how), \(document.pageCount) \(kind.unit.word)s, first: “\(text)”; opens in \(read.appName.isEmpty ? "—" : read.appName)")
                        if let out {
                            try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
                            try? data.write(to: URL(fileURLWithPath: out).appending(path: url.lastPathComponent + ".pages.pdf"))
                        }
                        guard kind == .pdf else { return done(true) }
                        // Comments into a copy beside it: a made-up note on page 1's first words (found by them), one on
                        // the file.
                        ViewerPDFComments.write(url, comments: comments(url, document), intoOriginal: false, author: "Petal check") { outcome in
                            switch outcome {
                            case .wrote(let copy, let count):
                                let annotations = PDFDocument(url: copy).map { doc in (0..<doc.pageCount).reduce(0) { $0 + (doc.page(at: $1)?.annotations.count ?? 0) } } ?? 0
                                let highlights = PDFDocument(url: copy)?.page(at: 0)?.annotations.filter { $0.type == "Highlight" }.count ?? 0
                                print("  comments: \(count) notes into \(copy.lastPathComponent) (\(annotations) annotations, \(highlights) highlight on its words)")
                                try? FileManager.default.removeItem(at: copy)
                                done(count == 2 && annotations == 3 && highlights == 1)
                            case .failed(let text):
                                print("  comments failed: \(text)")
                                done(false)
                            }
                        }
                    }
                    switch read.pages {
                    case .pdf(let data): report(data, kind == .pdf ? "PDF" : "Quick Look's PDF")
                    case .web(let preview): ViewerWeb.pages(preview) { report($0, preview.slides ? "Quick Look's slides" : "Quick Look's pages") }
                    case .live: report(nil, "live")
                    case .failed(let text): print("\(url.lastPathComponent): \(text)"); done(false)
                    }
                }
            }
        }
    }

    /// Made-up notes on a PDF: one on page 1's first words (with coordinates that are wrong on purpose: the passage
    /// is found by its words), one on the file.
    private static func comments(_ url: URL, _ document: PDFDocument) -> [ViewerPDFComments.Comment] {
        let text = document.page(at: 0)?.string ?? ""
        var passage = NoteStick(kind: .file)
        passage.path = url.path
        passage.page = 1
        passage.bounds = [1, 1, 5, 5]
        passage.quote = String(text.prefix(15))
        passage.after = String(text.dropFirst(15).prefix(20))
        var whole = NoteStick(kind: .file)
        whole.path = url.path
        return [ViewerPDFComments.Comment(stick: passage, body: "A made-up note on a passage", color: PaperLook.rgb(.systemBlue)),
                ViewerPDFComments.Comment(stick: whole, body: "A made-up note on the file", color: PaperLook.rgb(.systemGreen))]
    }

    /// A folder of the check's own, removed when it's done.
    private static func scratch() -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "petal-viewer-check-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Comment writes land only on the PDF they were made from, and only while their asker is there.
    private static func writes(_ source: URL) -> Bool {
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let pdf = folder.appending(path: "Report.pdf")
        try? FileManager.default.copyItem(at: source, to: pdf)
        guard let document = PDFDocument(url: pdf) else { return false }
        let notes = comments(pdf, document)
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("writes: FAIL \(what)"); ok = false } }
        func run(original: Bool, expected: ViewerFileID? = nil, live: @escaping @Sendable () -> Bool = { true }, meanwhile: (@Sendable () -> Void)? = nil,
                 afterRead: (@Sendable () -> Void)? = nil, lastMoment: (@Sendable () -> Void)? = nil) -> ViewerPDFComments.Outcome? {
            var outcome: ViewerPDFComments.Outcome?
            ViewerPDFComments.write(pdf, comments: notes, intoOriginal: original, author: "Petal check", expected: expected, live: live, meanwhile: meanwhile,
                                    afterRead: afterRead, lastMoment: lastMoment) { outcome = $0 }
            wait(20) { outcome != nil }
            return outcome
        }
        let names = { Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []) }
        // The PDF changed after it was read: refused, and the change kept.
        let edit: @Sendable () -> Void = {
            guard let handle = try? FileHandle(forWritingTo: pdf) else { return }
            handle.seekToEndOfFile()
            handle.write(Data("\n% an edit made meanwhile\n".utf8))
            try? handle.close()
        }
        expect(run(original: false, meanwhile: edit) == .failed(ViewerPDFComments.changed) && names() == ["Report.pdf"], "a copy refused on a changed base")
        let edited = try? Data(contentsOf: pdf)
        expect(run(original: true, meanwhile: edit) == .failed(ViewerPDFComments.changed), "the original refused on a changed base")
        expect((try? Data(contentsOf: pdf)) != edited && (try? Data(contentsOf: pdf))?.count ?? 0 > edited?.count ?? 0 && names() == ["Report.pdf"],
               "the newer edits kept, nothing written over them")
        // Its asker gone (before or while it worked): nothing written.
        expect(run(original: true, live: { false }) == .failed(ViewerPDFComments.hungUp) && names() == ["Report.pdf"], "a hung-up request writes nothing")
        let flag = HangUp()
        expect(run(original: true, live: { !flag.gone }, meanwhile: { flag.gone = true }) == .failed(ViewerPDFComments.hungUp) && names() == ["Report.pdf"],
               "hung up mid-way: nothing written")
        // Hung up at the last moment: after the PDF was read again and checked (and, into the original, its backup
        // made), right before the change: still nothing written, the backup Petal made gone.
        let unchanged = try? Data(contentsOf: pdf)
        let late = HangUp()
        expect(run(original: true, live: { !late.gone }, lastMoment: { late.gone = true }) == .failed(ViewerPDFComments.hungUp)
               && names() == ["Report.pdf"] && (try? Data(contentsOf: pdf)) == unchanged, "hung up after the backup: the PDF as it was, no backup left")
        let later = HangUp()
        expect(run(original: false, live: { !later.gone }, lastMoment: { later.gone = true }) == .failed(ViewerPDFComments.hungUp) && names() == ["Report.pdf"],
               "hung up after the check: no copy made")
        // Hung up during the final read itself: asked right after it, before any backup is made.
        let reading = HangUp()
        let reached = HangUp()
        expect(run(original: true, live: { !reading.gone }, afterRead: { reading.gone = true }, lastMoment: { reached.gone = true }) == .failed(ViewerPDFComments.hungUp)
               && !reached.gone && names() == ["Report.pdf"], "hung up during the final read: no backup ever made")
        // Allowed for one file, and another took its place since (the very same bytes): nothing written.
        let allowed = ViewerFileID.of(pdf.path)
        let same = try? Data(contentsOf: pdf)
        let swapped = folder.appending(path: "swap.tmp")
        try? same?.write(to: swapped)
        _ = try? FileManager.default.replaceItemAt(pdf, withItemAt: swapped)
        expect(allowed != nil && ViewerFileID.of(pdf.path) != allowed && (try? Data(contentsOf: pdf)) == same, "a replacement with the same bytes (set up)")
        expect(run(original: true, expected: allowed) == .failed(ViewerPDFComments.changed) && names() == ["Report.pdf"],
               "the PDF allowed was replaced since: the replacement isn't written")
        // Unchanged: into the original, the original kept beside it.
        let before = try? Data(contentsOf: pdf)
        if case .wrote(_, let count)? = run(original: true) {
            expect(count == 2 && names() == ["Report.pdf", "Report (before notes).pdf"], "written into the original")
            expect((try? Data(contentsOf: folder.appending(path: "Report (before notes).pdf"))) == before, "the original kept as it was")
        } else { expect(false, "written into the original") }
        print("writes: " + (ok ? "refused on a changed PDF or a hung-up asker, the original kept when written into" : "failed"))
        return ok
    }

    final class HangUp: @unchecked Sendable { var gone = false }

    /// The ninth review: a version's copy swapped for a link isn't read ("can't be shown"); a refused save keeps the
    /// pastes still being read for its note, and undo retiring its snapshot keeps them too.
    private static func ninth(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("ninth: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appending(path: "Home")
        let outside = folder.appending(path: "Outside")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let a = home.appending(path: "Deck.pdf")
        try? FileManager.default.copyItem(at: source, to: a)
        try? FileManager.default.copyItem(at: source, to: outside.appending(path: "Private.pdf"))
        let model = ViewerModel(url: URL(fileURLWithPath: ViewerPath.canonical(a.path) ?? a.path), kind: .pdf)
        model.load()
        wait(20) { !model.loading }
        var made: ViewerVersionSet?
        model.makeVersions(["One", "Two"], asker: "check") { if case .success(let set) = $0 { made = set } }
        wait(20) { made != nil }
        wait(20) { made?.versions.allSatisfy { $0.thumb != nil } == true }
        guard let set = made else { expect(false, "versions made (set up)"); return false }
        expect(set.versions.allSatisfy { $0.thumb != nil && !$0.refused }, "Petal's own copies are read")
        let swapped = set.versions[0].url
        try? FileManager.default.removeItem(at: swapped)
        try? FileManager.default.createSymbolicLink(atPath: swapped.path, withDestinationPath: outside.appending(path: "Private.pdf").path)
        model.refreshVersions(set)
        wait(10) { set.versions[0].refused }
        expect(set.versions[0].refused && set.versions[0].thumb == nil && !set.versions[1].refused, "a copy swapped for a link: can't be shown, nothing of it read")
        try? FileManager.default.removeItem(at: set.folder)
        model.close()

        // A refused save's snapshot keeps the pastes still being read; retiring it keeps them too.
        let loading = [NoteJournal.Import(token: 7, path: "/Users/someone/Desktop/Shot.png", ext: "png")]
        let entry = NoteStore.unsavedEntry(noteID: "P1", path: "/n/Inbox/P.md", base: "---\nid: P1\n---\nBefore", text: "---\nid: P1\n---\nBefore, typed",
                                           pending: [:], loading: loading)
        expect(entry.imports == loading, "a refused save keeps the pastes still being read for its note")
        let journal = folder.appending(path: "journal")
        NoteJournal.snapshot(entry, in: journal)
        NoteJournal.retire(noteID: "P1", current: "---\nid: P1\n---\nBefore", in: journal)
        let after = NoteJournal.read(NoteJournal.file("P1", in: journal))
        expect(after?.imports == loading && after?.text == "---\nid: P1\n---\nBefore", "undone: the typing goes, the pastes' recovery stays")
        print("ninth: " + (ok ? "a version's copy swapped for a link isn't read; refused saves and undo keep pending pastes" : "failed"))
        return ok
    }

    /// A PDF of `count` pages copied from `source`'s first page (a version's copy edited by an agent, say).
    private static func pages(_ count: Int, from source: URL) -> Data? {
        guard let document = PDFDocument(url: source), let page = document.page(at: 0) else { return nil }
        let out = PDFDocument()
        for index in 0..<count { if let copy = page.copy() as? PDFPage { out.insert(copy, at: index) } }
        return withExtendedLifetime(document) { out.dataRepresentation() }
    }

    /// A one-page PDF with two lines of text drawn as text (CoreText), so PDFKit finds its words and lines.
    private static func twoLines(_ first: String, _ second: String, to url: URL) -> Bool {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let context = CGContext(url as CFURL, mediaBox: &box, nil) else { return false }
        context.beginPDFPage(nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        for (line, y) in [(first, 700.0), (second, 680.0)] {
            let text = NSAttributedString(string: line, attributes: [.font: font])
            context.textPosition = CGPoint(x: 72, y: y)
            CTLineDraw(CTLineCreateWithAttributedString(text), context)
        }
        context.endPDFPage()
        context.closePDF()
        return true
    }

    /// The tenth review: versions read through their set's pinned folder (swapped for a link: refused); a version's
    /// preview keeps following edits after an atomic replace; a passage over two lines is highlighted line by line,
    /// in the viewer and in the comments written, never one box over the words either side.
    private static func tenth(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("tenth: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appending(path: "Home")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let deck = home.appending(path: "Deck.pdf")
        try? FileManager.default.copyItem(at: source, to: deck)
        let start = PDFDocument(url: source)?.pageCount ?? 1

        // Edits after an atomic replace still refresh the preview.
        let model = ViewerModel(url: URL(fileURLWithPath: ViewerPath.canonical(deck.path) ?? deck.path), kind: .pdf)
        model.load()
        wait(20) { !model.loading }
        var made: ViewerVersionSet?
        model.makeVersions(["One", "Two"], asker: "check") { if case .success(let set) = $0 { made = set } }
        wait(20) { made != nil }
        guard let set = made else { expect(false, "versions made (set up)"); return false }
        let one = set.versions[0]
        wait(20) { model.versionPageCount(one.id) == start }
        expect(model.versionPageCount(one.id) == start, "a copy's preview read (set up)")
        let temp = set.folder.appending(path: ".saving")
        try? pages(start + 1, from: source)?.write(to: temp)
        _ = rename(temp.path, one.url.path)
        wait(10) { model.versionPageCount(one.id) == start + 1 }
        expect(model.versionPageCount(one.id) == start + 1, "an atomic replace refreshes the preview")
        if let handle = try? FileHandle(forWritingTo: one.url), let data = pages(start + 2, from: source) {
            try? handle.truncate(atOffset: 0)
            try? handle.write(contentsOf: data)
            try? handle.close()
        }
        wait(10) { model.versionPageCount(one.id) == start + 2 }
        expect(model.versionPageCount(one.id) == start + 2, "an edit in place after the atomic replace refreshes it too")
        try? pages(start + 3, from: source)?.write(to: temp)
        _ = rename(temp.path, one.url.path)
        wait(10) { model.versionPageCount(one.id) == start + 3 }
        expect(model.versionPageCount(one.id) == start + 3, "and a second atomic replace")

        // The set's folder swapped for a link to a folder holding files of the same names: refused through the pin.
        let decoy = folder.appending(path: "Decoy")
        try? FileManager.default.createDirectory(at: decoy, withIntermediateDirectories: true)
        for version in set.versions { try? FileManager.default.copyItem(at: source, to: decoy.appending(path: version.url.lastPathComponent)) }
        let moved = folder.appending(path: "Moved set")
        try? FileManager.default.moveItem(at: set.folder, to: moved)
        try? FileManager.default.createSymbolicLink(atPath: set.folder.path, withDestinationPath: decoy.path)
        model.refreshVersions(set)
        wait(10) { set.versions.allSatisfy(\.refused) }
        expect(set.versions.allSatisfy { $0.refused && $0.thumb == nil }, "the set's folder swapped for a link: every copy refused through the pinned descriptor")
        try? FileManager.default.removeItem(at: set.folder)
        try? FileManager.default.removeItem(at: moved)
        model.close()

        // A passage over two lines: one rectangle per line, in the viewer and as the comment's quadrilaterals.
        let lines = home.appending(path: "Lines.pdf")
        guard twoLines("Alpha beta gamma delta", "epsilon zeta eta theta", to: lines), let document = PDFDocument(url: lines),
              let page = document.page(at: 0), let text = page.string else { expect(false, "a two-line PDF (set up)"); return false }
        let ns = text as NSString
        let quoteRange = NSRange(location: ns.range(of: "gamma").location, length: NSMaxRange(ns.range(of: "zeta")) - ns.range(of: "gamma").location)
        let quote = ns.substring(with: quoteRange)
        let unselected = ["Alpha beta", "eta theta"].compactMap { word -> CGRect? in
            let range = ns.range(of: word, options: .backwards)
            return range.location == NSNotFound ? nil : page.selection(for: range)?.bounds(for: page)
        }
        expect(unselected.count == 2, "the words either side found (set up)")
        let viewerLines = ViewerModel.lines(page, quoteRange) ?? []
        let union = ViewerComments.union(viewerLines) ?? .zero
        expect(viewerLines.count == 2, "the viewer's highlight: two lines, one rectangle each")
        expect(!viewerLines.contains { line in unselected.contains { $0.insetBy(dx: 1, dy: 1).intersects(line) } } && unselected.contains { union.intersects($0) },
               "the viewer's lines miss the unselected words their union would cover")
        var stick = NoteStick(kind: .file)
        stick.path = lines.path
        stick.page = 1
        stick.quote = quote
        stick.before = ns.substring(to: quoteRange.location)
        stick.after = ns.substring(from: NSMaxRange(quoteRange))
        var outcome: ViewerPDFComments.Outcome?
        ViewerPDFComments.write(lines, comments: [.init(stick: stick, body: "Two lines", color: NoteInk.RGB(r: 0.9, g: 0.7, b: 0.2))], intoOriginal: false,
                                author: "Petal check", expected: nil, live: { true }) { outcome = $0 }
        wait(20) { outcome != nil }
        guard case .wrote(let written, _)? = outcome, let back = PDFDocument(url: written)?.page(at: 0),
              let mark = back.annotations.first(where: { $0.type == "Highlight" }) else { expect(false, "the comment written as a highlight"); return false }
        let points = (mark.quadrilateralPoints ?? []).map(\.pointValue)
        // PDFKit gives them relative to the annotation's bounds.
        let quads = stride(from: 0, to: points.count - points.count % 4, by: 4).map { i -> CGRect in
            let xs = points[i..<i + 4].map { $0.x + mark.bounds.minX }, ys = points[i..<i + 4].map { $0.y + mark.bounds.minY }
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        }
        expect(quads.count == 2, "exported: two quadrilaterals (\(quads.count))")
        expect(!quads.contains { quad in unselected.contains { $0.insetBy(dx: 1, dy: 1).intersects(quad) } },
               "exported quadrilaterals don't cover the unselected words")
        expect(zip(quads, viewerLines).allSatisfy { abs($0.midY - $1.midY) < 2 && abs($0.minX - $1.minX) < 2 }, "each quadrilateral is its line")
        print("tenth: " + (ok ? "versions read through their pinned folder and followed after a replace; two-line passages marked line by line" : "failed"))
        return ok
    }

    /// The eleventh review: only the newest set of versions per viewer (one it replaces told, its pictures dropped and
    /// its copies removed, all but a picked one, which goes when the viewer closes); a request that hangs up before
    /// its file is checked opens nothing.
    private static func eleventh(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("eleventh: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appending(path: "Home")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let deck = home.appending(path: "Deck.pdf")
        try? FileManager.default.copyItem(at: source, to: deck)
        let exists = { (url: URL) in FileManager.default.fileExists(atPath: url.path) }

        let model = ViewerModel(url: URL(fileURLWithPath: ViewerPath.canonical(deck.path) ?? deck.path), kind: .pdf)
        model.load()
        wait(20) { !model.loading }
        func make(_ labels: [String]) -> ViewerVersionSet? {
            var made: ViewerVersionSet?
            model.makeVersions(labels, asker: "check") { if case .success(let set) = $0 { made = set } }
            wait(20) { made != nil }
            wait(20) { made?.versions.allSatisfy { $0.thumb != nil } == true }
            return made
        }
        guard let first = make(["One", "Two"]) else { expect(false, "versions made (set up)"); return false }
        var told = false
        var toldWith: ViewerVersion?? = .none
        first.whenPicked { told = true; toldWith = .some($0) }
        guard let second = make(["Three", "Four"]) else { expect(false, "newer versions made (set up)"); return false }
        wait(5) { exists(first.folder) == false }
        expect(model.versions === second && app.viewers.versionSets[first.id] == nil && app.viewers.versionSets[second.id] === second,
               "only the newest set is kept; the one it replaced is forgotten")
        expect(told && toldWith == .some(nil), "whoever waited on the replaced set's pick is told: none")
        expect(first.versions.allSatisfy { $0.thumb == nil }, "the replaced set's pictures dropped at once")
        expect(!exists(first.folder), "the replaced set's copies removed (no pick pending)")
        // Picked, then replaced: only the picked copy stays (its asker may still read it), until the viewer closes.
        let picked = second.versions[1]
        model.use(picked)
        guard let third = make(["Five"]) else { expect(false, "a third set (set up)"); return false }
        wait(5) { ((try? FileManager.default.contentsOfDirectory(atPath: second.folder.path)) ?? []).filter { $0 != ViewerVersionStore.manifest }.count == 1 }
        expect(app.viewers.versionSets[second.id] === second && second.versions.map(\.id) == [picked.id] && second.versions.allSatisfy { $0.thumb == nil },
               "a replaced set with a pick: kept for its asker with only the picked version, pictures dropped")
        let left = ((try? FileManager.default.contentsOfDirectory(atPath: second.folder.path)) ?? []).filter { $0 != ViewerVersionStore.manifest }
        expect(left == [picked.url.lastPathComponent], "its other copies removed, the picked one kept (\(left))")
        // The viewer closes: every set's copies go, picked or not.
        model.close()
        wait(5) { !exists(second.folder) && !exists(third.folder) }
        expect(!exists(second.folder) && !exists(third.folder), "the viewer closed: every set's copies removed")
        expect(app.viewers.versionSets[second.id] == nil && app.viewers.versionSets[third.id] == nil, "and forgotten")

        // A cancelled request opens nothing: hung up before it's asked, or while its file is being checked.
        let shown = { app.viewers.open.contains { $0.url.lastPathComponent == "Deck.pdf" } }
        var answered = false
        app.viewers.open(path: deck.path, live: { false }) { _ in answered = true }
        pause(2)
        expect(!answered && !shown(), "a request already gone: nothing opened")
        let gone = HangUp()
        app.viewers.open(path: deck.path, live: { !gone.gone }) { _ in answered = true }
        gone.gone = true
        pause(3)
        expect(!answered && !shown(), "hung up while its file was checked: no window")
        var opened: ViewerModel?
        app.viewers.open(path: deck.path, live: { true }) { if case .success(let model) = $0 { opened = model } }
        wait(5) { opened != nil }
        expect(opened != nil && shown(), "still there: it opens")
        for model in app.viewers.open where model.url.lastPathComponent == "Deck.pdf" { app.viewers.closed(model) }
        print("eleventh: " + (ok ? "only the newest versions kept (a picked copy until the viewer closes, all gone then); a cancelled open shows nothing" : "failed"))
        return ok
    }

    /// The twelfth review: a corrupt PDF reports its error to whoever waited for the load (never a success with 0
    /// pages); Petal's viewer with the keyboard is the desk's current place: "here" lists its margin notes,
    /// `stick: "here"` attaches to its file and page, and ⌃⌥N makes a note in its margin.
    /// The store's notebooks as a read of the notes' folder finds them (the check has no folder watcher). The note
    /// tools tell an agent only of notes in a notebook known to be open (helpers' Private notebooks: one the store
    /// hasn't read counts as private), so the check reads them before it asks the tools.
    private static func readBooks(_ app: PetalApp) {
        let store = app.paper.store
        store.preview(store.notes, notebooks: NoteStore.read(store.root).notebooks)
    }

    private static func twelfth(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("twelfth: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appending(path: "Home")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let canonical = { (url: URL) in URL(fileURLWithPath: ViewerPath.canonical(url.path) ?? url.path) }

        // A corrupt PDF: its error is there when the load is answered.
        let broken = home.appending(path: "Broken.pdf")
        try? Data("%PDF-1.4\nnot a PDF at all".utf8).write(to: broken)
        let bad = app.viewers.show(canonical(broken), front: false)
        var answer: (problem: String?, told: [String: Any])?
        bad.whenLoaded(within: 20) { _ in answer = (bad.problem, app.viewers.told(bad)) }
        wait(20) { answer != nil }
        expect(answer?.problem == "Petal can't read this PDF." && answer?.told["note"] as? String == "Petal can't read this PDF."
               && answer?.told["pages"] == nil && answer?.told["loading"] == nil, "a corrupt PDF: its error told, never 0 pages (\(String(describing: answer?.told)))")
        app.viewers.closed(bad)

        // The viewer with the keyboard is "here".
        let guide = home.appending(path: "Guide.pdf")
        try? FileManager.default.copyItem(at: source, to: guide)
        let model = app.viewers.show(canonical(guide), front: false)
        wait(20) { !model.loading }
        model.go(to: 1)
        app.viewers.keyID = model.id
        defer { app.viewers.keyID = nil }
        // ⌃⌥N: a note on its page, open in its margin.
        app.paper.newHere()
        wait(10) { model.openKey != nil }
        guard let key = model.openKey, let made = app.paper.store.paper(key), let place = made.file.places.first else {
            expect(false, "⌃⌥N in the viewer makes a margin note"); app.viewers.closed(model); return false
        }
        expect(place.kind == .file && place.path == model.url.path && place.page == 2 && !place.fileID.isEmpty && !place.bookmark.isEmpty,
               "⌃⌥N in the viewer: a note on its file (with its incarnation) and page")
        model.refreshPlaces()
        // The viewer follows the note by its current key: the store may key it again once it reads the folder (in a
        // temporary folder, by its real /private/var path rather than the /var one it was made with).
        let current = { model.openKey ?? key }
        wait(5) { model.shows(current()) }
        expect(model.shows(current()) && model.face == .open, "and it opens in the viewer's margin")
        func notesHere() -> [String: Any]? {
            var listed: [String: Any]?
            var refused: String?
            readBooks(app)

            app.paper.handle("petal_notes", ["here": true], live: { true }, { listed = $0 as? [String: Any] }, { refused = $0 })
            wait(10) { listed != nil || refused != nil }
            if let refused { print("twelfth: petal_notes refused: \(refused)") }
            return listed
        }
        let listed = notesHere()
        expect((listed?["count"] as? Int) == 1 && ((listed?["notes"] as? [[String: Any]])?.first?["onScreen"] as? Bool) == true,
               "petal_notes here: the viewer's margin note, on screen (\(String(describing: listed?["count"])))")
        app.viewers.keyID = nil
        expect((notesHere()?["count"] as? Int) == 0, "the viewer without the keyboard: not here")
        app.viewers.keyID = model.id
        // stick: "here" from an agent: attached to the file and page.
        var wrote: Any?
        var refused: String?
        readBooks(app)

        app.paper.handle("petal_note_write", ["text": "Stuck from the viewer twelve", "stick": "here"], live: { true }, { wrote = $0 }, { refused = $0 })
        wait(20) { wrote != nil || refused != nil }
        wait(5) { app.paper.store.notes.contains { $0.file.body == "Stuck from the viewer twelve" } }
        let stuck = app.paper.store.notes.first { $0.file.body == "Stuck from the viewer twelve" }?.file.places.first
        expect(refused == nil && stuck?.kind == .file && stuck?.path == model.url.path && stuck?.page == 2 && stuck?.fileID.isEmpty == false,
               "stick: \"here\" attaches to the viewer's file and page (\(refused ?? ""))")
        // Nothing stuck to a window or tab of Petal's own.
        var nowhere: Any?
        readBooks(app)

        app.paper.handle("petal_note_write", ["text": "Not on a window twelve", "stick": "here", "to": "window"], live: { true }, { nowhere = $0 }, { nowhere = $0 })
        wait(20) { nowhere != nil }
        expect(app.paper.store.notes.first { $0.file.body == "Not on a window twelve" }?.file.places.isEmpty ?? true, "a window asked for in the viewer: stuck nowhere")
        // Not left empty for the Trash: the ⌃⌥N note keeps its file.
        app.paper.fresh.remove(current())
        app.viewers.closed(model)
        print("twelfth: " + (ok ? "a corrupt PDF reports its error; the viewer with the keyboard is here (listed, stuck to its file and page, ⌃⌥N in its margin)" : "failed"))
        return ok
    }

    /// The viewer under the notes' readiness gate (NoteDesk.takesChanges, NoteStore.notesReady): while the notes'
    /// folder is being entered (at launch, after a switch), its margin is read only, ⌃⌥N and New note make nothing,
    /// the letterhead's Stick it here changes nothing, and its tools that tell or use the notes say notes are
    /// getting ready; entered, they work.
    private static func gate(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("gate: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appending(path: "Home")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let shown = URL(fileURLWithPath: ViewerPath.canonical(home.path) ?? home.path).appending(path: "Gate.pdf")
        try? FileManager.default.copyItem(at: source, to: shown)
        app.paper.previewReady()
        app.paper.store.preview([], notebooks: [])
        let model = app.viewers.show(shown, front: false)
        wait(20) { !model.loading }
        app.viewers.keyID = model.id
        defer { app.viewers.keyID = nil; app.viewers.closed(model) }
        var first = NoteStick(kind: .file)
        first.path = model.url.path
        first.page = 1
        guard let made = app.paper.make(on: first, body: "On the gate's file", open: false) else { expect(false, "a note on the file (set up)"); return false }
        // A new note shows under a plain name until its file lands under its own: waited for, and the note found
        // by its id from then on (never by the key it was first shown with).
        wait(20) { !app.paper.store.working }
        let now = { app.paper.store.notes.first { $0.noteID == made.noteID && $0.version == nil } }
        guard let paper = now() else { expect(false, "the note landed (set up)"); return false }
        func call(_ tool: String, _ args: [String: Any]) -> (answer: Bool, refusal: String?) {
            var answered = false
            var refusal: String?
            var done = false
            app.viewers.handle(tool, args, caller: "check", live: { true }, { _ in answered = true; done = true }, { text in refusal = text; done = true })
            wait(60) { done }
            return (answered, refusal)
        }
        // Not ready: the folder being entered.
        app.paper.store.previewEntering(true)
        let before = app.paper.store.notes.count
        expect(!model.marginEditable && !app.paper.acceptsChanges, "notes not ready: the margin is read only")
        model.openPaper(paper)
        expect(model.openKey == nil, "a margin paper doesn't open for writing")
        app.paper.newHere()
        model.newNote()
        pause(0.3)
        expect(app.paper.store.notes.count == before, "⌃⌥N in the viewer and New note make nothing")
        var second = first
        second.page = 2
        app.paper.restick(paper.key, [second])
        expect(now()?.file.places.first?.page == 1, "the letterhead's Stick it here changes nothing (page \(now()?.file.places.first?.page ?? 0))")
        let viewed = call("petal_view", ["path": shown.path])
        let comments = call("petal_note_pdf_comments", ["path": shown.path])
        expect(!viewed.answer && viewed.refusal == NoteStore.gettingReady && !comments.answer && comments.refusal == NoteStore.gettingReady,
               "the tools that tell or use the notes say notes are getting ready (\(viewed.refusal ?? "answered"); \(comments.refusal ?? "answered"))")
        // Entered: all of it works.
        app.paper.store.previewEntering(false)
        expect(model.marginEditable, "ready: the margin takes typing")
        app.paper.restick(paper.key, [second])
        expect(now()?.file.places.first?.page == 2, "Stick it here works (page \(now()?.file.places.first?.page ?? 0))")
        model.newNote()
        wait(8) { app.paper.store.notes.count == before + 1 && model.openKey != nil }
        expect(app.paper.store.notes.count == before + 1 && model.openKey != nil, "New note makes a note, open in the margin")
        let again = call("petal_view", ["path": shown.path])
        expect(again.answer, "petal_view answers (\(again.refusal ?? "answered"))")
        if let key = model.openKey { model.close(key, .transfer) }
        app.paper.store.preview([], notebooks: [])
        print("gate: " + (ok ? "the viewer's New note, ⌃⌥N, margin, Stick it here and note-telling tools wait for the notes to be ready" : "failed"))
        return ok
    }

    /// The thirteenth review: the letterhead's "Stick it here" in Petal's viewer offers the viewer's own file and page,
    /// never the last document seen in another app; ⌃⌥N right after a selection waits for its passage (and its
    /// vault check); a place made for a selection that changed, or a viewer that closed, is never used.
    private static func thirteenth(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("thirteenth: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appending(path: "Home")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let canonical = { (url: URL) in URL(fileURLWithPath: ViewerPath.canonical(url.path) ?? url.path) }
        let other = home.appending(path: "Document A.pdf")
        let shown = home.appending(path: "Document B.pdf")
        try? FileManager.default.copyItem(at: source, to: other)
        try? FileManager.default.copyItem(at: source, to: shown)
        let model = app.viewers.show(canonical(shown), front: false)
        wait(20) { !model.loading }
        app.viewers.keyID = model.id
        defer { app.viewers.keyID = nil }
        let notesNow = { app.paper.store.notes.count }

        // The letterhead's menu: B's own file and page, never A seen before in another app.
        var onA = NoteStick(kind: .file)
        onA.path = canonical(other).path
        app.paper.previewScene(NoteScene(mac: app.paper.local.mac, app: "com.apple.Preview", pid: 4242, window: 77, title: "Document A.pdf", file: canonical(other).path))
        var first = NoteStick(kind: .file)
        first.path = model.url.path
        first.page = 1
        guard let paper = app.paper.make(on: first, body: "On B", open: false) else { expect(false, "a note on B (set up)"); return false }
        model.go(to: 1)
        let offers = app.paper.stickOffers(paper.key)
        expect(offers.count == 1 && offers[0].kind == .file && offers[0].path == model.url.path && offers[0].page == 2 && !offers[0].fileID.isEmpty,
               "the viewer with the keyboard: Stick it here offers its own file and page (\(offers.map { "\($0.kind) \($0.path) \($0.spot)" }))")
        expect(!offers.contains { $0.path == onA.path || $0.kind == .window || $0.kind == .app }, "never the document, window or app seen before in another app")
        app.viewers.keyID = nil
        expect(app.paper.stickOffers(paper.key).contains { $0.path == onA.path }, "without the viewer in front: what the last look found")
        app.viewers.keyID = model.id
        model.go(to: 0)

        // ⌃⌥N straight after selecting: waits for the passage, never a page note.
        let pageText = PDFDocument(url: canonical(shown))?.page(at: 0)?.string ?? ""
        let word = (pageText as NSString).range(of: "sample")
        guard word.location != NSNotFound else { expect(false, "a word to select (set up)"); return false }
        model.selected(page: 0, bounds: CGRect(x: 72, y: 700, width: 60, height: 14), range: word, anchor: .zero)
        expect(model.selectionPending, "a selection being read is pending, not none")
        app.paper.newHere()
        wait(10) { model.openKey != nil }
        let made = model.openKey.flatMap { app.paper.store.paper($0) }
        expect(made?.file.places.first?.quote == "sample", "⌃⌥N right after selecting: a note on the passage, its words checked (\(made?.file.places.first?.quote ?? "none"))")
        if let made {
            app.paper.fresh.remove(made.key)
            model.close(made.key, .transfer)
        }

        // A selection replaced while its place was being made: nothing made.
        model.selected(page: 0, bounds: CGRect(x: 72, y: 700, width: 60, height: 14), range: word, anchor: .zero)
        wait(5) { model.selection != nil }
        var before = notesNow()
        model.newNote()
        model.unselected()
        pause(1.5)
        expect(notesNow() == before, "the selection gone while its place was made: no note")
        // The viewer closed meanwhile: nothing made, nothing opened.
        model.selected(page: 0, bounds: CGRect(x: 72, y: 700, width: 60, height: 14), range: word, anchor: .zero)
        wait(5) { model.selection != nil }
        before = notesNow()
        model.newNote()
        app.viewers.closed(model)
        pause(1.5)
        expect(notesNow() == before && model.openKey == nil, "the viewer closed while its place was made: no note")
        print("thirteenth: " + (ok ? "Stick it here from the viewer's own file and page; a pending selection waited for; a changed selection or closed viewer makes nothing" : "failed"))
        return ok
    }

    /// The fourteenth review: a file place is offered only with the document's checked identity (waited for while
    /// it loads, refused when it can't be shown); "also" never merges another file's anchor that took a path; a
    /// slow membership read finishing last never replaces the newest.
    private static func fourteenth(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("fourteenth: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appending(path: "Home")
        let outside = folder.appending(path: "Outside")
        for made in [home, outside] { try? FileManager.default.createDirectory(at: made, withIntermediateDirectories: true) }
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let canonical = { (url: URL) in URL(fileURLWithPath: ViewerPath.canonical(url.path) ?? url.path) }

        // Asked while it loads: waited for, and the place carries the file's identity.
        let report = home.appending(path: "Report.pdf")
        try? FileManager.default.copyItem(at: source, to: report)
        let model = app.viewers.show(canonical(report), front: false)
        app.viewers.keyID = model.id
        defer { app.viewers.keyID = nil }
        expect(model.fileAnchor() == nil, "no file place before the document's identity is in")
        var early: ViewerModel.HereOutcome?
        model.herePlace(passage: false) { early = $0 }
        wait(20) { early != nil }
        if case .place(let stick, _)? = early {
            expect(!stick.fileID.isEmpty && !stick.bookmark.isEmpty, "asked while loading: waited for, the place has the file's identity and bookmark")
        } else { expect(false, "asked while loading: a place once it's in") }
        // A file the viewer refuses: no identity, no place.
        let away = outside.appending(path: "Away.pdf")
        try? FileManager.default.copyItem(at: source, to: away)
        let refused = app.viewers.show(canonical(away), front: false)
        var none: ViewerModel.HereOutcome?
        refused.herePlace(passage: false) { none = $0 }
        wait(20) { none != nil }
        if case .unidentified? = none {} else { expect(false, "a file that can't be shown: no place (\(String(describing: none)))") }
        expect(refused.fileAnchor() == nil, "and no file anchor to offer")
        app.viewers.closed(refused)

        // A note on A's page 1; A renamed, B takes its path, shown in the viewer: "also" keeps A and adds B.
        let a = home.appending(path: "Shared.pdf")
        try? FileManager.default.copyItem(at: source, to: a)
        let onA = app.viewers.show(canonical(a), front: false)
        wait(20) { !onA.loading }
        app.viewers.keyID = onA.id
        var anchorA: NoteStick?
        onA.herePlace(passage: false) { if case .place(let stick, _) = $0 { anchorA = stick } }
        wait(10) { anchorA != nil }
        app.viewers.closed(onA)
        guard let anchorA, let paper = app.paper.make(on: anchorA, body: "On A fourteen", open: false) else { expect(false, "a note on A (set up)"); return false }
        try? FileManager.default.moveItem(at: a, to: home.appending(path: "Shared renamed.pdf"))
        try? FileManager.default.copyItem(at: source, to: a)
        let onB = app.viewers.show(canonical(a), front: false)
        wait(20) { !onB.loading }
        app.viewers.keyID = onB.id
        var listed: [String: Any]?
        readBooks(app)

        app.paper.handle("petal_notes", ["query": "On A fourteen"], live: { true }, { listed = $0 as? [String: Any] }, { _ in listed = [:] })
        wait(10) { listed != nil }
        let handle = (listed?["notes"] as? [[String: Any]])?.first?["id"] as? String ?? ""
        var stuck: Any?
        readBooks(app)

        app.paper.handle("petal_note_stick", ["id": handle, "to": "file", "also": true], live: { true }, { stuck = $0 }, { stuck = $0 })
        wait(20) { stuck != nil }
        wait(5) { (app.paper.store.paper(paper.key)?.file.places.count ?? 0) == 2 }
        let places = app.paper.store.paper(paper.key)?.file.places ?? []
        expect(places.count == 2 && places[0].fileID == anchorA.fileID && places[1].fileID != anchorA.fileID && places[1].path == anchorA.path,
               "also: A's anchor kept, B's added at the same path and page (\(places.map(\.fileID)))")

        // Membership reads: the newest wins even when an older one finishes last.
        app.paper.store.preview(app.paper.store.notes.filter { $0.key != paper.key }, notebooks: app.paper.store.notebooks)
        let withB = app.paper.store.notes
        var onBNote = NoteStick(kind: .file)
        if let anchorB = places.last { onBNote = anchorB }
        let noteB = PaperNote(file: { var f = NoteFile(id: "F14", body: "On B fourteen"); f.places = [onBNote]; return f }(),
                              url: folder.appending(path: "F14.md"), notebook: "Inbox")
        app.paper.store.preview(withB + [noteB], notebooks: app.paper.store.notebooks)
        onB.refreshPlaces(late: 1.0)
        app.paper.store.preview(withB, notebooks: app.paper.store.notebooks)
        onB.refreshPlaces()
        pause(2.5)
        expect(!onB.onFile.contains(onBNote.fileKey), "an older read finishing last never replaces the newest")
        app.viewers.closed(onB)
        app.viewers.closed(model)
        print("fourteenth: " + (ok ? "file places only with the file's identity; also keeps another file's anchor; the newest membership read wins" : "failed"))
        return ok
    }

    /// Where this run's "Trash" is (a throwaway folder).
    static var trashed: URL?
    static func inTrash() -> [String] {
        guard let trashed else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(atPath: trashed.path)) ?? []).map { String($0.dropFirst(37)) }.sorted()
    }

    /// The fifteenth review: an older request for versions finishing last never retires the newer set (it removes
    /// only its own); a copy someone edited goes to the Trash, never deleted; a reload that fails keeps nothing of
    /// the file before it (no identity, page or selection to offer as a place); and what Petal AI did with a PDF is
    /// kept in its history with the file's name redacted.
    private static func fifteenth(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("fifteenth: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appending(path: "Home")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let canonical = { (url: URL) in URL(fileURLWithPath: ViewerPath.canonical(url.path) ?? url.path) }
        let deck = home.appending(path: "Deck.pdf")
        try? FileManager.default.copyItem(at: source, to: deck)
        let model = app.viewers.show(canonical(deck), front: false)
        wait(20) { !model.loading }

        // Two helpers ask at once: the older one never replaces or retires the newer set.
        var older: Result<ViewerVersionSet, ViewerCopyError>?
        var newer: Result<ViewerVersionSet, ViewerCopyError>?
        model.makeVersions(["Older"], asker: "first") { older = $0 }
        model.makeVersions(["Newer"], asker: "second") { newer = $0 }
        wait(20) { older != nil && newer != nil }
        guard case .success(let set)? = newer else { expect(false, "the newer request made its set (\(String(describing: newer)))"); return false }
        if case .failure(.superseded)? = older {} else { expect(false, "the older request: superseded, never shown (\(String(describing: older)))") }
        expect(model.versions === set && FileManager.default.fileExists(atPath: set.versions[0].url.path), "the newer set shown, its copies there")
        let ownLeft = { ((try? FileManager.default.contentsOfDirectory(atPath: set.folder.deletingLastPathComponent().path)) ?? []).filter { name in
            ((try? FileManager.default.contentsOfDirectory(atPath: set.folder.deletingLastPathComponent().appending(path: name).path)) ?? []).contains { $0.contains("(Older)") }
        } }
        wait(5) { ownLeft().isEmpty }
        expect(ownLeft().isEmpty, "the older request's own copies removed")

        // A copy someone edited, then replaced by newer versions: to the Trash, never deleted.
        if let handle = try? FileHandle(forWritingTo: set.versions[0].url) {
            handle.seekToEndOfFile(); handle.write(Data("\n% an agent's edit\n".utf8)); try? handle.close()
        }
        let edited = set.versions[0].url.lastPathComponent
        var third: ViewerVersionSet?
        model.makeVersions(["Third", "Fourth"], asker: "second") { if case .success(let made) = $0 { third = made } }
        wait(20) { third != nil }
        wait(5) { !FileManager.default.fileExists(atPath: set.folder.path) }
        expect(inTrash().contains(edited) && !FileManager.default.fileExists(atPath: set.folder.path), "an edited copy of a replaced set went to the Trash (\(inTrash()))")
        // Closing: untouched copies deleted, nothing of them in the Trash.
        let before = inTrash()
        if let third { app.viewers.closed(model); wait(5) { !FileManager.default.fileExists(atPath: third.folder.path) } }
        expect(inTrash() == before && third.map { !FileManager.default.fileExists(atPath: $0.folder.path) } == true, "untouched copies deleted when the viewer closes")

        // A readable PDF replaced by an unreadable one: the reload keeps nothing of it.
        let reloaded = app.viewers.show(canonical(deck), front: false)
        wait(20) { !reloaded.loading && reloaded.fileAnchor() != nil }
        reloaded.go(to: 1)
        expect(reloaded.fileAnchor() != nil && reloaded.pageCount > 0, "readable: a place (set up)")
        try? FileManager.default.removeItem(at: deck)
        try? Data("%PDF-1.4 broken".utf8).write(to: deck)
        // A reload (as the file watcher starts one): the view stays up while it's read, so its answer is waited for.
        reloaded.load()
        wait(20) { reloaded.problem != nil }
        expect(reloaded.problem != nil && reloaded.fileAnchor() == nil && reloaded.pageCount == 0 && reloaded.selection == nil && reloaded.fileID == nil,
               "a reload that fails: no identity, pages or selection left from the file before")
        app.viewers.closed(reloaded)

        // What Petal AI did, kept in its history: the file's name redacted.
        let secret = "petalcheck7Q2v9Lr4Xs"
        var key = VaultItem(kind: .apiKey, title: "Check key", sites: ["example.com"])
        key[.value] = secret
        VaultStore.standIn([key])
        defer { VaultStore.standIn([]) }
        let named = home.appending(path: "Report \(secret).pdf")
        try? FileManager.default.copyItem(at: source, to: named)
        var place = NoteStick(kind: .file)
        place.path = canonical(named).path
        place.fileID = ViewerFileID.of(named.path)?.record(mac: app.paper.local.mac) ?? ""
        var file = NoteFile(id: "H15", body: "A made-up note")
        file.places = [place]
        let keptNotes = app.paper.store.notes
        app.paper.store.preview(keptNotes + [PaperNote(file: file, url: folder.appending(path: "H15.md"), notebook: "Inbox")], notebooks: app.paper.store.notebooks)
        defer { app.paper.store.preview(keptNotes, notebooks: app.paper.store.notebooks) }
        let historyBefore = app.assist.history.count
        var wrote: Any?
        app.viewers.comments(canonical(named), opened: named.path, intoOriginal: false, caller: nil, { wrote = $0 }, { wrote = $0 })
        wait(20) { wrote != nil }
        wait(5) { app.assist.history.count > historyBefore }
        let line = app.assist.history.first?.text ?? ""
        expect(app.assist.history.count > historyBefore && line.hasPrefix("Wrote 1 note into a PDF") && !line.contains(secret) && !line.contains("petalcheck"),
               "the history line never holds the vault's secret (\(line))")
        // Every line of What Petal AI did goes the same way (Assist.did): whatever it names is redacted before it's
        // kept, and left out while the vault can't be read; Petal's own words are kept as they are.
        let count = { app.assist.history.count }
        var lines = count()
        app.assist.did("Quit \(named: "An app " + secret, else: "an app")")
        wait(5) { count() > lines }
        let quit = app.assist.history.first?.text ?? ""
        expect(count() > lines && quit.hasPrefix("Quit An app ") && !quit.contains(secret), "a name holding a secret is redacted in the history (\(quit))")
        lines = count()
        VaultStore.standUnreadable = true
        VaultIndex.changed()
        app.assist.did("Closed \(quoted: "A window " + secret, else: "a window")")
        wait(5) { count() > lines }
        VaultStore.standUnreadable = false
        VaultIndex.changed()
        let closed = app.assist.history.first?.text ?? ""
        expect(count() > lines && closed == "Closed a window", "while the vault can't be read the name is left out (\(closed))")
        lines = count()
        app.assist.did("Looked at your screen")
        expect(count() == lines + 1 && app.assist.history.first?.text == "Looked at your screen", "Petal's own words are kept at once, as they are")
        print("fifteenth: " + (ok ? "an older versions request never retires the newer; edited copies to the Trash; a failed reload keeps no identity; history redacted" : "failed"))
        return ok
    }

    /// A reload is a load like the first: a note asked for while a replaced file is read again gets the new file's
    /// identity (and its pages), or nothing; never the old file's identity, pages or selection.
    private static func sixteenth(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("sixteenth: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appending(path: "Home")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let report = home.appending(path: "Report.pdf")
        try? FileManager.default.copyItem(at: source, to: report)
        let model = app.viewers.show(URL(fileURLWithPath: ViewerPath.canonical(report.path) ?? report.path), front: false)
        wait(20) { !model.loading }
        app.viewers.keyID = model.id
        defer { app.viewers.keyID = nil }
        let start = model.pageCount
        guard let oldID = model.fileID, start > 0 else { expect(false, "loaded (set up)"); return false }
        let mac = app.paper.local.mac
        // Replaced on disk by another file (an atomic save: a new incarnation with more pages), then read again.
        let replacement = home.appending(path: ".saving")
        try? pages(start + 2, from: source)?.write(to: replacement)
        _ = rename(replacement.path, report.path)
        guard let newID = ViewerFileID.of(report.path), newID != oldID else { expect(false, "a new incarnation (set up)"); return false }
        model.go(to: start - 1)
        model.load()
        expect(model.loading && model.fileAnchor() == nil && model.fileID == nil, "reloading: loading again, no identity or place from the load before")
        // A selection made on the old pages while it reloads is never offered.
        model.selected(page: 0, bounds: CGRect(x: 72, y: 700, width: 60, height: 14), range: NSRange(location: 0, length: 6), anchor: .zero)
        expect(model.selection == nil && !model.selectionPending, "text selected on the old pages during the reload: not offered")
        // Asked for during the reload, three ways: waited for, and only ever the new file's identity.
        var placed: ViewerModel.HereOutcome?
        model.herePlace(passage: true) { placed = $0 }
        var told: [String: Any]?
        app.viewers.open(path: report.path) { result in
            if case .success(let opened) = result { opened.whenLoaded(within: 20) { _ in told = app.viewers.told(opened) } }
        }
        app.paper.newHere()
        wait(20) { placed != nil && model.openKey != nil && told != nil }
        if case .place(let stick, let used)? = placed {
            expect(stick.fileID == newID.record(mac: mac) && !used && (stick.page ?? 0) >= 1 && (stick.page ?? 0) <= start + 2,
                   "a place asked for during the reload: the new file's identity and pages (\(stick.fileID))")
        } else if case .unidentified? = placed {
            // Nothing is allowed too: never the old identity.
        } else { expect(false, "a place asked for during the reload: the new identity or nothing (\(String(describing: placed)))") }
        let made = model.openKey.flatMap { app.paper.store.paper($0) }?.file.places.first
        expect(made == nil || (made?.fileID == newID.record(mac: mac) && made?.fileID != oldID.record(mac: mac)),
               "⌃⌥N during the reload: a note on the new file's identity, never the old one's (\(made?.fileID ?? "none"))")
        expect(made != nil, "⌃⌥N during the reload: made once the reload is in")
        expect((told?["pages"] as? Int) == start + 2, "petal_view during the reload answers with the reload's pages (\(String(describing: told?["pages"])))")
        if let key = model.openKey { app.paper.fresh.remove(key) }
        app.viewers.closed(model)
        print("sixteenth: " + (ok ? "a reload is a load: a note asked for while a replaced file is read again gets its new identity, never the old one" : "failed"))
        return ok
    }

    /// Round 16: comments land inside a cropped (and a turned) page's visible area; a page asked for while the
    /// document loads or reloads is kept for the finished document (clamped to the pages it has); a save that
    /// replaces the file while it's read is read again, never its new pages with the old file's identity, and a
    /// file that keeps changing fails the load.
    private static func seventeenth(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("seventeenth: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appending(path: "Home")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let canonical = { (url: URL) in URL(fileURLWithPath: ViewerPath.canonical(url.path) ?? url.path) }

        // A page whose crop box starts at x=50 (and the same turned 90°): the comment's note inside what shows.
        for turn in [0, 90] {
            guard let document = PDFDocument(url: source), let page = document.page(at: 0) else { expect(false, "a PDF (set up)"); return false }
            let crop = CGRect(x: 50, y: 30, width: 400, height: 500)
            page.setBounds(crop, for: .cropBox)
            page.rotation = turn
            let cropped = canonical(home).appending(path: "Cropped \(turn).pdf")
            document.write(to: cropped)
            var plain = NoteStick(kind: .file)
            plain.path = cropped.path
            var outcome: ViewerPDFComments.Outcome?
            ViewerPDFComments.write(cropped, comments: [.init(stick: plain, body: "On the file", color: NoteInk.RGB(r: 0.2, g: 0.5, b: 0.9))], intoOriginal: false,
                                    author: "Petal check", expected: nil, live: { true }) { outcome = $0 }
            wait(20) { outcome != nil }
            guard case .wrote(let written, _)? = outcome, let back = PDFDocument(url: written)?.page(at: 0),
                  let note = back.annotations.first(where: { $0.type == "Text" }) else { expect(false, "turned \(turn)°: the comment written"); continue }
            let visible = back.bounds(for: .cropBox)
            expect(visible.contains(note.bounds) && visible.minX == 50, "turned \(turn)°, crop box at x=50: the note inside the visible area (\(note.bounds) in \(visible))")
        }

        // A page asked for while it loads, and while it reloads: shown once the finished document has it.
        let deck = canonical(home).appending(path: "Deck.pdf")
        try? pages(4, from: source)?.write(to: deck)
        let first = app.viewers.show(deck, page: 3, front: false)
        expect(first.loading, "loading (set up)")
        wait(20) { !first.loading }
        expect(first.current == 2, "a page asked for with the open: shown once loaded (\(first.current + 1))")
        first.load()
        _ = app.viewers.show(deck, page: 4, front: false)
        expect(first.loading && first.wantedPage == 4, "asked for during a reload: kept for the finished document, not checked against the old one")
        wait(20) { !first.loading }
        expect(first.current == 3, "shown once the reload is in (\(first.current + 1))")
        try? pages(2, from: source)?.write(to: deck)
        first.load()
        _ = app.viewers.show(deck, page: 4, front: false)
        wait(20) { !first.loading }
        expect(first.pageCount == 2 && first.current == 1, "a page the reloaded document hasn't: its last (\(first.current + 1) of \(first.pageCount))")
        app.viewers.closed(first)

        // A save replacing the file between its identity and its bytes: read again; the pages and identity agree.
        let saved = canonical(home).appending(path: "Saved.pdf")
        try? pages(2, from: source)?.write(to: saved)
        ViewerLoader.duringRead = { url, attempt in
            guard attempt == 0 else { return }
            let temp = url.deletingLastPathComponent().appending(path: ".swap")
            try? pages(5, from: source)?.write(to: temp)
            _ = rename(temp.path, url.path)
        }
        let read = ViewerLoader.read(saved, kind: .pdf)
        ViewerLoader.duringRead = nil
        if case .pdf(let data) = read.pages {
            expect(PDFDocument(data: data)?.pageCount == 5 && read.fileID == ViewerFileID.of(saved.path) && read.stamp == ViewerLoader.stamp(saved),
                   "replaced mid-read: read again, the new pages with the new file's identity")
        } else { expect(false, "replaced mid-read: read again (\(read.pages))") }
        // Replaced on every try: the load fails rather than pair pages with another file.
        ViewerLoader.duringRead = { url, attempt in
            let temp = url.deletingLastPathComponent().appending(path: ".swap")
            try? pages(attempt + 1, from: source)?.write(to: temp)
            _ = rename(temp.path, url.path)
        }
        let restless = ViewerLoader.read(saved, kind: .pdf)
        ViewerLoader.duringRead = nil
        if case .failed(let text) = restless.pages {
            expect(text == ViewerLoader.keptChanging && restless.fileID == nil, "a file that keeps changing: the load fails, no identity")
        } else { expect(false, "a file that keeps changing: the load fails") }
        print("seventeenth: " + (ok ? "comments inside a cropped or turned page; a page asked for while loading kept for the finished document; a save mid-read read again" : "failed"))
        return ok
    }

    /// Counts kept from other threads (thumbnails drawn per load).
    final class Tally: @unchecked Sendable {
        private let lock = NSLock()
        private var counts: [Int: Int] = [:]
        func add(_ key: Int) { lock.withLock { counts[key, default: 0] += 1 } }
        var all: [Int: Int] { lock.withLock { counts } }
    }

    /// Round 18: one load at a time per viewer: ten quick changes during a slow load make at most one follow-up,
    /// which shows the file as it ends up; a thumbnail pass for a load since superseded stops between pages.
    private static func eighteenth(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("eighteenth: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appending(path: "Home")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let deck = URL(fileURLWithPath: ViewerPath.canonical(home.path) ?? home.path).appending(path: "Autosaved.pdf")
        try? pages(1, from: source)?.write(to: deck)

        // The first read slow (a big file, iCloud): ten saves meanwhile, each telling the viewer as the watcher does.
        let slow = HangUp()
        ViewerLoader.duringRead = { _, _ in
            if !slow.gone { slow.gone = true; Thread.sleep(forTimeInterval: 1.0) }
        }
        defer { ViewerLoader.duringRead = nil }
        let model = app.viewers.show(deck, front: false)
        for save in 2...11 {
            try? pages(save, from: source)?.write(to: deck)
            model.load()
        }
        wait(30) { !model.loading }
        expect(model.readsStarted <= 2, "ten changes during a slow load: at most one follow-up (\(model.readsStarted) reads)")
        expect(model.pageCount == 11 && model.problem == nil, "the follow-up shows the file as it ended up (\(model.pageCount) pages)")
        app.viewers.closed(model)

        // A thumbnail pass for a load since superseded stops between pages.
        let many = URL(fileURLWithPath: ViewerPath.canonical(home.path) ?? home.path).appending(path: "Many.pdf")
        try? pages(150, from: source)?.write(to: many)
        let tally = Tally()
        // Each page made slow (a big PDF's thumbnails): the pass is still drawing when the reload comes.
        ViewerModel.thumbnailDrawn = { tally.add($0); Thread.sleep(forTimeInterval: 0.02) }
        defer { ViewerModel.thumbnailDrawn = nil }
        let big = app.viewers.show(many, front: false)
        wait(20) { !big.loading }
        big.load()
        wait(20) { !big.loading }
        wait(20) { (tally.all.values.max() ?? 0) >= 150 }
        let passes = tally.all.sorted { $0.key < $1.key }
        expect(passes.count == 2 && passes[0].value < 150 && passes[1].value == 150,
               "the superseded pass stopped, the newest drew every page (\(passes.map { "load \($0.key): \($0.value)" }))")
        app.viewers.closed(big)
        print("eighteenth: " + (ok ? "one load at a time: ten changes during a slow load make one follow-up; a superseded thumbnail pass stops" : "failed"))
        return ok
    }

    /// Names seen from other threads, in order.
    final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var names: [String] = []
        func add(_ name: String) { lock.withLock { names.append(name) } }
        var all: [String] { lock.withLock { names } }
    }

    /// Round 19: a set of versions reads its copies one load at a time, as the document does: saves of a slow copy
    /// while it's read make at most one follow-up, which shows the copy as it ended up, and an unchanged copy isn't
    /// read again.
    private static func nineteenth(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("nineteenth: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appending(path: "Home")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let deck = URL(fileURLWithPath: ViewerPath.canonical(home.path) ?? home.path).appending(path: "Deck.pdf")
        try? pages(1, from: source)?.write(to: deck)
        let model = app.viewers.show(deck, front: false)
        wait(20) { !model.loading }
        var made: ViewerVersionSet?
        model.makeVersions(["One", "Two"], asker: "check") { if case .success(let set) = $0 { made = set } }
        wait(20) { made != nil }
        guard let set = made else { expect(false, "versions made (set up)"); return false }
        wait(10) { set.versions.allSatisfy { model.versionPageCount($0.id) == 1 } }
        let one = set.versions[0]
        let read = Seen()
        let slow = HangUp()
        ViewerModel.versionRead = { name in
            read.add(name)
            if !slow.gone { slow.gone = true; Thread.sleep(forTimeInterval: 1.0) }
        }
        defer { ViewerModel.versionRead = nil }
        let before = set.loads.started
        for save in 2...11 {
            try? pages(save, from: source)?.write(to: one.url)
            model.refreshVersions(set)
        }
        wait(20) { model.versionPageCount(one.id) == 11 }
        pause(1.5)
        expect(set.loads.started - before <= 2, "ten saves of a slow copy: at most one follow-up (\(set.loads.started - before) loads)")
        expect(model.versionPageCount(one.id) == 11, "the follow-up shows the copy as it ended up")
        expect(!read.all.contains(set.versions[1].url.lastPathComponent), "the copy that didn't change isn't read again (\(read.all))")
        app.viewers.closed(model)
        print("nineteenth: " + (ok ? "a set's copies read one load at a time: saves of a slow copy make one follow-up; an unchanged copy isn't read again" : "failed"))
        return ok
    }

    /// Round 19: closing a viewer while a version's copy is in Quick Look stops its set at the next step: the
    /// other copy isn't exported and nothing goes on to WebKit.
    private static func closingMidExport(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("closing: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let deck = folder.appending(path: "Deck.\(source.pathExtension)")
        try? FileManager.default.copyItem(at: source, to: deck)
        let model = ViewerModel(url: URL(fileURLWithPath: ViewerPath.canonical(deck.path) ?? deck.path), kind: ViewerKind.of(deck.path) ?? .quickLook(.slide))
        model.load()
        wait(60) { !model.loading }
        let exported = Seen()
        // As the first copy goes to Quick Look, the viewer closes (on the main thread, while the export runs).
        ViewerModel.versionExport = { name in
            exported.add(name)
            if exported.all.count == 1 {
                DispatchQueue.main.async { MainActor.assumeIsolated { model.close() } }
                Thread.sleep(forTimeInterval: 0.5)
            }
        }
        defer { ViewerModel.versionExport = nil }
        var made: ViewerVersionSet?
        model.makeVersions(["One", "Two"], asker: "check") { if case .success(let set) = $0 { made = set } }
        wait(20) { made != nil || !exported.all.isEmpty }
        wait(60) { !exported.all.isEmpty }
        pause(15)
        expect(exported.all.count == 1, "closed mid-export: the next copy never goes to Quick Look (\(exported.all.count) exports)")
        expect(made.map { set in set.versions.allSatisfy { $0.thumb == nil } } ?? true, "and nothing of it drawn")
        print("closing: " + (ok ? "a set closed mid-export stops at its next step" : "failed"))
        return ok
    }

    /// A count kept from other threads, with the most it reached.
    final class Gauge: @unchecked Sendable {
        private let lock = NSLock()
        private var now = 0
        private var most = 0
        private var total = 0
        func add(_ step: Int) { lock.withLock { now += step; most = max(most, now); if step > 0 { total += 1 } } }
        var running: Int { lock.withLock { now } }
        var peak: Int { lock.withLock { most } }
        var started: Int { lock.withLock { total } }
    }

    /// Round 20: a load is one unit until its result is accepted. Saves during a slow Office conversion never
    /// overlap it (at most two conversions, one at a time); a version's conversion cut short by another copy's
    /// change leaves that copy to be read again, so every copy ends with its current preview.
    private static func twentieth(deck source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("twentieth: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let deck = URL(fileURLWithPath: ViewerPath.canonical(folder.path) ?? folder.path).appending(path: "Deck.\(source.pathExtension)")
        try? FileManager.default.copyItem(at: source, to: deck)
        let gauge = Gauge()
        let touched = HangUp()
        let touch = { (url: URL) in try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path) }
        let model = ViewerModel(url: deck, kind: ViewerKind.of(deck.path) ?? .quickLook(.slide))
        // Saves while its first conversion runs, each telling the viewer as the watcher does.
        ViewerLoads.converting = { step in
            gauge.add(step)
            guard step > 0, !touched.gone else { return }
            touched.gone = true
            for _ in 0..<5 {
                Thread.sleep(forTimeInterval: 0.01)
                touch(deck)
                model.load()
            }
        }
        defer { ViewerLoads.converting = nil }
        model.load()
        wait(90) { !model.loading && gauge.running == 0 }
        pause(1)
        expect(model.pageCount > 0, "the deck shown (set up)")
        expect(gauge.peak == 1 && gauge.started <= 2, "saves during a slow conversion: one conversion at a time, at most two (\(gauge.started) started, \(gauge.peak) at once)")
        expect(model.readsStarted <= 2, "and at most one follow-up load (\(model.readsStarted))")

        // A version's conversion cut short (another copy changed meanwhile): every copy ends with its preview.
        let cut = HangUp()
        var made: ViewerVersionSet?
        ViewerLoads.converting = { step in
            guard step > 0, !cut.gone, let set = made else { return }
            cut.gone = true
            touch(set.versions[1].url)
            model.refreshVersions(set)
        }
        model.makeVersions(["One", "Two"], asker: "check") { if case .success(let set) = $0 { made = set } }
        wait(20) { made != nil }
        guard let set = made else { expect(false, "versions made (set up)"); return false }
        wait(120) { cut.gone && set.versions.allSatisfy { model.versionPageCount($0.id) == model.pageCount } }
        expect(cut.gone, "a conversion was cut short (set up)")
        expect(set.versions.allSatisfy { model.versionPageCount($0.id) == model.pageCount },
               "a conversion cut short: every copy ends with its current preview (\(set.versions.map { model.versionPageCount($0.id) ?? 0 }))")
        model.close()
        print("twentieth: " + (ok ? "a load is one unit: saves during a slow conversion never overlap it; a conversion cut short is read again" : "failed"))
        return ok
    }

    /// Round 20: each version's picture is a drawing unit of its own: paging quickly draws at most a follow-up per
    /// version, and once the viewer closes nothing is drawn.
    private static func pagingThenClosing(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("paging: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appending(path: "Home")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let deck = URL(fileURLWithPath: ViewerPath.canonical(home.path) ?? home.path).appending(path: "Pages.pdf")
        try? pages(30, from: source)?.write(to: deck)
        let model = app.viewers.show(deck, front: false)
        wait(20) { !model.loading }
        var made: ViewerVersionSet?
        model.makeVersions(["One", "Two"], asker: "check") { if case .success(let set) = $0 { made = set } }
        wait(20) { made.map { set in set.versions.allSatisfy { $0.thumb != nil } } == true }
        let gauge = Gauge()
        ViewerModel.versionDrawing = { step in
            gauge.add(step)
            if step > 0 { Thread.sleep(forTimeInterval: 0.05) }
        }
        defer { ViewerModel.versionDrawing = nil }
        for page in 1...20 { model.go(to: page) }
        pause(0.08)
        app.viewers.closed(model)
        let atClose = gauge.started
        wait(5) { gauge.running == 0 }
        pause(1)
        expect(gauge.running == 0, "closed: no picture still drawing")
        expect(gauge.started - atClose <= 2, "closed: nothing more drawn but what was under way (\(gauge.started - atClose))")
        expect(gauge.started <= 6, "paging twenty pages quickly: at most a follow-up per version (\(gauge.started) drawn)")
        print("paging: " + (ok ? "paging quickly draws a follow-up per version; closing leaves nothing drawing" : "failed"))
        return ok
    }

    /// Round 21: closing a viewer while it loads answers whoever waits at once (`petal_view` says it was closed;
    /// a place on its way and a selection waited for are told closed); only the dock sweeps at launch, and this
    /// check keeps versions' copies in a root of its own.
    private static func twentyfirst(_ source: URL, app: PetalApp, versionsRoot: URL) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("twentyfirst: FAIL \(what)"); ok = false } }
        expect(ViewerVersionStore.location == versionsRoot && ViewerVersionStore.shared?.root == versionsRoot,
               "the check's versions in a throwaway root of its own (\(ViewerVersionStore.shared?.root.path ?? "none"))")
        expect(Viewers.sweepsAtLaunch(arguments: ["/Applications/Petal.app/Contents/MacOS/Petal"], headless: false), "the dock sweeps at launch")
        for words in [["--snapshot", "/tmp/x"], ["--viewer-check", "a.pdf"], ["--bench"], ["--mcp"], ["version"]] {
            expect(!Viewers.sweepsAtLaunch(arguments: ["/Applications/Petal.app/Contents/MacOS/Petal"] + words, headless: false), "\(words[0]) never sweeps")
        }
        expect(!Viewers.sweepsAtLaunch(arguments: ["/Applications/Petal.app/Contents/MacOS/Petal"], headless: true), "a headless run never sweeps")

        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appending(path: "Home")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let deck = URL(fileURLWithPath: ViewerPath.canonical(home.path) ?? home.path).appending(path: "Slow.pdf")
        try? FileManager.default.copyItem(at: source, to: deck)
        // A slow read: the viewer closes while it's still loading.
        ViewerLoader.duringRead = { _, _ in Thread.sleep(forTimeInterval: 1.5) }
        defer { ViewerLoader.duringRead = nil }
        var answer: Any?
        var refusal: String?
        let asked = Date()
        app.viewers.handle("petal_view", ["path": deck.path], caller: "check", live: { true }, { answer = $0 }, { refusal = $0 })
        wait(5) { app.viewers.open.contains { $0.url.path == deck.path } }
        guard let model = app.viewers.open.first(where: { $0.url.path == deck.path }) else { expect(false, "opened (set up)"); return false }
        expect(model.loading, "still loading (set up)")
        var place: ViewerModel.HereOutcome?
        model.herePlace(passage: false) { place = $0 }
        var selection: ViewerModel.Settled?
        model.whenIdentified { selection = $0 }
        app.viewers.closed(model)
        wait(3) { answer != nil || refusal != nil }
        expect(answer == nil && refusal == Viewers.closedText && Date().timeIntervalSince(asked) < 2.5,
               "closed while loading: petal_view answered at once that the viewer was closed (\(refusal ?? String(describing: answer)))")
        if case .closed? = place {} else { expect(false, "a place on its way: told closed (\(String(describing: place)))") }
        expect(selection == .closed, "a wait for the file's identity: told closed")
        var late: ViewerModel.LoadAnswer?
        model.whenLoaded(within: 5) { late = $0 }
        expect(late == .closed, "asked after closing: closed at once")
        pause(2)
        print("twentyfirst: " + (ok ? "closing a loading viewer settles every waiter (petal_view says it was closed); only the dock sweeps; the check's own versions root" : "failed"))
        return ok
    }

    /// Round 22: one transition owns the document's state. A file that vanishes (its identity, bookmark and path
    /// all gone) leaves no pages or place; closing during a slow vault check answers the place request at once, and
    /// the late result is ignored.
    private static func twentysecond(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("twentysecond: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appending(path: "Home")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let root = URL(fileURLWithPath: ViewerPath.canonical(home.path) ?? home.path)

        // Vanished: deleted, nothing at its path, its bookmark finding nothing.
        let gone = root.appending(path: "Gone.pdf")
        try? FileManager.default.copyItem(at: source, to: gone)
        let model = app.viewers.show(gone, front: false)
        wait(20) { !model.loading }
        expect(model.pageCount > 0 && model.fileAnchor() != nil, "loaded (set up)")
        try? FileManager.default.removeItem(at: gone)
        model.fileChanged()
        wait(5) { model.problem != nil }
        expect(model.problem == ViewerModel.notFoundText && model.pageCount == 0 && model.document == nil && model.thumbs.isEmpty && model.fileAnchor() == nil,
               "a file that vanished: no pages, nothing to anchor to (\(model.problem ?? "no problem"), \(model.pageCount) pages)")
        var vanished: ViewerModel.HereOutcome?
        model.herePlace(passage: false) { vanished = $0 }
        wait(2) { vanished != nil }
        if case .unidentified? = vanished {} else { expect(false, "and no place (\(String(describing: vanished)))") }
        app.viewers.closed(model)

        // Closing during a slow vault check: the place request answered at once, closed, and only once.
        let report = root.appending(path: "Report.pdf")
        try? FileManager.default.copyItem(at: source, to: report)
        let viewer = app.viewers.show(report, front: false)
        wait(20) { !viewer.loading }
        let text = PDFDocument(url: report)?.page(at: 0)?.string ?? ""
        let word = (text as NSString).range(of: "sample")
        viewer.selected(page: 0, bounds: CGRect(x: 72, y: 700, width: 60, height: 14), range: word, anchor: .zero)
        wait(5) { viewer.selection != nil }
        ViewerModel.vaultChecking = { Thread.sleep(forTimeInterval: 1.5) }
        defer { ViewerModel.vaultChecking = nil }
        var answers: [ViewerModel.HereOutcome] = []
        viewer.herePlace(passage: true) { answers.append($0) }
        pause(0.3)
        let closing = Date()
        app.viewers.closed(viewer)
        let took = Date().timeIntervalSince(closing)
        let first = answers.first
        pause(2.5)
        if case .closed? = first {} else { expect(false, "closed during the vault check: told closed (\(String(describing: first)))") }
        expect(took < 1.0 && answers.count == 1, "at once (never waiting for the vault check, 1.5 s), and the late vault result ignored (\(answers.count) answers)")
        print("twentysecond: " + (ok ? "a vanished file leaves no pages or place; closing during a vault check answers the place at once, once" : "failed"))
        return ok
    }

    /// Round 22: a move out of the allowed roots while a slow Office conversion runs stays refused: the conversion
    /// finishing later never brings the pages back.
    private static func refusedMidConversion(deck source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("refused: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appending(path: "Home")
        let outside = folder.appending(path: "Outside")
        for made in [home, outside] { try? FileManager.default.createDirectory(at: made, withIntermediateDirectories: true) }
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let deck = URL(fileURLWithPath: ViewerPath.canonical(home.path) ?? home.path).appending(path: "Deck.\(source.pathExtension)")
        try? FileManager.default.copyItem(at: source, to: deck)
        let away = URL(fileURLWithPath: ViewerPath.canonical(outside.path) ?? outside.path).appending(path: deck.lastPathComponent)
        let model = ViewerModel(url: deck, kind: ViewerKind.of(deck.path) ?? .quickLook(.slide))
        let gauge = Gauge()
        let moved = HangUp()
        // As its conversion starts: moved out of the allowed roots (a link left at its path), and the viewer told.
        ViewerLoads.converting = { step in
            gauge.add(step)
            guard step > 0, !moved.gone else { return }
            moved.gone = true
            try? FileManager.default.moveItem(at: deck, to: away)
            try? FileManager.default.createSymbolicLink(atPath: deck.path, withDestinationPath: away.path)
            model.fileChanged()
        }
        defer { ViewerLoads.converting = nil }
        model.load()
        wait(90) { moved.gone && gauge.running == 0 && !model.loading }
        pause(2)
        expect(moved.gone, "moved during the conversion (set up)")
        expect(model.problem == ViewerModel.cantShowText && model.pageCount == 0 && model.document == nil && !model.live && model.fileAnchor() == nil,
               "moved out of the allowed roots mid-conversion: stays refused (\(model.problem ?? "no problem"), \(model.pageCount) pages)")
        model.close()
        print("refused: " + (ok ? "a move out of the allowed roots during a slow conversion stays refused" : "failed"))
        return ok
    }

    /// Round 23: a set of versions is tied to the original it was made from. Deleted, then replaced: picking is
    /// held back with why (the strip, Use this, petal_view_pick), and the copies stay. The source swapped for a link
    /// out of the allowed places while versions are made: refused, nothing copied.
    private static func twentythird(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("twentythird: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appending(path: "Home")
        let outside = folder.appending(path: "Outside")
        for made in [home, outside] { try? FileManager.default.createDirectory(at: made, withIntermediateDirectories: true) }
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let root = URL(fileURLWithPath: ViewerPath.canonical(home.path) ?? home.path)
        let original = root.appending(path: "Original.pdf")
        try? FileManager.default.copyItem(at: source, to: original)
        let model = app.viewers.show(original, front: false)
        wait(20) { !model.loading }
        var made: ViewerVersionSet?
        model.makeVersions(["One", "Two"], asker: "pick-check") { if case .success(let set) = $0 { made = set } }
        wait(20) { made != nil }
        guard let set = made else { expect(false, "versions made (set up)"); return false }
        if case .waiting = set.pickState {} else { expect(false, "the original as it was: picks offered (set up)") }
        func pickAnswer() -> [String: Any]? {
            var told: [String: Any]?
            app.viewers.handle("petal_view_pick", ["set": set.id], caller: "pick-check", live: { true }, { told = $0 as? [String: Any] }, { _ in told = [:] })
            wait(5) { told != nil }
            return told
        }
        let copiesThere = { set.versions.allSatisfy { FileManager.default.fileExists(atPath: $0.url.path) } }

        // Deleted: picking held back, with why; the copies stay.
        try? FileManager.default.removeItem(at: original)
        model.fileChanged()
        wait(5) { model.problem != nil }
        expect(model.pickSuspended(set) == ViewerModel.originalChangedText, "the original deleted: picking held back with why")
        model.use(set.versions[0])
        expect(set.picked == nil, "Use this does nothing then")
        expect(pickAnswer()?["note"] as? String == ViewerModel.originalChangedText, "petal_view_pick answers why")
        expect(copiesThere(), "and the copies stay")

        // Replaced by another file at its path: still held back (another incarnation); the copies stay.
        try? pages(3, from: source)?.write(to: original)
        model.fileChanged()
        wait(20) { !model.loading && model.pageCount == 3 }
        expect(model.pageCount == 3 && model.pickSuspended(set) == ViewerModel.originalChangedText, "replaced: another file, picking still held back")
        model.use(set.versions[0])
        expect(set.picked == nil && pickAnswer()?["note"] as? String == ViewerModel.originalChangedText && copiesThere(), "nothing picked, why told, the copies kept")
        app.viewers.closed(model)

        // The source swapped for a link out of the allowed places while versions are made: refused, nothing copied.
        let sourceFile = root.appending(path: "Source.pdf")
        try? FileManager.default.copyItem(at: source, to: sourceFile)
        try? FileManager.default.copyItem(at: source, to: outside.appending(path: "Private.pdf"))
        let viewer = app.viewers.show(sourceFile, front: false)
        wait(20) { !viewer.loading }
        let setsBefore = Set((try? FileManager.default.contentsOfDirectory(atPath: ViewerVersionStore.location.path)) ?? [])
        ViewerModel.versionsSourceRead = { readable in
            try? FileManager.default.removeItem(at: readable)
            try? FileManager.default.createSymbolicLink(atPath: readable.path, withDestinationPath: outside.appending(path: "Private.pdf").path)
        }
        defer { ViewerModel.versionsSourceRead = nil }
        var outcome: Result<ViewerVersionSet, ViewerCopyError>?
        viewer.makeVersions(["One"], asker: "pick-check") { outcome = $0 }
        wait(20) { outcome != nil }
        if case .failure(.refused)? = outcome {} else { expect(false, "swapped for a link outside: refused (\(String(describing: outcome)))") }
        let setsAfter = Set((try? FileManager.default.contentsOfDirectory(atPath: ViewerVersionStore.location.path)) ?? [])
        expect(setsAfter == setsBefore, "and nothing copied")
        app.viewers.closed(viewer)
        print("twentythird: " + (ok ? "picks held back with why once the original is deleted or replaced, the copies kept; a source swapped for a link outside refused, nothing copied" : "failed"))
        return ok
    }

    /// Round 24: a viewer tool's answer is read again after its redaction, right before it's delivered. A pick whose
    /// original changes, or whose viewer closes, during a slow redaction is answered with why, never as a pick;
    /// petal_view answered as a viewer closes says it was closed.
    private static func twentyfourth(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("twentyfourth: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appending(path: "Home")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let root = URL(fileURLWithPath: ViewerPath.canonical(home.path) ?? home.path)
        /// A viewer on a copy of the sample with versions made and the first one picked.
        func picked(_ name: String) -> (model: ViewerModel, set: ViewerVersionSet, file: URL)? {
            let file = root.appending(path: name)
            try? FileManager.default.copyItem(at: source, to: file)
            let model = app.viewers.show(file, front: false)
            wait(20) { !model.loading }
            var made: ViewerVersionSet?
            model.makeVersions(["One", "Two"], asker: "late-check") { if case .success(let set) = $0 { made = set } }
            wait(20) { made != nil }
            guard let set = made else { return nil }
            model.use(set.versions[0])
            guard set.picked == set.versions[0].id else { return nil }
            return (model, set, file)
        }
        func toolCall(_ tool: String, _ args: [String: Any]) -> () -> (answer: [String: Any]?, refusal: String?) {
            var answer: [String: Any]?
            var refusal: String?
            app.viewers.handle(tool, args, caller: "late-check", live: { true }, { answer = $0 as? [String: Any] }, { refusal = $0 })
            return {
                wait(10) { answer != nil || refusal != nil }
                return (answer, refusal)
            }
        }
        // The redaction made slow (a vault read that waits): a second per answer.
        Viewers.shielding = { Thread.sleep(forTimeInterval: 1.0) }
        defer { Viewers.shielding = nil }

        // The original deleted while the pick's answer is redacted: answered with why, never the pick.
        guard let first = picked("First.pdf") else { expect(false, "a pick (set up)"); return false }
        let changed = toolCall("petal_view_pick", ["set": first.set.id])
        try? FileManager.default.removeItem(at: first.file)
        first.model.fileChanged()
        let late = changed()
        expect(late.answer?["picked"] is NSNull && late.answer?["note"] as? String == ViewerModel.originalChangedText,
               "the original changed during the redaction: answered with why, not the pick (\(String(describing: late.answer ?? [:])) \(late.refusal ?? ""))")
        app.viewers.closed(first.model)

        // The viewer closed while the pick's answer is redacted: answered closed, never the pick.
        guard let second = picked("Second.pdf") else { expect(false, "a second pick (set up)"); return false }
        let closing = toolCall("petal_view_pick", ["set": second.set.id])
        app.viewers.closed(second.model)
        let closed = closing()
        expect(closed.answer?["picked"] is NSNull && (closed.answer?["note"] as? String)?.contains("closed") == true,
               "the viewer closed during the redaction: answered closed, not the pick (\(String(describing: closed.answer ?? [:])) \(closed.refusal ?? ""))")

        // Unchanged all the while: the pick is told.
        guard let third = picked("Third.pdf") else { expect(false, "a third pick (set up)"); return false }
        let steady = toolCall("petal_view_pick", ["set": third.set.id])()
        expect((steady.answer?["picked"] as? [String: Any])?["id"] as? String == third.set.versions[0].id, "nothing changed: the pick is told")
        // petal_view answered as its viewer closes: said closed, never its pages.
        let viewing = toolCall("petal_view", ["path": third.file.path])
        pause(0.2)
        app.viewers.closed(third.model)
        let viewed = viewing()
        expect(viewed.answer == nil && viewed.refusal == Viewers.closedText, "petal_view as the viewer closes: said closed (\(viewed.refusal ?? String(describing: viewed.answer)))")
        print("twentyfourth: " + (ok ? "answers read again after their redaction: a pick whose original changed or whose viewer closed meanwhile is never told as a pick" : "failed"))
        return ok
    }

    /// Round 25: Quick Look is only ever given Petal's private copy of the checked bytes; a deck that becomes a link
    /// to somewhere outside the allowed places between two tries of a read is refused, and nothing outside is read
    /// for Quick Look or exported.
    private static func outsideBetweenTries(deck source: URL) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("outside: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appending(path: "Home")
        let outside = folder.appending(path: "Outside")
        for made in [home, outside] { try? FileManager.default.createDirectory(at: made, withIntermediateDirectories: true) }
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let deck = URL(fileURLWithPath: ViewerPath.canonical(home.path) ?? home.path).appending(path: "Deck.\(source.pathExtension)")
        let away = outside.appending(path: "Private.\(source.pathExtension)")
        try? FileManager.default.copyItem(at: source, to: deck)
        try? FileManager.default.copyItem(at: source, to: away)
        let given = Seen()
        ViewerQuickLook.exporting = { given.add($0.path) }
        defer { ViewerQuickLook.exporting = nil; ViewerLoader.duringRead = nil }

        // As it is: Quick Look gets a private copy in the viewer's own folder, never the original's path.
        let plain = ViewerLoader.read(deck, kind: .quickLook(.slide))
        if case .failed(let text) = plain.pages { expect(false, "the deck read (set up): \(text)") }
        expect(given.all.count == 1 && given.all.allSatisfy { $0.hasPrefix(ViewerExport.root.path + "/") && $0 != deck.path },
               "Quick Look is given Petal's private copy, never the original's path (\(given.all))")
        expect(plain.copy?.url.path == given.all.first && plain.fileID == ViewerFileID.of(deck.path), "the copy kept for Quick Look's own view; the identity the original's")

        // The first try sees it change (a save); before the second it's a link to a file outside: refused.
        let before = given.all.count
        ViewerLoader.duringRead = { url, attempt in
            guard attempt == 0 else { return }
            let temp = url.deletingLastPathComponent().appending(path: ".saving")
            try? FileManager.default.copyItem(at: source, to: temp)
            _ = rename(temp.path, url.path)
        }
        let tries = Tally()
        let swapped = ViewerLoader.read(deck, kind: .quickLook(.slide), current: {
            tries.add(0)
            if tries.all[0] == 2 {
                try? FileManager.default.removeItem(at: deck)
                try? FileManager.default.createSymbolicLink(atPath: deck.path, withDestinationPath: away.path)
            }
            return true
        })
        if case .failed(let text) = swapped.pages {
            expect(text == ViewerModel.cantShowText, "a link outside between tries: refused (\(text))")
        } else { expect(false, "a link outside between tries: refused") }
        expect((tries.all[0] ?? 0) >= 2, "a second try was made (set up)")
        expect(given.all.count == before && swapped.copy == nil && swapped.fileID == nil, "nothing of it copied, exported or given to Quick Look")
        print("outside: " + (ok ? "Quick Look only ever gets Petal's private copy; a link outside between tries is refused, nothing exported" : "failed"))
        return ok
    }

    /// Round 25: an answer made again while the document reloads says it's loading (the page asked for is never
    /// checked against the document before); a file renamed while the answer was redacted is told by its name now.
    private static func twentyfifth(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("twentyfifth: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = folder.appending(path: "Home")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let root = URL(fileURLWithPath: ViewerPath.canonical(home.path) ?? home.path)
        func toolCall(_ tool: String, _ args: [String: Any]) -> () -> (answer: [String: Any]?, refusal: String?) {
            var answer: [String: Any]?
            var refusal: String?
            app.viewers.handle(tool, args, caller: "mark-check", live: { true }, { answer = $0 as? [String: Any] }, { refusal = $0 })
            return {
                wait(15) { answer != nil || refusal != nil }
                return (answer, refusal)
            }
        }
        Viewers.shielding = { Thread.sleep(forTimeInterval: 1.0) }
        defer { Viewers.shielding = nil; ViewerLoader.duringRead = nil }

        // Renamed while the answer is redacted: told by its name now.
        let first = root.appending(path: "Before.pdf")
        try? FileManager.default.copyItem(at: source, to: first)
        let model = app.viewers.show(first, front: false)
        wait(20) { !model.loading }
        let renaming = toolCall("petal_view", ["path": first.path])
        pause(0.2)
        let renamed = root.appending(path: "After.pdf")
        try? FileManager.default.moveItem(at: first, to: renamed)
        model.fileChanged()
        let told = renaming()
        expect(told.answer?["opened"] as? String == "After.pdf", "renamed during the redaction: told by its name now (\(String(describing: told.answer?["opened"])) \(told.refusal ?? ""))")

        // A reload begins while the answer is redacted: the answer made again says it's loading, and the page asked
        // for isn't checked against the document before.
        let pageCount = model.pageCount
        let reloading = toolCall("petal_view", ["path": renamed.path, "page": pageCount + 7])
        pause(0.2)
        ViewerLoader.duringRead = { _, _ in Thread.sleep(forTimeInterval: 4.0) }
        try? pages(pageCount + 20, from: source)?.write(to: renamed)
        model.load()
        let during = reloading()
        expect(during.answer?["loading"] as? Bool == true && (during.answer?["note"] as? String)?.contains("still being read") == true,
               "made again while it reloads: says it's loading, no page checked against the document before (\(String(describing: during.answer ?? [:])))")
        ViewerLoader.duringRead = nil
        wait(20) { !model.loading }
        app.viewers.closed(model)
        print("twentyfifth: " + (ok ? "an answer made again while reloading says loading; a rename during the redaction is told by its name now" : "failed"))
        return ok
    }

    /// The eighth review: one path rule at every load and follow (a reload swapped to a link out of the home folder
    /// shows nothing); a refused save's snapshot is the whole note and comes back with its front matter; undoing the
    /// refused typing retires its snapshot.
    private static func eighth(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("eighth: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }

        // A file in the home folder, swapped for a link to one outside it: the reload refuses, nothing is shown.
        let home = folder.appending(path: "Home")
        let outside = folder.appending(path: "Outside")
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let kept = ViewerPath.home
        ViewerPath.home = home.path
        defer { ViewerPath.home = kept }
        let a = home.appending(path: "A.pdf")
        try? FileManager.default.copyItem(at: source, to: a)
        try? FileManager.default.copyItem(at: source, to: outside.appending(path: "X.pdf"))
        let model = ViewerModel(url: URL(fileURLWithPath: ViewerPath.canonical(a.path) ?? a.path), kind: .pdf)
        model.load()
        wait(20) { !model.loading }
        expect(model.pageCount > 0 && model.problem == nil, "a file in the home folder shows (set up)")
        try? FileManager.default.removeItem(at: a)
        try? FileManager.default.createSymbolicLink(atPath: a.path, withDestinationPath: outside.appending(path: "X.pdf").path)
        model.fileChanged()
        wait(5) { model.problem != nil }
        expect(model.problem == ViewerModel.cantShowText && model.document == nil && model.pageCount == 0, "swapped for a link out of home: \"This file can't be shown\", nothing loaded")
        model.load()
        wait(5) { model.loading == false }
        expect(model.problem == ViewerModel.cantShowText && model.document == nil, "and a reload refuses it too")
        model.close()
        ViewerPath.home = kept

        // A refused save: the whole note in the journal (its front matter too), and back with it after recovery.
        let noteID = "R-\(UUID().uuidString.prefix(6))"
        var file = NoteFile(id: noteID, created: Date().addingTimeInterval(-3600), body: "Before")
        var stick = NoteStick(kind: .file)
        stick.path = source.path
        file.places = [stick]
        let paper = PaperNote(file: file, url: folder.appending(path: "Notes/Inbox/Full.md"), notebook: "Inbox")
        app.paper.store.preview([], notebooks: [])
        func editor() -> (NoteEditorView.Coordinator, NoteTextView) {
            let view = NoteEditorView(paper: paper, style: NoteRich.Style(ink: .black, dim: .gray, petal: .systemPink, accent: .systemBlue), focus: false,
                                      height: { _ in }, save: { app.paper.write(paper.key, noteID: noteID, instance: "", body: $0, base: $1) },
                                      register: { _ in }, importPictures: { _ in }, escape: {},
                                      settled: { app.paper.settleUnsaved(paper.key, noteID: noteID, instance: "", saved: $0) })
            let coordinator = view.makeCoordinator()
            coordinator.body = "Before"
            coordinator.base = file.serialized()
            return (coordinator, NoteTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200)))
        }
        let journal = NoteJournal.file(noteID)
        let entry = { () -> NoteJournal.Entry? in
            var read: NoteJournal.Entry?
            NoteJournal.queue.sync { read = NoteJournal.read(journal) }
            return read
        }
        let (coordinator, text) = editor()
        text.string = "Before, typed"
        coordinator.flush(text)
        coordinator.marker.typed()
        coordinator.flush(text)
        let snapshot = entry().map { NoteFile.parse($0.text, fallbackID: "x", fallbackDate: Date()) }
        expect(snapshot?.id == noteID && snapshot?.places == file.places && snapshot?.body == "Before, typed", "refused: the whole note in the journal, front matter and all")
        let root = folder.appending(path: "Notes")
        try? FileManager.default.createDirectory(at: root.appending(path: "Inbox"), withIntermediateDirectories: true)
        let holding = folder.appending(path: "recovering")
        try? FileManager.default.createDirectory(at: holding, withIntermediateDirectories: true)
        NoteJournal.queue.sync { try? FileManager.default.copyItem(at: journal, to: holding.appending(path: journal.lastPathComponent)) }
        NoteJournal.recover(holding, root: root)
        let recovered = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "md" }.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
            .map { NoteFile.parse($0, fallbackID: "x", fallbackDate: Date()) }
        expect(recovered.contains { $0.id == noteID && $0.places == file.places && $0.body == "Before, typed" }, "put back with its front matter (its id and places)")

        // Undone back to what's saved: the refused typing's snapshot is retired.
        text.string = "Before"
        coordinator.marker.typed()
        coordinator.flush(text)
        expect(entry() == nil && !coordinator.marker.dirty, "undone to what's saved: its snapshot retired")
        print("eighth: " + (ok ? "one path rule at every load and follow, a refused save journaled whole and recovered with its front matter, an undo retiring it" : "failed"))
        return ok
    }

    /// The seventh review: refused typing in the journal at once and after a close or a quit (an editor dirty with no
    /// save waiting still hands its text over), put back by the next launch's recovery; and the open file following its
    /// own incarnation, whatever took its old path.
    private static func seventh(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("seventh: FAIL \(what)"); ok = false } }
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }

        // A note whose save is refused (its paper gone from the store meanwhile): what's typed goes into the journal.
        let noteID = "J-\(UUID().uuidString.prefix(6))"
        let paper = PaperNote(file: NoteFile(id: noteID, body: "Before"), url: folder.appending(path: "Notes/Inbox/Journal.md"), notebook: "Inbox")
        app.paper.store.preview([], notebooks: [])
        let editor = NoteEditorView(paper: paper, style: NoteRich.Style(ink: .black, dim: .gray, petal: .systemPink, accent: .systemBlue), focus: false,
                                    height: { _ in }, save: { app.paper.write(paper.key, noteID: noteID, instance: "", body: $0, base: $1) },
                                    register: { _ in }, importPictures: { _ in }, escape: {})
        let coordinator = editor.makeCoordinator()
        coordinator.body = "Before"
        coordinator.base = "---\nid: \(noteID)\n---\nBefore"
        let text = NoteTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        text.string = "Before, typed"
        coordinator.schedule(text)
        let journal = NoteJournal.file(noteID)
        // The snapshot is the whole note (its front matter too): its body is what's compared here.
        let flushedJournal = { () -> String? in
            var entry: NoteJournal.Entry?
            NoteJournal.queue.sync { entry = NoteJournal.read(journal) }
            return entry.map { NoteFile.parse($0.text, fallbackID: "x", fallbackDate: Date()).body }
        }
        wait(5) { flushedJournal() == "Before, typed" }
        expect(coordinator.marker.dirty && flushedJournal() == "Before, typed", "refused: in the journal at once, under its note's id")
        // More typed, then the editor closes before its next try (nothing waiting, still dirty): handed over now.
        text.string = "Before, typed, and more"
        coordinator.flush(text)
        expect(flushedJournal() == "Before, typed, and more", "closing: the dirty text handed to the journal, though no save was waiting")
        // Quitting (the desk flushes every editor's handle the same way).
        text.string = "Before, typed, and more, then quit"
        coordinator.flush(text)
        expect(flushedJournal() == "Before, typed, and more, then quit", "quitting: the same")
        // The next launch: put back from the journal into the notes' folder (a file of its own: its note isn't there).
        let root = folder.appending(path: "Notes")
        try? FileManager.default.createDirectory(at: root.appending(path: "Inbox"), withIntermediateDirectories: true)
        let holding = folder.appending(path: "recovering")
        try? FileManager.default.createDirectory(at: holding, withIntermediateDirectories: true)
        NoteJournal.queue.sync { try? FileManager.default.moveItem(at: journal, to: holding.appending(path: journal.lastPathComponent)) }
        NoteJournal.recover(holding, root: root)
        let recovered = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "md" }.compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        expect(recovered.contains { $0.contains("Before, typed, and more, then quit") }, "and put back by the next launch's recovery")

        // The open file follows its own incarnation: renamed, and a new file at its old path, it stays the one shown.
        let a = folder.appending(path: "A.pdf")
        try? FileManager.default.copyItem(at: source, to: a)
        let model = ViewerModel(url: a, kind: .pdf)
        model.load()
        wait(20) { !model.loading }
        let pages = model.pageCount
        let b = folder.appending(path: "B.pdf")
        try? FileManager.default.moveItem(at: a, to: b)
        if let one = PDFDocument(url: b) {
            one.removePage(at: 0)
            _ = one.write(to: a)
        }
        model.fileChanged()
        wait(3) { model.url.lastPathComponent == "B.pdf" && !model.loading }
        expect(model.url.lastPathComponent == "B.pdf" && model.pageCount == pages, "renamed: it follows the file, not the new one at its old path")
        // The original gone: the file at its path is accepted (as after a save that made a new file).
        try? FileManager.default.removeItem(at: b)
        let fresh = ViewerModel(url: a, kind: .pdf)
        fresh.load()
        wait(20) { !fresh.loading }
        try? FileManager.default.removeItem(at: a)
        try? FileManager.default.copyItem(at: source, to: a)
        fresh.fileChanged()
        wait(5) { fresh.pageCount == pages }
        expect(fresh.url.lastPathComponent == "A.pdf" && fresh.pageCount == pages, "its own file gone: the file at its path")
        model.close()
        fresh.close()
        print("seventh: " + (ok ? "refused typing journaled at once, after a close and a quit, and recovered; the open file follows its incarnation" : "failed"))
        return ok
    }

    /// The sixth review: a refused save keeping the real editor dirty until it lands; a folder switch saving and
    /// closing margin editors, the margin read only until it's done; viewer papers counted for picture retries; and
    /// a document still being read told as still loading, never as 0 pages.
    private static func sixth(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("sixth: FAIL \(what)"); ok = false } }
        // The editor: its save refused (the folder switching), then taken.
        let accept = HangUp()
        var saved: [String] = []
        let paper = PaperNote(file: NoteFile(id: "E1", body: "Before"), url: FileManager.default.temporaryDirectory.appending(path: "E1.md"), notebook: "Inbox")
        let editor = NoteEditorView(paper: paper, style: NoteRich.Style(ink: .black, dim: .gray, petal: .systemPink, accent: .systemBlue), focus: false,
                                    height: { _ in }, save: { body, _ in
                                        guard accept.gone else { return nil }
                                        saved.append(body)
                                        return "landed"
                                    }, register: { _ in }, importPictures: { _ in }, escape: {})
        let coordinator = editor.makeCoordinator()
        coordinator.body = "Before"
        let text = NoteTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        text.string = "Before and typed"
        coordinator.schedule(text)
        pause(1.2)
        expect(coordinator.marker.dirty && coordinator.body == "Before" && saved.isEmpty, "a refused save keeps the editor dirty, its words not taken as saved")
        accept.gone = true
        wait(4) { !saved.isEmpty }
        expect(saved == ["Before and typed"] && !coordinator.marker.dirty && coordinator.body == "Before and typed", "tried again, it lands")

        // The notes' folder switching: the margin's editor saved and closed first, the margin read only meanwhile.
        let model = app.viewers.show(source, front: false)
        var stick = NoteStick(kind: .file)
        stick.path = source.path
        var file = NoteFile(id: "S1", body: "A note with a picture\n![x](../Pictures/abc/p.png)")
        file.places = [stick]
        let note = PaperNote(file: file, url: FileManager.default.temporaryDirectory.appending(path: "Inbox/S1.md"), notebook: "Inbox")
        app.paper.store.preview([note], notebooks: [])
        model.openPaper(note)
        let flushed = HangUp()
        let handle = NoteEditorHandle()
        handle.flush = { flushed.gone = true }
        app.paper.editors[note.key] = handle
        expect(model.openKey == note.key && model.marginEditable, "open in the margin (set up)")
        // Pictures: the paper open in a margin on screen counts; covered, or turned over, it doesn't.
        expect(!NoteShelf.picturesOnScreen(model.picturesShown(visible: true)).isEmpty, "a viewer paper on screen counts for picture retries")
        expect(NoteShelf.picturesOnScreen(model.picturesShown(visible: false)).isEmpty, "covered or closed, it doesn't")
        model.face = .back
        expect(NoteShelf.picturesOnScreen(model.picturesShown(visible: true)).isEmpty, "turned over, its pictures aren't showing")
        model.face = .open
        app.viewers.folderSwitching(true)
        expect(flushed.gone && model.openKey == nil && !model.marginEditable, "a folder switch saves and closes the margin's editor first")
        model.openPaper(note)
        expect(model.openKey == nil, "read only until the new folder is ready")
        app.viewers.folderSwitching(false)
        model.openPaper(note)
        expect(model.openKey == note.key, "then it takes typing again")
        model.close(note.key, .transfer)
        app.paper.editors[note.key] = nil

        // Still being read: told so, never as 0 pages.
        let slow = ViewerModel(url: source, kind: .pdf)
        var ready: ViewerModel.LoadAnswer?
        slow.whenLoaded(within: 0.3) { ready = $0 }
        wait(1) { ready != nil }
        let told = app.viewers.told(slow)
        expect(ready == .stillLoading && told["loading"] as? Bool == true && told["pages"] == nil && told["slides"] == nil, "still loading at the limit: said so, no page count")
        model.whenLoaded(within: 20) { ready = $0 }
        wait(20) { ready == .loaded }
        let done = app.viewers.told(model)
        expect(done["loading"] == nil && (done["pages"] as? Int ?? 0) > 0, "read: its pages")
        model.close()
        print("sixth: " + (ok ? "a refused save stays dirty until it lands, a folder switch closes margin editors, viewer papers count for pictures, still loading is said" : "failed"))
        return ok
    }

    /// Versions made only while their asker is there and the viewer open: a hang-up or the viewer closing makes
    /// nothing show, and the copies go.
    private static func versions(_ source: URL, app: PetalApp) -> Bool {
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("versions: FAIL \(what)"); ok = false } }
        let root = ViewerVersionStore.location
        let before = Set((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? [])
        func make(_ model: ViewerModel, live: @escaping @Sendable () -> Bool = { true }, closeAtOnce: Bool = false) -> Result<ViewerVersionSet, ViewerCopyError>? {
            var result: Result<ViewerVersionSet, ViewerCopyError>?
            model.makeVersions(["One", "Two"], asker: "check", live: live) { result = $0 }
            if closeAtOnce { model.close() }
            wait(20) { result != nil }
            pause(0.5)
            return result
        }
        let left = { Set((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).subtracting(before) }
        // Versions are made only from the document as it's loaded: each model is loaded first, as a viewer is.
        func loaded() -> ViewerModel {
            let model = ViewerModel(url: source, kind: .pdf)
            model.load()
            wait(20) { !model.loading }
            return model
        }
        if case .failure(.cancelled)? = make(loaded(), live: { false }) {} else { expect(false, "a hung-up asker: nothing made") }
        if case .failure(.notLoaded)? = make(ViewerModel(url: source, kind: .pdf)) {} else { expect(false, "a document not read yet: nothing made") }
        let late = HangUp()
        let model = loaded()
        DispatchQueue.main.async { late.gone = true }
        if case .failure(.cancelled)? = make(model, live: { !late.gone }) {} else { expect(false, "hung up while copying: nothing shown") }
        expect(model.versions == nil && left().isEmpty, "and its copies gone")
        let closed = loaded()
        if case .failure(.cancelled)? = make(closed, closeAtOnce: true) {} else { expect(false, "the viewer closed while copying: nothing shown") }
        expect(closed.versions == nil && left().isEmpty, "and its copies gone")
        let open = loaded()
        if case .success(let set)? = make(open) {
            expect(set.versions.count == 2 && open.versions === set, "made and shown while it's open")
            try? FileManager.default.removeItem(at: set.folder)
            open.close()
        } else { expect(false, "made and shown while it's open") }
        print("versions: " + (ok ? "made only while asked and open; a hang-up or a closed viewer leaves nothing" : "failed"))
        return ok
    }

    /// "Open in Petal's viewer" goes through the one resolver: a place whose bookmark finds nothing opens nothing,
    /// even with a file at its old path.
    private static func opening(_ source: URL, app: PetalApp) -> Bool {
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("opening: FAIL \(what)"); ok = false } }
        let present = folder.appending(path: "Here.pdf")
        try? FileManager.default.copyItem(at: source, to: present)
        let gone = folder.appending(path: "Gone.pdf")
        try? FileManager.default.copyItem(at: source, to: gone)
        var broken = NoteStick(kind: .file)
        broken.path = present.path
        broken.bookmark = ViewerLoader.bookmark(gone)?.base64EncodedString() ?? ""
        try? FileManager.default.removeItem(at: gone)
        var good = NoteStick(kind: .file)
        good.path = present.path
        good.bookmark = ViewerLoader.bookmark(present)?.base64EncodedString() ?? ""
        func open(_ stick: NoteStick) -> Bool? {
            var opened: Bool?
            app.paper.openInViewer(stick) { opened = $0 }
            wait(20) { opened != nil }
            return opened
        }
        expect(open(broken) == false, "a bookmark that finds nothing: nothing opened, never the old path")
        expect(open(good) == true, "a place that resolves opens")
        print("opening: " + (ok ? "Open in Petal's viewer goes through the resolver" : "failed"))
        return ok
    }

    /// The viewer's tool answers through the vault's redaction: a file whose name holds a secret, opened through a
    /// link with an innocent name, is never named whole; version copies are named from redacted names; and nothing is
    /// told while the vault can't be read.
    private static func answers(_ source: URL, app: PetalApp) -> Bool {
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("answers: FAIL \(what)"); ok = false } }
        let secret = "petalcheck7Q2v9Lr4Xs"
        var key = VaultItem(kind: .apiKey, title: "Check key", sites: ["example.com"])
        key[.value] = secret
        VaultStore.standIn([key])
        defer { VaultStore.standUnreadable = false; VaultStore.standIn([]) }
        app.paper.previewReady()
        let named = folder.appending(path: "Report \(secret).pdf")
        try? FileManager.default.copyItem(at: source, to: named)
        let link = folder.appending(path: "Innocent.pdf")
        try? FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: named.path)
        func call(_ tool: String, _ args: [String: Any]) -> (answer: String?, refusal: String?) {
            var answer: String?
            var refusal: String?
            var done = false
            app.viewers.handle(tool, args, caller: "check", live: { true }, { value in
                answer = (try? JSONSerialization.data(withJSONObject: value)).map { String(decoding: $0, as: UTF8.self) } ?? "\(value)"
                done = true
            }, { text in refusal = text; done = true })
            wait(60) { done }
            return (answer, refusal)
        }
        let viewed = call("petal_view", ["path": link.path])
        expect(viewed.answer != nil && viewed.answer?.contains(secret) == false && viewed.answer?.contains("(hidden)") == true,
               "petal_view through a link: the file's name told redacted (\(viewed.answer ?? viewed.refusal ?? "nothing"))")
        let made = call("petal_view_versions", ["path": link.path, "names": ["Draft \(secret)", "Short"]])
        expect(made.answer != nil && made.answer?.contains(secret) == false, "versions: labels and paths told redacted (\(made.answer ?? made.refusal ?? "nothing"))")
        let copies = (try? FileManager.default.subpathsOfDirectory(atPath: ViewerVersionStore.location.path)) ?? []
        expect(!copies.contains { $0.contains(secret) } && copies.contains { $0.contains("(hidden)") }, "the copies' names never hold the secret")
        VaultStore.standUnreadable = true
        VaultStore.standIn([key])
        let closed = call("petal_view", ["path": link.path])
        expect(closed.answer == nil && closed.refusal == NoteShield.unreadable, "the vault unreadable: nothing told (\(closed.answer ?? closed.refusal ?? "nothing"))")
        let unmade = call("petal_view_versions", ["path": link.path, "names": ["Another"]])
        expect(unmade.answer == nil, "and no versions made")
        for model in app.viewers.open {
            if let folder = model.versions?.folder { try? FileManager.default.removeItem(at: folder) }
            model.close()
        }
        print("answers: " + (ok ? "redacted (a secret file name through a link, version labels and copies), nothing while the vault can't be read" : "failed"))
        return ok
    }

    /// The one file resolver, on throwaway copies: a note on a file whose path a new file took isn't on the new one;
    /// a sentence noted in Preview (Phase 1's passage on a file) is in the margin and the comments; a note on a file
    /// renamed since is exported with it.
    private static func places(_ source: URL, app: PetalApp) -> Bool {
        let folder = scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("places: FAIL \(what)"); ok = false } }
        let a = folder.appending(path: "A.pdf")
        try? FileManager.default.copyItem(at: source, to: a)
        /// A place as Petal makes one: its path, bookmark and the file's own identity.
        func place(_ kind: NoteStick.Kind, _ file: URL) -> NoteStick {
            var stick = NoteStick(kind: kind)
            stick.path = file.path
            stick.bookmark = ViewerLoader.bookmark(file)?.base64EncodedString() ?? ""
            stick.fileID = ViewerFileID.of(file.path)?.record(mac: app.paper.local.mac) ?? ""
            return stick
        }
        func paper(_ id: String, _ places: [NoteStick]) -> PaperNote {
            var file = NoteFile(id: id, body: "A made-up note \(id)")
            file.places = places
            return PaperNote(file: file, url: folder.appending(path: id + ".md"), notebook: "Inbox")
        }
        func margin(_ url: URL, notes expected: Int = 2) -> [String] {
            // Loaded as the viewer loads it: membership is worked out for the file's checked identity.
            let model = ViewerModel(url: URL(fileURLWithPath: ViewerPath.canonical(url.path) ?? url.path), kind: .pdf)
            model.load()
            wait(20) { !model.loading }
            model.refreshPlaces()
            // (None expected: there's nothing to wait for but the membership's own read.)
            if expected > 0 { wait(3) { model.notes.count == expected } } else { pause(1) }
            defer { model.close() }
            return model.notes.map(\.paper.noteID).sorted()
        }
        func export(_ url: URL) -> ViewerPDFComments.Outcome? {
            var result: ViewerPDFComments.Outcome?
            app.viewers.comments(url, opened: url.path, intoOriginal: false, caller: nil, { value in
                let wrote = (value as? [String: Any])?["wrote"] as? Int ?? 0
                let name = (value as? [String: Any])?["file"] as? String ?? ""
                result = .wrote(url.deletingLastPathComponent().appending(path: name), wrote)
            }, { result = .failed($0) })
            wait(20) { result != nil }
            return result
        }
        // A sentence noted in Preview: a passage on the file (no page), as Phase 1 makes it (its path, bookmark and
        // the file's identity, read with the window).
        let text = PDFDocument(url: a)?.page(at: 0)?.string ?? ""
        var sentence = place(.passage, a)
        sentence.quote = "Growth held steady"
        if let range = text.range(of: "Growth held steady") { sentence.after = String(text[range.upperBound...].prefix(20)) }
        let onA = place(.file, a)
        app.paper.store.preview([paper("P1", [sentence]), paper("P2", [onA])], notebooks: [])
        expect(margin(a) == ["P1", "P2"], "a Preview sentence and a file note are in the margin")
        if case .wrote(let copy, let count)? = export(a) {
            let highlights = PDFDocument(url: copy)?.page(at: 0)?.annotations.filter { $0.type == "Highlight" }.count ?? 0
            expect(count == 2 && highlights == 1, "both exported, the Preview sentence highlighted on its words")
            try? FileManager.default.removeItem(at: copy)
        } else { expect(false, "both exported") }
        // Renamed, then exported: its notes go with it.
        let b = folder.appending(path: "B.pdf")
        try? FileManager.default.moveItem(at: a, to: b)
        expect(margin(b) == ["P1", "P2"], "renamed: its notes follow it")
        if case .wrote(let copy, let count)? = export(b) {
            expect(count == 2, "renamed, then exported: both notes")
            try? FileManager.default.removeItem(at: copy)
        } else { expect(false, "renamed, then exported") }
        // Its old path taken by a new file: the notes stay with the renamed one, never on the new one.
        try? FileManager.default.copyItem(at: source, to: a)
        expect(margin(a, notes: 0).isEmpty, "a new file at the old path gets none of them")
        if case .failed? = export(a) {} else { expect(false, "and none of them are exported into it") }
        expect(margin(b) == ["P1", "P2"], "they're still on the file itself")
        print("places: " + (ok ? "one resolver: a Preview sentence, a renamed file and a reused path, in the margin and the comments" : "failed"))
        return ok
    }

    /// A Quick Look export whose result is dropped unused (a newer load) is cleaned up all the same.
    private static func cleanup(_ deck: URL) -> Bool {
        var folder: URL?
        var exported = false
        Viewers.queue.async {
            let pages = ViewerQuickLook.export(bytes: (try? Data(contentsOf: deck)) ?? Data(), name: deck.lastPathComponent, unit: .slide).pages
            if case .web(let preview) = pages { folder = preview.export?.folder; exported = true }
            // Dropped here, unused.
        }
        wait(60) { exported }
        guard let folder else { print("cleanup: FAIL the deck didn't export"); return false }
        wait(5) { !FileManager.default.fileExists(atPath: folder.path) }
        let ok = !FileManager.default.fileExists(atPath: folder.path)
        print("cleanup: " + (ok ? "an export dropped unused is removed" : "FAIL an export dropped unused was left behind"))
        return ok
    }

    /// A preview with a picture from the network loads nothing from it (a local server counts what reaches it);
    /// without the rule list the same preview does reach it, so the check means something.
    private static func remote() -> Bool {
        let server = LocalServer()
        guard let port = server.start() else { print("remote: FAIL no local server"); return false }
        func preview() -> ViewerWeb.Preview {
            let export = ViewerExport()
            let folder = export.folder.appending(path: "Sample.qlpreview")
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let html = "<html><body><p>Words of a sample document.</p><img src=\"http://127.0.0.1:\(port)/picture.png\" width=\"40\" height=\"40\"><p>More words.</p></body></html>"
            try? Data(html.utf8).write(to: folder.appending(path: "Preview.html"))
            return ViewerWeb.Preview(folder: folder, export: export, slides: false, width: 600, height: 800)
        }
        func pages(localOnly: Bool) -> Data?? {
            var result: Data??
            ViewerWeb.pages(preview(), localOnly: localOnly) { result = .some($0) }
            wait(40) { result != nil }
            return result
        }
        let blocked = pages(localOnly: true)
        pause(1)
        let reachedBlocked = server.hits
        _ = pages(localOnly: false)
        wait(2) { server.hits > reachedBlocked }
        let reachedOpen = server.hits - reachedBlocked
        server.stop()
        let ok = (blocked ?? nil) != nil && reachedBlocked == 0 && reachedOpen > 0
        print("remote: " + (ok ? "nothing loaded from the network (without the rule list: \(reachedOpen) reached it)" : "FAIL \(reachedBlocked) requests reached the network with the rule list, \(reachedOpen) without; pages \(blocked.map { $0 != nil } ?? false)"))
        return ok
    }

    /// A page Petal AI made (petal_show's window) is only shown: what it names on the network is never asked for (a
    /// picture, a style, a frame, a page to go on to), and its own script doesn't run. The same local server counts.
    private static func madePage() -> Bool {
        let server = LocalServer()
        guard let port = server.start() else { print("page: FAIL no local server"); return false }
        let folder = FileManager.default.temporaryDirectory.appending(path: "petal-page-check-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let out = "http://127.0.0.1:\(port)"
        let html = """
            <!doctype html><html><head><meta charset="utf-8"><title>As written</title>
            <link rel="stylesheet" href="\(out)/style.css"><meta http-equiv="refresh" content="0;url=\(out)/next">
            <script>document.title = "A script ran"; new Image().src = "\(out)/script.png"; fetch("\(out)/fetch");</script></head>
            <body><p>Words of a page.</p><img src="\(out)/picture.png" width="40" height="40"><iframe src="\(out)/frame"></iframe>
            <form action="\(out)/form"><input name="a"></form></body></html>
            """
        let file = folder.appending(path: "page.html")
        try? Data(html.utf8).write(to: file)
        let window = PageWindow()
        window.load(file, title: "A page", show: false)
        pause(0.2)
        wait(20) { !window.isLoading }
        pause(2)
        var title: String?
        window.web.evaluateJavaScript("document.title") { value, _ in title = value as? String ?? "" }
        wait(5) { title != nil }
        let at = window.web.url
        window.close()
        let reached = server.hits
        server.stop()
        let ok = reached == 0 && title == "As written" && at?.isFileURL == true && at?.lastPathComponent == "page.html"
        print("page: " + (ok ? "a page Petal AI made loads nothing from the network and runs no script"
                             : "FAIL \(reached) requests reached the network; the title reads “\(title ?? "nothing")”; the window is at \(at?.absoluteString ?? "nowhere")"))
        return ok
    }

    /// A TCP listener on 127.0.0.1 that counts connections (the check's stand-in for the network).
    final class LocalServer: @unchecked Sendable {
        private var socketFD: Int32 = -1
        private let lock = NSLock()
        private var count = 0
        var hits: Int { lock.withLock { count } }

        func start() -> UInt16? {
            socketFD = socket(AF_INET, SOCK_STREAM, 0)
            guard socketFD >= 0 else { return nil }
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            address.sin_port = 0
            let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            guard bound == 0, listen(socketFD, 8) == 0 else { return nil }
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socketFD, $0, &length) } }
            let fd = socketFD
            Thread.detachNewThread { [self] in
                while true {
                    let client = accept(fd, nil, nil)
                    if client < 0 { return }
                    lock.withLock { count += 1 }
                    close(client)
                }
            }
            return UInt16(bigEndian: address.sin_port)
        }

        func stop() { if socketFD >= 0 { close(socketFD); socketFD = -1 } }
    }

    /// An off-screen viewer window on a throwaway PDF whose first page has "Growth held steady" (never ordered in).
    private static func window(_ url: URL, app: PetalApp) -> Bool {
        let model = ViewerModel(url: url, kind: .pdf)
        let window = ViewerWindow(model: model)
        window.setFrame(NSRect(origin: CGPoint(x: -4000, y: -4000), size: ViewerLook.size), display: false)
        model.load()
        wait(20) { !model.loading && model.pdfView != nil }
        window.contentView?.layoutSubtreeIfNeeded()
        pause(1)
        guard let view = model.pdfView, let page = view.document?.page(at: 0), let text = page.string,
              let found = text.range(of: "Growth held steady") else {
            print("window: the PDF view didn't come up (\(model.pageCount) pages)")
            return false
        }
        var ok = true
        func expect(_ condition: Bool, _ what: String) { if !condition { print("window: FAIL \(what)"); ok = false } }
        expect(model.pageCount == 2 && model.current == 0, "two pages, the first shown")
        // A selection offers a Note with its page, bounds, and the page's whole text, read off the main thread; an
        // older selection's answer never lands over a newer one's.
        if let other = text.range(of: "A sample report") {
            view.setCurrentSelection(page.selection(for: NSRange(other, in: text)), animate: false)
        }
        let selection = page.selection(for: NSRange(found, in: text))
        view.setCurrentSelection(selection, animate: false)
        expect(model.selection == nil, "the page's text isn't read on the main thread (the selection waits for it)")
        wait(3) { model.selection?.quote == "Growth held steady" }
        pause(0.5)
        expect(model.selection?.page == 0 && model.selection?.quote == "Growth held steady" && model.selection?.pageText == text, "the selection's page and words")
        // A new selection starting: the one before (and its Note) gone at once, the new one only once its read is in.
        if let other = text.range(of: "second half") {
            view.setCurrentSelection(page.selection(for: NSRange(other, in: text)), animate: false)
            expect(model.selection == nil, "the old selection cleared at once, its Note hidden")
            wait(3) { model.selection != nil }
            expect(model.selection?.quote == "second half", "the new one offered once read")
            view.setCurrentSelection(selection, animate: false)
            wait(3) { model.selection?.quote == "Growth held steady" }
        }
        // The passage as the vault check cuts it from the whole page.
        if let chosen = model.selection, let cut = ViewerSecrets.passage(chosen.pageText, range: chosen.range, secrets: []) {
            expect(cut.quote == "Growth held steady" && cut.after.hasPrefix(" through"), "the passage cut from the page's text")
        } else { expect(false, "the passage cut from the page's text") }
        // A note on those words, saved with coordinates that are wrong now: its highlight is where the words are.
        guard let bounds = model.selection?.bounds else { return false }
        var stick = NoteStick(kind: .file)
        stick.path = url.path
        stick.page = 1
        stick.bounds = [5, 5, 40, 10]
        stick.quote = "Growth held steady"
        stick.after = " through the second half."
        var file = NoteFile(id: "W1", body: "A made-up note")
        file.places = [stick]
        var gone = NoteStick(kind: .file)
        gone.path = url.path
        gone.page = 1
        gone.bounds = [72, 600, 100, 14]
        gone.quote = "Words this page doesn't have"
        var lost = NoteFile(id: "W2", body: "A note whose passage moved")
        lost.places = [gone]
        let notes = [PaperNote(file: file, url: FileManager.default.temporaryDirectory.appending(path: "W1.md"), notebook: "Inbox"),
                     PaperNote(file: lost, url: FileManager.default.temporaryDirectory.appending(path: "W2.md"), notebook: "Inbox")]
        app.paper.store.preview(notes, notebooks: [])
        model.selection = nil
        // Places with a path and nothing else (written by hand): the file at that path (the one resolver).
        model.refreshPlaces()
        wait(3) { model.notes.count == 2 }
        model.resolvePassages()
        window.contentView?.layoutSubtreeIfNeeded()
        wait(3) { model.highlights[notes[0].key] != nil && model.passages[notes[1].key] != nil }
        let words = ViewerGeometry.window(view.convert(bounds, from: page), in: view)
        let mark = model.highlights[notes[0].key] ?? .zero
        expect(abs(mark.minX - words.minX) < 1 && abs(mark.minY - words.minY) < 1 && mark.width > 10, "the highlight is on the passage's words, not its old coordinates")
        expect(model.passages[notes[1].key] == .moved && model.highlights[notes[1].key] == nil && model.spot(notes[1], gone).page == nil,
               "a passage that isn't there any more: moved, on the file, no highlight")
        expect(model.documentFrame.contains(mark), "inside the document")
        expect(abs(model.documentFrame.minY - ViewerLook.bar) < 1,
               "the pages start right under the bar: places are in SwiftUI's space, the title bar's safe area taken off")
        let layout = ViewerMarginView.placed(model, model.notes, visible: ViewerLook.size.height - ViewerLook.bar)
        expect(layout.spots[notes[0].key].map { abs($0.y + ViewerLook.bar - model.docScroll - (mark.midY - 28)) < 1 || $0.y == ViewerLook.marginTop } == true,
               "lined up with its passage")
        expect(layout.spots[notes[1].key] != nil, "the moved one still in the margin")
        // The margin scrolled moves the pages with it (as far as they had scrolled already: PDFKit shows the first
        // page's top, past the break above it), and back.
        let start = model.docScroll
        model.marginScrolled(120)
        wait(1) { abs(model.docScroll - 120) < 1 }
        expect(abs(model.docScroll - 120) < 1, "the pages follow the margin (\(model.docScroll))")
        let moved = model.highlights[notes[0].key] ?? .zero
        expect(abs((mark.minY - moved.minY) - (120 - start)) < 1.5, "the passage moved up with them (\(mark.minY) → \(moved.minY), from \(start))")
        model.marginScrolled(0)
        wait(1) { model.docScroll < 1 }
        // A note made through a link to the PDF is on this file (by its identity, never its path's spelling).
        let linkFolder = scratch()
        defer { try? FileManager.default.removeItem(at: linkFolder) }
        let link = linkFolder.appending(path: "Linked.pdf")
        try? FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: url.path)
        var linked = NoteStick(kind: .file)
        linked.path = link.path
        var throughLink = NoteFile(id: "W3", body: "A note made through a link")
        throughLink.places = [linked]
        // An id-less note (a Markdown file made elsewhere): open in the margin, then given its own id.
        var idless = NoteFile(id: NoteShelf.fallbackID(relativePath: "Inbox/Handwritten.md"), body: "Written by hand")
        idless.places = [linked]
        var handwritten = PaperNote(file: idless, url: FileManager.default.temporaryDirectory.appending(path: "Handwritten.md"), notebook: "Inbox")
        handwritten.instance = "1:42"
        // An empty note just made (in the viewer or on the desk): handed between them, never let go of.
        let draft = PaperNote(file: { var f = NoteFile(id: "W5", body: ""); f.places = [linked]; return f }(),
                              url: FileManager.default.temporaryDirectory.appending(path: "W5.md"), notebook: "Inbox")
        app.paper.store.preview(notes + [PaperNote(file: throughLink, url: FileManager.default.temporaryDirectory.appending(path: "W3.md"), notebook: "Inbox"), handwritten, draft],
                                notebooks: [])
        model.refreshPlaces()
        wait(3) { model.notes.contains { $0.paper.noteID == "W3" } }
        expect(model.notes.contains { $0.paper.noteID == "W3" }, "a note made through a link shows")
        app.paper.fresh.insert(draft.key)
        model.openPaper(draft)
        app.paper.releaseFromViewer(draft)
        expect(model.openKey == nil && app.paper.fresh.contains(draft.key) && app.paper.store.paper(draft.key) != nil,
               "handed from the viewer to the desk: the empty draft stays")
        app.paper.faces[draft.key] = .open
        model.openPaper(draft)
        expect(model.openKey == draft.key && app.paper.faces[draft.key] == .folded && app.paper.fresh.contains(draft.key) && app.paper.store.paper(draft.key) != nil,
               "handed from the desk to the viewer: the empty draft stays")
        model.close(draft.key, .transfer)
        app.paper.faces[draft.key] = nil
        app.paper.fresh.remove(draft.key)
        // Notes turned off: the paper open in the margin is saved and closed, the margin gone; on again, it's back.
        model.openPaper(handwritten)
        app.config.set("notes", false)
        model.notesChanged()
        expect(model.openKey == nil && !model.marginOn && app.paper.heldByViewer.isEmpty, "notes off: the margin and its editor closed")
        app.config.set("notes", true)
        model.notesChanged()
        expect(model.marginOn, "notes on again: the margin shows")
        model.openPaper(handwritten)
        expect(model.openKey == handwritten.key && app.paper.heldByViewer[handwritten.holder] != nil, "open in the margin, held by its identity")
        app.paper.identityChanged(holder: handwritten.holder, "W4")
        var given = handwritten
        given.file.id = "W4"
        app.paper.releaseFromViewer(given)
        expect(model.openKey == nil && app.paper.heldByViewer.isEmpty, "given its own id, the desk opening it still closes it in the margin")
        // A folded paper's corner turns that paper over (opened first), never the one open.
        let linkPaper = PaperNote(file: throughLink, url: FileManager.default.temporaryDirectory.appending(path: "W3.md"), notebook: "Inbox")
        model.openPaper(handwritten)
        model.flip(linkPaper)
        expect(model.openKey == linkPaper.key && model.face == .back, "the corner used turns its own paper over")
        model.flip(linkPaper)
        expect(model.openKey == linkPaper.key && model.face == .open, "and back")
        model.close(linkPaper.key, .transfer)
        // Renamed while its editor is open: the same margin paper (its editor and typing kept), and its last save
        // lands on the note as it is now.
        let before = model.paperID(linkPaper)
        var renamedPaper = linkPaper
        renamedPaper.url = FileManager.default.temporaryDirectory.appending(path: "W3 renamed.md")
        app.paper.store.preview([renamedPaper, handwritten], notebooks: [])
        expect(model.paperID(renamedPaper) == before, "renamed: the same margin paper, so its editor and what's typed stay")
        let target = NoteShelf.saveTarget(key: linkPaper.key, noteID: "W3", instance: "", papers: app.paper.store.notes.map { ($0.key, $0.noteID, $0.instance, $0.version) },
                                          current: app.paper.store.currentID)
        expect(target == renamedPaper.key, "the editor's final save goes to the renamed note")
        // A reload keeps the page shown (PDFKit resetting its page on the new document is never taken for the
        // person's scrolling), and a page asked for during it is the one shown after.
        let shownIndex = { () -> Int? in model.pdfView.flatMap { view in view.currentPage.flatMap { view.document?.index(for: $0) } } }
        model.go(to: 1)
        wait(1) { model.current == 1 && shownIndex() == 1 }
        let firstDocument = model.document
        model.load()
        wait(20) { !model.loading && model.document !== firstDocument && model.pdfView?.document === model.document }
        window.contentView?.layoutSubtreeIfNeeded()
        wait(5) { model.current == 1 && shownIndex() == 1 }
        pause(0.3)
        expect(model.current == 1 && shownIndex() == 1, "a reload keeps the page shown (current \(model.current + 1), view \(shownIndex().map { $0 + 1 } ?? 0))")
        let again = model.document
        model.load()
        model.ask(page: 1)
        wait(20) { !model.loading && model.document !== again && model.pdfView?.document === model.document }
        window.contentView?.layoutSubtreeIfNeeded()
        wait(5) { model.current == 0 && shownIndex() == 0 }
        pause(0.3)
        expect(model.current == 0 && shownIndex() == 0, "a page asked for during a reload is the one shown after (current \(model.current + 1), view \(shownIndex().map { $0 + 1 } ?? 0))")
        print("window: " + (ok ? "PDF view, selection read off the main thread, passages found by their words, highlight, margin and pages in step, a link's note, ownership across an id change, the old selection cleared at once, an empty draft kept across a hand-off, notes off closing the margin, the right paper flipped, a rename keeping its editor, a reload keeping its page and the page asked for during it" : "failed"))
        window.close()
        return ok
    }
}
