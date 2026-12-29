import AppKit
import SwiftUI

/// `Petal --notes-desk-check`: the notes on the screen driven as the person uses them, headless, on throwaway folders
/// (its own settings, Application Support and notes' folder; a made-up empty vault; no socket; the Trash replaced by
/// a folder of its own). The real desk (`NoteDesk`, started as `--helpers-check` starts it) with made-up windows in
/// front (`previewScene`, then the desk's own `refresh`, which applies them as a read of what's in front), notes made
/// through the desk as ⌃⌥N makes them, typed into with each paper's own editor (in its panel, never ordered in), and
/// laid out by the real `layout`. Nothing is shown, read from the person's apps, narrowed or moved.
///
/// One line per step; exits non-zero when any fails.
@MainActor
enum NotesDeskCheck {
    static func run() -> Never {
        Headless.on = true
        let checker = DeskChecker()
        exit(checker.run() == 0 ? 0 : 1)
    }
}

@MainActor
private final class DeskChecker {
    let fm = FileManager.default
    let root: URL, config: URL, support: URL, notes: URL, trash: URL
    let app: PetalApp
    var failures = 0
    private var problems: [String] = []

    var desk: NoteDesk { app.paper }

    init() {
        let made = URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: "petal-notes-desk-check-\(getpid())")
        try? FileManager.default.createDirectory(at: made, withIntermediateDirectories: true)
        let real = made.path.withCString { realpath($0, nil) }.map { pointer -> String in
            defer { free(pointer) }
            return String(cString: pointer)
        } ?? made.path
        root = URL(fileURLWithPath: real)
        config = root.appending(path: "config")
        support = root.appending(path: "support")
        notes = root.appending(path: "notes")
        trash = root.appending(path: "trash")
        for folder in [config, support, notes, trash] { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        // Its own folders, before anything reads a setting or a file of Petal's.
        setenv("PETAL_CONFIG_DIR", config.path, 1)
        setenv("PETAL_SUPPORT_DIR", support.path, 1)
        setenv("PETAL_NOTES", notes.path, 1)
        guard Config.folder.path == config.path, Config.supportFolder.path == support.path else {
            print("FAIL  set up: Petal's folders were read before the check could point them at its own; nothing was run")
            exit(1)
        }
        let settings: [String: Any] = ["aiProviders": [String](), "notes": true]
        try? JSONSerialization.data(withJSONObject: settings).write(to: config.appending(path: "settings.json"))
        VaultStore.standIn([])
        // A note let go goes to a Trash of the check's own, never the person's.
        let trash = self.trash
        NoteStore.toTrash = { url in
            (try? FileManager.default.moveItem(at: url, to: trash.appending(path: UUID().uuidString + "-" + url.lastPathComponent))) != nil
        }
        app = PetalApp()
    }

    @discardableResult
    func wait(_ seconds: Double, until done: () -> Bool = { false }) -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while true {
            if done() { return true }
            if Date() >= end { return false }
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        }
    }

    func expect(_ ok: Bool, _ what: @autoclosure () -> String) {
        if !ok { problems.append(what()) }
    }

    func step(_ number: String, _ title: String, _ body: () -> String) {
        problems = []
        let detail = body()
        let shown = NSApp.windows.filter(\.isVisible)
        expect(shown.isEmpty, "a window came on screen: " + shown.map { "\(Swift.type(of: $0)) \($0.frame)" }.joined(separator: ", "))
        if problems.isEmpty {
            print("ok    \(number)  \(title): \(detail)")
        } else {
            failures += 1
            print("FAIL  \(number)  \(title): " + problems.joined(separator: "; "))
        }
    }

    // MARK: Made-up windows

    /// A made-up window of a made-up app, in front.
    func front(_ window: CGWindowID, frame: CGRect) {
        let scene = NoteScene(mac: desk.local.mac, app: "com.example.editor", pid: 4242, window: window, title: "A made-up window \(window)")
        var read = ClaudePanel.FrontRead()
        read.window = window
        read.title = scene.title
        read.frame = frame
        desk.previewScene(scene, read: read)
        desk.refresh()
    }

    func stick(_ window: CGWindowID) -> NoteStick {
        var stick = NoteStick(kind: .window)
        stick.mac = desk.local.mac
        stick.app = "com.example.editor"
        stick.pid = 4242
        stick.window = window
        stick.title = "A made-up window \(window)"
        return stick
    }

    /// The editor in a paper's own panel, once SwiftUI made it.
    func editor(_ key: String) -> NoteTextView? {
        func find(_ view: NSView?) -> NoteTextView? {
            guard let view else { return nil }
            if let text = view as? NoteTextView { return text }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        return find(desk.benchPanel(key)?.contentView)
    }

    func trashed() -> Int { ((try? fm.contentsOfDirectory(atPath: trash.path)) ?? []).count }

    /// The main screen's visible area in Accessibility's coordinates (y down from the main screen's top).
    var screen: CGRect {
        let main = Screens.all.first
        let visible = main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 875)
        let height = main?.frame.height ?? 900
        return CGRect(x: visible.minX, y: height - visible.maxY, width: visible.width, height: visible.height)
    }

    // Give AppKit a key view without ordering a window on screen.
    private final class GridWindow: NSWindow {
        override var isKeyWindow: Bool { true }
    }

    private struct GridPage: View {
        let papers: [PaperNote]
        let focused: (NotesGrid.Identity) -> Void
        let shown: (CGRect) -> Void
        @State private var position = ScrollPosition(edge: .top)

        var body: some View {
            HStack {
                TextField("Search", text: .constant("")).frame(width: 100)
                ScrollDown {
                    NotesGrid(papers: papers, cover: nil, across: false, now: Date()) { id in
                        focused(id)
                        position.scrollTo(id: id)
                    }
                    .onGeometryChange(for: CGRect.self) { geometry in
                        geometry.bounds(of: .scrollView(axis: .vertical)) ?? .zero
                    } action: { shown($0) }
                }
                .scrollPosition($position)
            }
        }
    }

    /// 5. Enter from either end, then move farther than the visible rows in each direction.
    func followGridFocus() {
        step("5", "the grid follows its keyboard focus") {
            let now = Date()
            let papers = (1...36).map { number in
                let file = NoteFile(id: "test\(number)", created: now, modified: now, body: "Note \(number)")
                return PaperNote(file: file, url: notes.appending(path: "Note \(number).md"), notebook: "Test")
            }
            let window = GridWindow(contentRect: CGRect(x: 0, y: 0, width: 640, height: 370), styleMask: [.titled], backing: .buffered, defer: false)
            var focused: NotesGrid.Identity?
            var visible = CGRect.zero
            let page = GridPage(papers: papers, focused: { focused = $0 }, shown: { visible = $0 })
            let host = NSHostingView(rootView: page.environment(app))
            window.contentView = host
            defer { window.contentView = nil }
            WindowBench.settle(window, seconds: 0.1)
            window.recalculateKeyViewLoop()
            guard let search = host.nextValidKeyView as? NSTextField, window.makeFirstResponder(search) else {
                expect(false, "no search field before the grid")
                return ""
            }
            WindowBench.settle(window, seconds: 0.05)

            @MainActor func send(_ code: UInt16, _ key: String, _ flags: NSEvent.ModifierFlags) {
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                                                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                context: nil, characters: key, charactersIgnoringModifiers: key,
                                                isARepeat: false, keyCode: code)!
                    window.sendEvent(event)
                }
                WindowBench.settle(window, seconds: 0.1)
            }

            send(48, "\u{19}", .shift)
            expect(focused == papers.last.map(NotesGrid.Identity.init), "Shift-Tab didn't reach the last paper")
            // The window isn't the application's key window. Ask AppKit to leave the last key view directly.
            window.selectNextKeyView(nil)
            WindowBench.settle(window, seconds: 0.1)
            expect(search.currentEditor() != nil, "the last paper didn't yield to search")
            send(48, "\t", [])
            expect(focused == NotesGrid.Identity(papers[0]), "Tab didn't reach the first paper")

            let cell = NotesGrid.cell, pitch = cell + NotesGrid.gap
            let columns = NoteLibrary.columns(width: visible.width, cell: cell, gap: NotesGrid.gap)
            guard 8 * columns < papers.count else { expect(false, "grid has too few rows"); return "" }
            var row = 0
            for down in [true, false] {
                for _ in 0..<8 {
                    row += down ? 1 : -1
                    send(down ? 125 : 126, down ? "\u{f701}" : "\u{f700}", [.function, .numericPad])
                    let target = CGRect(x: 0, y: CGFloat(row) * pitch, width: cell, height: cell)
                    guard wait(1, until: {
                        _ = WindowBench.frame(window)
                        return focused == NotesGrid.Identity(papers[row * columns]) && visible.contains(target)
                    }) else {
                        expect(false, "focus didn't move to a visible paper in row \(row + 1)")
                        return ""
                    }
                }
            }
            return "both ends reachable, focused paper wholly visible eight rows down and back"
        }
    }

    // MARK: Steps

    func run() -> Int {
        defer { try? fm.removeItem(at: root) }
        var entered = false
        desk.startHeadless(root: notes) { entered = true }
        guard wait(30, until: { entered && self.desk.acceptsChanges }) else {
            print("FAIL  set up: the notes' folder never became ready")
            return 1
        }
        typedThenLeft()
        roomMade()
        openedToWrite()
        atItsSentence()
        followGridFocus()
        pasteFollowUps()
        return failures
    }

    /// 1. A new note written in just before its window is left (within the editor's half second): kept, with what
    /// was typed. One left empty goes (to the check's own Trash).
    func typedThenLeft() {
        step("1", "a new note written in just before its window is left") {
            let frame = CGRect(x: screen.minX + 60, y: screen.minY + 40, width: 700, height: 500)
            front(81, frame: frame)
            guard let paper = desk.make(on: stick(81)) else { expect(false, "no note was made"); return "" }
            let key = paper.key
            wait(5) { self.editor(key) != nil }
            guard let text = editor(key) else { expect(false, "its editor was never made"); return "" }
            text.setSelectedRange(NSRange(location: 0, length: 0))
            text.insertText("Milk", replacementRange: text.selectedRange())
            // Straight away, before its save: another window in front.
            front(82, frame: frame.offsetBy(dx: 40, dy: 0))
            wait(1.5)
            let kept = desk.store.notes.first { $0.noteID == paper.noteID }
            expect(kept != nil, "the note written in went to the Trash")
            expect(kept?.file.body.contains("Milk") == true, "what was typed isn't in it: \(kept?.file.body ?? "(gone)")")
            // The same with nothing typed: it goes.
            front(81, frame: frame)
            let before = trashed()
            guard let empty = desk.make(on: stick(81)) else { expect(false, "no second note was made"); return "" }
            wait(0.3)
            front(82, frame: frame.offsetBy(dx: 40, dy: 0))
            wait(5) { self.trashed() > before }
            expect(desk.store.notes.first { $0.noteID == empty.noteID } == nil && trashed() == before + 1, "an empty new note left behind wasn't let go")
            // Find the first note again without its window.
            front(82, frame: frame)
            let library = app.notesWindow.model
            library.query = "Milk"
            defer { library.query = "" }
            let hits = library.found(library.query)
            guard hits.count == 1, let hit = hits.first, hit.noteID == paper.noteID else {
                expect(false, "search didn't return the note just written")
                return ""
            }
            desk.openStandalone(hit.key, fromLibrary: true)
            expect(wait(5) { self.editor(hit.key)?.string.contains("Milk") == true }, "the search result didn't reopen with its words")
            desk.fold(hit.key)
            return "kept, found and reopened with its words; an empty one let go"
        }
    }

    /// 2. A note opened on a window as wide as the screen, then the window narrowed for it (as Petal narrows it, the
    /// desk reading the window again): the paper sits in the room made, beside the window, where it was before the
    /// window narrowed. Then folded, opened again, and the window given back its width.
    func roomMade() {
        step("2", "a note on a full-width window, then the window narrowed for it") {
            let wide = CGRect(x: screen.minX, y: screen.minY + 5, width: screen.width, height: screen.height - 10)
            front(91, frame: wide)
            guard let paper = desk.make(on: stick(91)) else { expect(false, "no note was made"); return "" }
            let key = paper.key
            wait(0.3)
            guard let first = paperFrame(key) else { expect(false, "it was never placed"); return "" }
            guard let target = NoteRoom.narrowed(window: wide, visible: screen, note: PaperLook.openWidth, margin: PaperLook.margin) else {
                expect(false, "a full-width window wasn't to be narrowed")
                return ""
            }
            front(91, frame: target)
            wait(0.3)
            guard let after = paperFrame(key) else { expect(false, "it was no longer placed"); return "" }
            expect(abs(after.minX - (target.maxX + NoteRoom.gap)) < 1, "not beside the narrowed window: paper at \(after.minX), window ends at \(target.maxX)")
            expect(abs(after.minX - first.minX) < 1, "it moved sideways as the window narrowed: \(first.minX) → \(after.minX)")
            desk.fold(key)
            wait(0.3)
            let folded = paperFrame(key)
            expect(folded.map { abs($0.minX - (target.maxX + NoteRoom.gap)) < 1 } == true, "folded, it isn't beside the window: \(String(describing: folded))")
            desk.faces[key] = .open
            desk.layout()
            wait(0.3)
            let reopened = paperFrame(key)
            expect(reopened.map { abs($0.minX - (target.maxX + NoteRoom.gap)) < 1 } == true, "opened again, it isn't beside the window: \(String(describing: reopened))")
            desk.hide(key)
            front(91, frame: wide)
            return "beside the window at \(Int(after.minX)), as before it narrowed"
        }
    }

    /// 3. A folded note clicked: it opens with the cursor in it, so what's typed next goes into it with no second click.
    func openedToWrite() {
        step("3", "a folded note clicked opens ready to write in") {
            let frame = CGRect(x: screen.minX + 60, y: screen.minY + 40, width: 700, height: 500)
            front(101, frame: frame)
            guard let paper = desk.make(on: stick(101), body: "Milk") else { expect(false, "no note was made"); return "" }
            // (Its file is named by its words once it's saved: its key changes with it.)
            var key: String { desk.store.notes.first { $0.noteID == paper.noteID }?.key ?? paper.key }
            wait(1)
            wait(5) { self.editor(key) != nil }
            desk.fold(key)
            wait(5) { self.editor(key) == nil }
            expect(editor(key) == nil, "folded, it still has its editor")
            for time in 1...5 {
                desk.open(key)
                wait(2) { self.editor(key).map { $0.window?.firstResponder === $0 } ?? false }
                expect(editor(key).map { $0.window?.firstResponder === $0 } == true, "opened (time \(time)), its editor hasn't the cursor")
                desk.fold(key)
                wait(5) { self.editor(key) == nil }
            }
            desk.hide(key)
            return "the cursor is in it each time"
        }
    }

    /// 4. A note on a selected sentence: at the sentence's line from its first layout, before the window is searched.
    func atItsSentence() {
        step("4", "a note on a sentence opens at its line") {
            let frame = CGRect(x: screen.minX + 60, y: screen.minY + 40, width: 700, height: 600)
            let file = root.appending(path: "page.txt").path
            var scene = NoteScene(mac: desk.local.mac, app: "com.example.editor", pid: 4242, window: 111, title: "page.txt")
            scene.file = file
            var read = ClaudePanel.FrontRead()
            read.window = 111
            read.title = scene.title
            read.frame = frame
            desk.previewScene(scene, read: read)
            desk.refresh()
            var on = stick(111)
            on.kind = .passage
            on.path = file
            on.quote = "the third line"
            guard let paper = desk.make(on: on, words: CGRect(x: frame.minX + 40, y: frame.minY + 300, width: 200, height: 18)) else { expect(false, "no note was made"); return "" }
            guard let now = paperFrame(paper.key) else { expect(false, "it was never placed"); return "" }
            expect(abs(now.minY - (frame.minY + 300)) < 60, "its sentence is \(300) down the window, the paper \(Int(now.minY - frame.minY))")
            desk.hide(paper.key)
            return "\(Int(now.minY - frame.minY)) points down, its sentence 300"
        }
    }

    /// The note's own editor, pasteboard and files of the check's own. No copy or paste on the general board.
    func pasteFollowUps() {
        step("6", "paste Sayzen follow-ups, undo, redo and reopen") {
            front(121, frame: CGRect(x: screen.minX + 60, y: screen.minY + 40, width: 700, height: 500))
            let original = "# Project review\nAdd tasks here\n\nNext meeting on Monday"
            guard let paper = desk.make(on: stick(121), body: String(original.dropLast())) else { expect(false, "no note was made"); return "" }
            var saved: PaperNote? { desk.store.notes.first { $0.noteID == paper.noteID } }
            var key: String { saved?.key ?? paper.key }
            defer { desk.hide(key) }
            // The paper gives its editor the keyboard asynchronously. Undo routes to it only once it has it.
            guard wait(5, until: { self.editor(key).map { $0.window?.firstResponder === $0 } == true }),
                  let text = editor(key), let panel = text.window else { expect(false, "no focused editor"); return "" }
            text.insertText("y", replacementRange: NSRange(location: text.string.utf16.count, length: 0))
            expect(wait(2) { text.history.canUndo && text.history.groupingLevel == 0 }, "prior typing wasn't undoable")
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            let labels = ["Mira: Send the draft by Friday", "İpek: Gözden geçir 👋", "Confirm A & B < v2"]
            let tasks = labels.map { "- [ ] " + $0 }.joined(separator: "\n")
            let item = NSPasteboardItem()
            item.setString(labels.joined(separator: "\n\n\n\n"), forType: .string)
            let list = #"<ul data-type="taskList" data-pm-slice="3 3 []" class="sz-open-tasks-v1-3">"#
            item.setString(list + "<li>Mira</li><li>İpek</li><li>Confirm</li></ul>", forType: .html)
            board.prepareForNewContents(with: .currentHostOnly)
            guard board.writeObjects([item]) else { expect(false, "no private pasteboard item"); return "" }
            text.setSelectedRange((text.string as NSString).range(of: "Add tasks here"))
            WindowBench.capture(panel, "before")
            let expected = original.replacingOccurrences(of: "Add tasks here", with: tasks)
            @MainActor func body(_ view: NoteTextView) -> String { NoteBlock.body(NoteRich.blocks(view.textStorage!)) }
            expect(text.pasteSpecial(from: board) && body(text) == expected, "tasks didn't replace the selection")
            expect(wait(2) { text.history.groupingLevel == 0 }, "paste didn't finish")
            expect(panel.firstResponder === text && text.tryToPerform(Selector(("undo:")), with: nil)
                   && body(text) == original && text.history.canUndo, "one Undo didn't restore the selection and keep prior typing")
            expect(text.tryToPerform(Selector(("redo:")), with: nil) && body(text) == expected, "Redo didn't restore the tasks")
            guard wait(6, until: { saved?.file.body == expected && !self.desk.store.working }) else {
                expect(false, "tasks were not saved")
                return ""
            }
            WindowBench.capture(panel, "after")
            desk.fold(key)
            expect(wait(5) { self.editor(key) == nil }, "the editor didn't close")
            desk.open(key)
            expect(wait(5) { self.editor(key).map { $0 !== text && body($0) == expected } == true }, "the saved checklist didn't reopen")
            return "three tasks in the original note, saved and reopened"
        }
    }

    /// Where a paper is placed (Accessibility's coordinates), from its panel less the shadow's margin (headless, a
    /// panel is placed and never ordered in).
    func paperFrame(_ key: String) -> CGRect? {
        guard let panel = desk.benchPanel(key), desk.faces[key] != nil, panel.alphaValue > 0 else { return nil }
        let height = Screens.all.first?.frame.height ?? 0
        let paper = panel.frame.insetBy(dx: PaperLook.margin, dy: PaperLook.margin)
        return CGRect(x: paper.minX, y: height - paper.maxY, width: paper.width, height: paper.height)
    }
}
