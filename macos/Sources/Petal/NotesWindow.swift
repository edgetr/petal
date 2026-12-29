import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// A note dragged out of the Petal Notes window or a notebook's stack: its id (declared in build.sh's Info.plist).
    static let petalNote = UTType(exportedAs: "tech.edgetr.petal.note")
}

extension NSPasteboard.PasteboardType {
    static let petalNote = NSPasteboard.PasteboardType(UTType.petalNote.identifier)
}

/// A note as something to drag: its id, and its words for anything else that takes text.
@MainActor
enum NoteDrag {
    static func provider(_ paper: PaperNote) -> NSItemProvider {
        let provider = NSItemProvider()
        let id = Data(paper.noteID.utf8)
        provider.registerDataRepresentation(forTypeIdentifier: UTType.petalNote.identifier, visibility: .ownProcess) { done in
            done(id, nil)
            return nil
        }
        return provider
    }
}

/// The Petal Notes window: every note, by notebook (its cover first, then a grid of its notes, or its canvas), the
/// views across notebooks (Coming back, Watching, Helpers at work) and search. A window of Liquid Glass like the
/// settings, opened from Petal's icon in the Dock and the menu bar's mark. Everything it changes goes
/// through the notes' own paths (each note's session, the one move, a notebook's cover); nothing here writes a file.
@MainActor
final class NotesWindow {
    private(set) var window: NSWindow?
    let model = NotesModel()

    var isOpen: Bool { window?.isVisible ?? false }

    func show(_ shelf: NoteLibrary.Shelf? = nil) {
        // An explicit shelf (a notebook's stack, its link) is shown as asked: never an earlier search over it.
        if let shelf {
            model.shelf = shelf
            model.query = ""
        }
        let window = self.window ?? make()
        if !window.isVisible { window.setGlassContent(NotesWindowView(model: model).environment(PetalApp.shared)) }
        PetalWindow.bringForward(window)
    }

    /// Whether a Private notebook's note shows in it (Petal's own pictures leave it out then).
    /// The window shows a Private notebook's note now (its page, a search hit, a view): Petal's own pictures leave it
    /// out (NotePrivacy.excludedWindows), and, as a best effort only, macOS is asked not to share it.
    func showingPrivate(_ hidden: Bool) {
        showsPrivate = hidden
        window?.sharingType = hidden ? .none : .readOnly
    }

    private(set) var showsPrivate = false

    private func make() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1220, height: 748),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 820, height: 560)
        window.title = "Petal Notes"
        window.isExcludedFromWindowsMenu = true   // the Window menu has its own Petal Notes, with its shortcut
        window.center()
        window.letContentGoWhenClosed()
        self.window = window
        return window
    }
}

/// What the window shows: which shelf, the search, and the notebook's canvas as last read.
@MainActor @Observable
final class NotesModel {
    var shelf: NoteLibrary.Shelf = .notebook(NoteShelf.inbox)
    var query = ""
    var searching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// The canvas showing (its notebook and what its file says), read off the main thread: only while the folder's
    /// session it was read in is the one in use (a switch shows nothing of another folder's canvas).
    private var shownCanvas: (session: RootSession, notebook: String, layout: NoteCanvas?)?
    var canvas: (notebook: String, layout: NoteCanvas?)? {
        get { shownCanvas.flatMap { store.current($0.session) ? ($0.notebook, $0.layout) : nil } }
        set { shownCanvas = newValue.map { (store.session, $0.notebook, $0.layout) } }
    }
    /// While a note, area or words are dragged: where they are now, not written until the drag ends.
    var dragging: [String: NoteCanvas.Spot] = [:]
    /// The sidebar, hidden in a canvas to give it the whole window.
    var sidebar = true

    var desk: NoteDesk { PetalApp.shared.paper }
    var store: NoteStore { desk.store }

    /// Every note as the window weighs them (iCloud's other versions left out: their paper shows them), with what
    /// its search looks through folded once. Worked out for the notes as they are and kept until they change, so a
    /// character typed in the search, a notebook picked or a row hovered never goes through every note's words again.
    struct Index {
        var papers: [PaperNote] = []
        var items: [NoteLibrary.Item] = []
        var folded: [NoteText.Folded] = []
        var modified: [Date] = []
    }
    @ObservationIgnored private var kept: (session: ObjectIdentifier, version: Int, index: Index)?

    var index: Index {
        // (`notes` read first, so the window is drawn again when they change.)
        let notes = store.notes
        let session = ObjectIdentifier(store.session), version = store.notesVersion
        if let kept, kept.session == session, kept.version == version { return kept.index }
        var made = Index()
        made.papers = notes.filter { $0.version == nil }
        made.items = made.papers.map { NoteLibrary.Item(notebook: $0.notebook, file: $0.file) }
        made.folded = made.items.map { item in
            NoteLibrary.searched(item, requests: item.file.asks.map(\.words))
        }
        made.modified = made.items.map(\.file.modified)
        kept = (session, version, made)
        return made
    }

    /// The person's search over every note (NoteLibrary.search), newest first.
    func found(_ query: String) -> [PaperNote] {
        let index = index
        return NoteLibrary.search(query, folded: index.folded, modified: index.modified).map { index.papers[$0] }
    }

    /// The canvas of `notebook`, read again (after any read of the notes' folder: another Mac may have moved things).
    func loadCanvas(_ notebook: String) {
        let captured = store.session
        store.canvas(notebook) { [weak self] layout in
            guard let self, self.store.current(captured), case .notebook(let now) = self.shelf, NoteLibrary.same(now, notebook) else { return }
            self.canvas = (notebook, layout)
        }
    }

    /// One change to the canvas, made on its file as it is then (NoteStore.editCanvas); shown at once.
    /// `at`: when the person made it (kept through any wait for a note's id).
    func edit(_ notebook: String, _ edit: NoteCanvas.Edit, at: Double = Date().timeIntervalSince1970) {
        guard desk.takesChanges() else { return }
        // A notebook not here yet (its folder not read): nothing changes on screen that couldn't be kept.
        guard store.canvasEditable(notebook) else { return desk.tell("Waiting for \(notebook) to download: its canvas can be changed once it's here.") }
        if let current = canvas, NoteLibrary.same(current.notebook, notebook), let layout = current.layout {
            canvas = (notebook, layout.applyingMerged([NoteCanvas.Stamped(edit, at: at)]))
        }
        let captured = store.session
        store.editCanvas(notebook, edit, at: at) { [weak self] saved in
            guard let self, self.store.current(captured), let saved, let current = self.canvas, NoteLibrary.same(current.notebook, notebook) else { return }
            self.canvas = (notebook, saved)
        }
    }

    /// An area moved with the notes in it, saved as one: every note by its own id (an id-less one given its id first,
    /// as a single move is); when any can't get one, nothing is saved and the preview snaps back.
    func moveGroup(_ notebook: String, area: NoteCanvas.Area, notes moves: [String: NoteCanvas.Spot]) {
        final class Waiting { var resolved: [String: String] = [:]; var left = 0 }
        let waiting = Waiting()
        let at = Date().timeIntervalSince1970   // the gesture's own time, kept through the wait
        // Any id not landed in its file yet (none, being written, or its write failed) is waited for.
        let idless = moves.keys.filter { !NoteShelf.lasting($0, pending: store.pendingIDs) }
        let captured = store.session
        let finish = { [weak self] in
            guard let self, self.store.current(captured) else { return }
            for id in moves.keys { self.dragging[id] = nil }
            guard let ids = CanvasQueue.groupMove(Array(moves.keys), resolved: waiting.resolved, pending: self.store.pendingIDs) else {
                return self.desk.tell("Petal couldn't give every note in that area an id of its own yet, so the area stayed where it was.")
            }
            self.edit(notebook, .area(area), at: at)
            for (old, spot) in moves { if let id = ids[old] { self.edit(notebook, .move(id, spot), at: at) } }
        }
        guard !idless.isEmpty else { return finish() }
        waiting.left = idless.count
        for id in idless {
            let done = { (new: String?) in
                if let new { waiting.resolved[id] = new }
                waiting.left -= 1
                if waiting.left == 0 { finish() }
            }
            guard let paper = store.notes.first(where: { $0.noteID == id && $0.version == nil }) else { done(nil); continue }
            store.ensureID(paper.key) { done($0) }
        }
    }

    /// An arrow between two notes, by their own ids (each given one first when its file has none).
    func arrow(from: PaperNote, to: PaperNote) {
        let notebook = from.notebook
        let at = Date().timeIntervalSince1970   // the gesture's own time, kept through the waits
        withID(from) { [weak self] a in
            self?.withID(to) { b in self?.edit(notebook, .arrow(.init(id: UUID().uuidString, from: a, to: b)), at: at) }
        }
    }

    /// A note's own id once it's in its file: at once when it is, else after `ensureID` (an id-less note given one, or
    /// an id still being written, or whose write failed, waited for until it lands); never an id-less note's path.
    private func withID(_ paper: PaperNote, _ then: @escaping @MainActor (String) -> Void) {
        guard !NoteShelf.lasting(paper.noteID, pending: store.pendingIDs) else { return then(paper.noteID) }
        let captured = store.session
        store.ensureID(paper.key) { [weak self] id in
            guard let self, self.store.current(captured), let id, !NoteShelf.needsID(id) else { return }
            then(id)
        }
    }

    /// A note's spot moved on the canvas: kept by its own id, given one first when its file has none (nothing lasting
    /// is kept by an id-less note's path).
    func move(_ paper: PaperNote, to spot: NoteCanvas.Spot) {
        let notebook = paper.notebook
        let at = Date().timeIntervalSince1970   // the gesture's own time: a later move always wins, whatever waited
        withID(paper) { [weak self] id in self?.edit(notebook, .move(id, spot), at: at) }
    }

    // MARK: Notebooks

    func newNotebook() {
        words(about: nil, "New notebook", "Name it", value: "") { name, _ in
            let colors = ["#a550a7", "#f74f9e", "#f7821b", "#ffc600", "#62ba46", "#8c8c8c", "#007aff"]
            let made = self.store.ensureNotebook(name, color: colors[self.store.notebooks.count % colors.count])
            self.shelf = .notebook(made)
        }
    }

    /// What a dialog was opened about: the notes' folder's session it was opened in, and the notebook (its binding
    /// then, and its name now) when it's about one.
    struct Asked {
        let session: RootSession
        let binding: NotebookBinding?
        let notebook: String
    }

    /// The one way the window asks the person anything (every dialog, alert or sheet): the folder's session and the
    /// notebook's binding are captured before it opens, and its answer is applied only while both still hold (the
    /// same folder in use, and the binding still finding that notebook, by its name now); else nothing is done, and
    /// the person is told. A notebook not read yet asks nothing.
    func dialog<Answer>(about notebook: String?, _ show: () -> Answer?, then apply: (Answer, Asked) -> Void) {
        guard desk.takesChanges() else { return }
        let session = store.session
        let binding = notebook.flatMap { store.binding($0) }
        if let notebook, binding == nil { return desk.tell("\(notebook) isn't read yet. Try again in a moment.") }
        guard let answer = show() else { return }
        guard store.current(session) else { return desk.tell("The notes folder changed meanwhile, so nothing was done.") }
        guard let binding, let notebook else { return apply(answer, Asked(session: session, binding: nil, notebook: "")) }
        guard case .found(let now) = store.resolve(binding) else {
            return desk.tell("\(notebook) changed meanwhile (it isn't the same notebook now), so nothing was done.")
        }
        apply(answer, Asked(session: session, binding: binding, notebook: now))
    }

    /// A few words asked for, through `dialog`.
    func words(about notebook: String?, _ title: String, _ message: String, value: String, then apply: (String, Asked) -> Void) {
        dialog(about: notebook, { Self.askWords(title, message, value: value) }, then: apply)
    }

    func rename(_ book: Notebook) {
        // Inbox is where notes go first, and Petal makes it again when it's gone: it keeps its name.
        guard !NoteLibrary.same(book.name, NoteShelf.inbox) else { return desk.tell("Inbox keeps its name: it's where notes go first.") }
        words(about: book.name, "Rename \(book.name)", "Its new name:", value: book.name) { name, asked in
            guard name != book.name, let binding = asked.binding else { return }
            self.renameAsked(book, to: name, as: (asked.session, binding))
        }
    }

    private func renameAsked(_ book: Notebook, to name: String, as captured: (session: RootSession, binding: NotebookBinding)) {
        // What's typed in its notes is saved first, and the rename waits for it (and anything else being written).
        for paper in store.notes where NoteLibrary.same(paper.notebook, book.name) { desk.editors[paper.key]?.flush() }
        let wasDefault = NoteLibrary.same(desk.defaultNotebook, book.name)
        whenSettled(book.name, as: captured) { [weak self] now, binding in self?.store.renameNotebook(now, to: name, binding: binding) { [weak self] made in
            guard let self, let made else { return }
            if wasDefault { PetalApp.shared.config.set("notesNotebook", made) }
            self.desk.renamedNotebook(book.name, to: made)
            if case .notebook(let now) = self.shelf, NoteLibrary.same(now, book.name) { self.shelf = .notebook(made) }
        } }
    }

    /// `then` once none of a notebook's notes has work under way (looked at again for up to five seconds, never
    /// waited on); still busy by then, it runs anyway and the store says why it can't. The notebook is captured as
    /// it is now (the folder's session and its NotebookBinding): if the folder in use or the notebook's identity
    /// changes meanwhile, nothing is done, and the person is told.
    func whenSettled(_ notebook: String, as captured: (session: RootSession, binding: NotebookBinding)?,
                     then: @escaping @MainActor (String, NotebookBinding) -> Void) {
        guard let captured else { return desk.tell("\(notebook) isn't read yet. Try again in a moment.") }
        settle(notebook, captured.binding, captured.session, tries: 25, then: then)
    }


    private func settle(_ notebook: String, _ binding: NotebookBinding, _ captured: RootSession, tries: Int,
                        then: @escaping @MainActor (String, NotebookBinding) -> Void) {
        guard store.current(captured), case .found(let now) = store.resolve(binding) else {
            return desk.tell("\(notebook) changed meanwhile (another notes folder, or it isn't the same notebook), so nothing was done.")
        }
        guard tries > 0, store.notebookBusy(now) else { return then(now, binding) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            MainActor.assumeIsolated { self.settle(notebook, binding, captured, tries: tries - 1, then: then) }
        }
    }

    func makeDefault(_ book: Notebook) { PetalApp.shared.config.set("notesNotebook", book.name) }

    func setPrivate(_ book: Notebook, _ on: Bool) {
        guard desk.takesChanges() else { return }
        store.setCover(book.name, fields: ["private": on ? "true" : ""])
        desk.refreshPanels()
    }

    func setView(_ book: Notebook, _ view: NoteLibrary.View) {
        guard desk.takesChanges() else { return }
        store.setCover(book.name, fields: ["view": view == .canvas ? "canvas" : ""])
        if view == .canvas { loadCanvas(book.name) }
    }

    /// Asked first; all of it to the Trash (never deleted), its notes put away first. The default notebook stays.
    func trash(_ book: Notebook) {
        guard !NoteLibrary.same(desk.defaultNotebook, book.name), !NoteLibrary.same(book.name, NoteShelf.inbox) else {
            return desk.tell(NoteLibrary.same(book.name, NoteShelf.inbox) ? "Inbox stays: it's where notes go first."
                             : "\(book.name) is your default notebook: make another the default first.")
        }
        // The notebook as the person sees it now: what's confirmed is this one, in this notes folder.
        dialog(about: book.name, { Self.confirmTrash(book) }) { _, asked in
            guard let binding = asked.binding else { return }
            self.trashAsked(book, as: (asked.session, binding))
        }
    }

    private func trashAsked(_ book: Notebook, as captured: (session: RootSession, binding: NotebookBinding)) {
        for paper in store.notes where NoteLibrary.same(paper.notebook, book.name) {
            desk.editors[paper.key]?.flush()
            desk.hide(paper.key)
        }
        whenSettled(book.name, as: captured) { [weak self] now, binding in self?.store.trashNotebook(now, binding: binding) { [weak self] done in
            guard let self, done else { return }
            if case .notebook(let now) = self.shelf, NoteLibrary.same(now, book.name) { self.shelf = .notebook(self.desk.defaultNotebook) }
        } }
    }

    /// Only through `dialog`: never opened on its own. True when the person said Move to Trash.
    private static func confirmTrash(_ book: Notebook) -> Bool? {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "Move “\(book.name)” to the Trash?"
        alert.informativeText = book.count == 0 ? "It has no notes." : "Its \(book.count == 1 ? "note goes" : "\(book.count) notes go") with it. You can put it back from the Trash."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn ? true : nil
    }

    /// Only through `words` (and so `dialog`): never opened on its own.
    private static func askWords(_ title: String, _ message: String, value: String) -> String? {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = value
        alert.accessoryView = field
        alert.addButton(withTitle: value.isEmpty ? "Make" : "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        let name = alert.runModal() == .alertFirstButtonReturn ? field.stringValue.trimmingCharacters(in: .whitespaces) : ""
        return name.isEmpty ? nil : name
    }
}

// MARK: - The look

/// The window's colors: the sketch's in light, their dark counterparts in dark. Paper stays paper.
struct NotesLook: Equatable {
    let dark: Bool
    var sidebar: Color { dark ? Color(white: 0.16) : Color(.sRGB, red: 0xf1 / 255.0, green: 0xf1 / 255.0, blue: 0xf4 / 255.0) }
    var main: Color { dark ? Color(white: 0.11) : .white }
    var line: Color { dark ? Color(white: 0.24) : Color(.sRGB, red: 0xe2 / 255.0, green: 0xe2 / 255.0, blue: 0xe6 / 255.0) }
    var text: Color { dark ? Color(white: 0.9) : Color(white: 0.2) }
    var dim: Color { Color(white: dark ? 0.7 : 0.38) }
    var field: Color { dark ? Color(white: 0.22) : Color(.sRGB, red: 0xe4 / 255.0, green: 0xe4 / 255.0, blue: 0xe9 / 255.0) }
    var picked: Color { dark ? Color.white.opacity(0.09) : Color.black.opacity(0.07) }
    var toggle: Color { dark ? Color(white: 0.2) : Color(.sRGB, red: 0xec / 255.0, green: 0xec / 255.0, blue: 0xf0 / 255.0) }
    var toggleOn: Color { dark ? Color(white: 0.34) : .white }
    var canvas: Color { dark ? Color(white: 0.13) : Color(.sRGB, red: 0xfa / 255.0, green: 0xfa / 255.0, blue: 0xfa / 255.0) }
    var dots: Color { dark ? Color(white: 0.24) : Color(.sRGB, red: 0xdc / 255.0, green: 0xdc / 255.0, blue: 0xe2 / 255.0) }
    var faded: Color { dark ? Color.white.opacity(0.06) : Color.black.opacity(0.05) }
}

// MARK: - The window's view

struct NotesWindowView: View {
    @Environment(PetalApp.self) private var app
    @Environment(\.colorScheme) private var scheme
    @Environment(\.snapshotting) private var snapshotting
    let model: NotesModel
    var now = Date()
    /// Snapshots: where the files live, as words (live: the notes' folder).
    var rootPath: String? = nil
    /// The page's scroll view, put back at its top when it shows other notes.
    @State private var top = ScrollPosition(edge: .top)
    @FocusState private var searchFocused: Bool

    private var look: NotesLook { NotesLook(dark: scheme == .dark) }
    private var store: NoteStore { app.paper.store }


    private var book: Notebook? {
        guard case .notebook(let name) = model.shelf else { return nil }
        return store.notebook(name) ?? store.notebook(app.paper.defaultNotebook) ?? store.notebooks.first
    }

    private var canvasShowing: Bool { !model.searching && book?.view == .canvas }

    /// Whether a Private notebook's note is showing (its page, a search hit, a view across notebooks): the window is
    /// left out of Petal's own pictures while it is (and macOS asked not to share it, a best effort only).
    private var showingPrivate: Bool {
        let books = store.privateBooks
        guard !books.isEmpty else { return false }
        let all = model.index
        let shown: [PaperNote]
        if model.searching { shown = model.found(model.query) }
        else if let book { return book.isPrivate }
        else { shown = NoteLibrary.listed(model.shelf, all.items, now: now).map { all.papers[$0] } }
        return shown.contains { paper in books.contains { NoteLibrary.same($0, paper.notebook) } }
    }

    var body: some View {
        let showingPrivate = self.showingPrivate
        HStack(spacing: 0) {
            if model.sidebar || !canvasShowing {
                sidebar.frame(width: 240).focusSection()
                Rectangle().fill(look.line).frame(width: 1)
            }
            main
        }
        .background(look.main)
        .ignoresSafeArea()
        .onAppear { app.notesWindow.showingPrivate(showingPrivate) }
        .onChange(of: showingPrivate) { _, on in app.notesWindow.showingPrivate(on) }
        .onChange(of: store.reads) { _, _ in if canvasShowing, let book { model.loadCanvas(book.name) } }
        .onChange(of: book?.name) { _, name in if canvasShowing, let name { model.loadCanvas(name) } }
        .onChange(of: canvasShowing) { _, on in if on, let book { model.loadCanvas(book.name) } }
        .onAppear { if canvasShowing, let book { model.loadCanvas(book.name) } }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        let files = model.index.items
        let books = store.notebooks
        return VStack(alignment: .leading, spacing: 1) {
            searchField.padding(.bottom, 4)

            // A view across notebooks shows while it holds a note (or is the one open).
            let views = shelves.filter { model.shelf == $0.shelf || !NoteLibrary.listed($0.shelf, files, now: now).isEmpty }
            if !views.isEmpty { header("Coming up") }
            ForEach(views, id: \.title) { shelfRow($0.shelf, symbol: $0.symbol, title: $0.title) }

            header("Notebooks")
            // The notebooks scroll when there are more than fit (many of them, or the window at its smallest), and
            // "New notebook" stays pinned under the list, always in reach.
            notebookList(books)
            Button { model.newNotebook() } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus").font(.system(size: TextSize.small, weight: .medium)).frame(width: 16)
                    Text("New notebook")
                    Spacer()
                }
                .font(.system(size: TextSize.body)).foregroundStyle(look.text)
                .padding(.horizontal, 8).frame(height: 32).contentShape(.rect)
            }
            .buttonStyle(.plain)
            Spacer(minLength: 0)
            Button { app.settings.show(.routines) } label: {
                HStack(spacing: 8) {
                    Image(systemName: "repeat").foregroundStyle(Part.routines.color).frame(width: 16)
                    Text("Routines")
                    Spacer()
                    Image(systemName: "arrow.up.forward").font(.system(size: TextSize.small)).foregroundStyle(look.dim)
                }
                .font(.system(size: TextSize.body)).foregroundStyle(look.text)
                .padding(.horizontal, 8).frame(height: 32).contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Make and manage routines in Settings")
            .accessibilityLabel("Open Routines in Settings")
        }
        .padding(.top, 50).padding(.horizontal, 12).padding(.bottom, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(look.sidebar.opacity(snapshotting ? 1 : 0.62))
    }

    private var searchField: some View {
        let prompt = Text("Search all notes").foregroundColor(look.dim)
        return HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(look.dim).accessibilityHidden(true)
            if snapshotting {
                if model.query.isEmpty { prompt } else { Text(model.query).lineLimit(1) }
                Spacer(minLength: 0)
            } else {
                TextField("Search all notes", text: Bindable(model).query, prompt: prompt)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onExitCommand { model.query = "" }
            }
            if !model.query.isEmpty {
                Button {
                    model.query = ""
                    searchFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(look.dim)
                        .frame(width: 24, height: 28).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search").help("Clear search")
            }
        }
        .font(.system(size: TextSize.body)).foregroundStyle(look.text)
        .padding(.leading, 10).padding(.trailing, 4).frame(height: 32)
        .background(look.field, in: .rect(cornerRadius: Radius.control))
    }

    /// The notebooks, in a vertical scroll view: as tall as its rows while they fit (so "New notebook" sits right under
    /// them), else as tall as the room that's left, scrolling. The rows are an eager stack (a lazy one in this
    /// window's glass misbehaves as a settings page's does). While snapshotting, where scroll views draw as
    /// placeholders, a stand-in of the same size: the rows from the top, cut where the scroll view ends.
    @ViewBuilder private func notebookList(_ books: [Notebook]) -> some View {
        let rows = VStack(alignment: .leading, spacing: 1) {
            ForEach(books) { book in
                // Drawn again only when something it shows changed (not for every character typed in the search).
                NotebookRow(book: book, on: !model.searching && model.shelf == .notebook(book.name),
                            isDefault: NoteLibrary.same(app.paper.defaultNotebook, book.name), color: store.color(of: book.name),
                            look: look, droppable: !snapshotting, model: model)
                    .equatable()
            }
        }
        if snapshotting {
            ViewThatFits(in: .vertical) {
                rows
                Color.clear.overlay(alignment: .top) { rows.fixedSize(horizontal: false, vertical: true) }.clipped()
            }
        } else {
            ViewThatFits(in: .vertical) {
                ScrollView(.vertical) { rows }.fixedSize(horizontal: false, vertical: true)
                ScrollView(.vertical) { rows }
            }
        }
    }

    private func header(_ text: String) -> some View {
        Text(text).font(.system(size: TextSize.callout, weight: .semibold)).foregroundStyle(look.dim)
            .padding(.top, 12).padding(.horizontal, 8).padding(.bottom, 4)
    }

    private let shelves: [(shelf: NoteLibrary.Shelf, symbol: String, title: String)] = [
        (.comingBack, "alarm", "Coming back"), (.watching, "eye", "Watching"), (.helpers, "hourglass", "Helpers at work"),
    ]

    private func shelfRow(_ shelf: NoteLibrary.Shelf, symbol: String, title: String) -> some View {
        let on = !model.searching && model.shelf == shelf
        return Button { model.query = ""; model.shelf = shelf } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol).font(.system(size: TextSize.callout)).frame(width: 16)
                Text(title)
                Spacer(minLength: 4)
            }
            .font(.system(size: TextSize.body)).foregroundStyle(look.text)
            .padding(.horizontal, 8).frame(height: 32)
            .background(on ? look.picked : .clear, in: .rect(cornerRadius: Radius.control))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    // MARK: Main

    /// What the main area shows: a search's hits, a notebook's notes (its cover first), or a view across notebooks.
    private struct Shown {
        var title: String
        var book: Notebook?
        var papers: [PaperNote]
        var cover: PaperNote?
        var across: Bool
    }

    private var shown: Shown {
        if model.searching {
            let hits = model.found(model.query)
            return Shown(title: store.loaded && hits.isEmpty ? "No matching notes" : "Search results", book: nil, papers: hits, cover: nil, across: true)
        }
        let all = model.index
        if let book {
            let listed = NoteLibrary.listed(.notebook(book.name), all.items, now: now).map { all.papers[$0] }
            return Shown(title: book.name, book: book, papers: listed, cover: book.cover.flatMap { store.paper($0) }, across: false)
        }
        let listed = NoteLibrary.listed(model.shelf, all.items, now: now).map { all.papers[$0] }
        return Shown(title: shelfWords.0, book: nil, papers: listed, cover: nil, across: true)
    }

    /// One page for a search, a notebook and a view alike: typing in the search or picking another notebook puts new
    /// notes in the page that's there (NotesGrid), never a new page built from nothing.
    @ViewBuilder private var main: some View {
        let shown = self.shown
        if canvasShowing, let book = shown.book {
            NotesCanvasView(model: model, book: book, papers: shown.papers, look: look)
        } else {
            page(title: shown.title, book: shown.book, papers: shown.papers, cover: shown.cover, across: shown.across)
                // Other notes to show: from their top.
                .onChange(of: "\(model.shelf)\n\(model.query)") { _, _ in top = ScrollPosition(edge: .top) }
        }
    }

    private var shelfWords: (String, String) {
        switch model.shelf {
        case .comingBack: ("Coming back", "Nothing is coming back")
        case .watching: ("Watching", "Nothing is being watched")
        case .helpers: ("Helpers at work", "No helper is at work")
        case .notebook(let name): (name, "No notes here yet")
        }
    }

    private func page(title: String, book: Notebook?, papers: [PaperNote], cover: PaperNote?, across: Bool) -> some View {
        let opened = app.paper.local.opened ?? [:]
        let emptyNotebook = store.loaded && book != nil && papers.isEmpty
        let fresh = papers.filter { !NoteShelf.faded(modified: $0.file.modified, opened: opened[$0.noteID], now: now) }
        let faded = papers.filter { NoteShelf.faded(modified: $0.file.modified, opened: opened[$0.noteID], now: now) }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text(title).font(.system(size: TextSize.large, weight: .bold)).tracking(-0.26).foregroundStyle(look.dark ? Color.white : Color(white: 0.11))
                    .lineLimit(3).help(title)
                Spacer()
                if let book {
                    NotebookBar(model: model, book: book, look: look, layout: nil, empty: emptyNotebook)
                    viewToggle(book)
                }
            }
            .padding(.top, 38).padding(.horizontal, 36).padding(.trailing, -16)
            ScrollDown {
                VStack(alignment: .leading, spacing: 14) {
                    if emptyNotebook, let book {
                        HStack(spacing: NotesGrid.gap) {
                            if let cover {
                                CoverPaper(paper: cover)
                                    .frame(width: NotesGrid.cell, height: NotesGrid.cell * 2 + NotesGrid.gap)
                            }
                            FirstNote(book: book, look: look)
                                .frame(maxWidth: .infinity)
                        }
                    } else {
                        NotesGrid(papers: fresh, cover: cover, across: across, now: now) { top.scrollTo(id: $0) }
                    }
                    if !faded.isEmpty {
                        FlowRows(items: faded, width: 150, gap: 14) { paper in
                            FadedLine(paper: paper, look: look)
                        }
                    }
                    if papers.isEmpty && cover == nil && !emptyNotebook {
                        if !store.loaded {
                            ProgressView().controlSize(.small).accessibilityLabel("Loading notes")
                        } else if model.searching {
                            Button { model.query = "" } label: {
                                Label("Back to \(self.book?.name ?? shelfWords.0)", systemImage: "chevron.left")
                                    .lineLimit(1).padding(.vertical, 6).contentShape(.rect)
                            }
                            .buttonStyle(.plain).foregroundStyle(look.text)
                        } else {
                            Text(shelfWords.1).font(.system(size: TextSize.body)).foregroundStyle(look.dim)
                        }
                    }
                }
                .padding(.horizontal, 36).padding(.top, 20).padding(.bottom, 30)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollPosition($top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func viewToggle(_ book: Notebook) -> some View {
        NotesViewToggle(view: book.view, look: look) { model.setView(book, $0) }
    }
}

/// What a notebook's menu holds: on its row in the sidebar (a right-click) and behind the "…" by its title.
struct NotebookMenuItems: View {
    @Environment(PetalApp.self) private var app
    let book: Notebook
    let model: NotesModel
    let isDefault: Bool

    var body: some View {
        Button("Rename…") { model.rename(book) }.disabled(NoteLibrary.same(book.name, NoteShelf.inbox))
        Menu("Color") {
            ForEach(NotesColors.choices, id: \.value) { choice in
                Button(choice.name) { app.paper.recolor(book.name, choice.value) }
            }
        }
        Button(book.view == .canvas ? "Show as a grid" : "Show as a canvas") { model.setView(book, book.view == .canvas ? .grid : .canvas) }
        Divider()
        Button("Put new notes here") { model.makeDefault(book) }.disabled(isDefault)
        Toggle("Private", isOn: Binding(get: { book.isPrivate }, set: { model.setPrivate(book, $0) }))
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([book.folder]) }
        Divider()
        Button("Move to Trash…") { model.trash(book) }.disabled(isDefault || NoteLibrary.same(book.name, NoteShelf.inbox))
    }
}

/// The same click and drag, whether the button is in the empty notebook or up beside its title.
struct NewNoteButton: View {
    @Environment(PetalApp.self) private var app
    let book: Notebook
    var first = false

    var body: some View {
        Button { app.paper.newOnDesktop(in: book.name) } label: {
            if first {
                let color = app.paper.store.color(of: book.name)
                let tint = PaperLook.rgb(color)
                VStack(spacing: 8) {
                    Image(systemName: "plus").font(.system(size: TextSize.title, weight: .medium))
                        .foregroundStyle(PaperLook.color(NoteInk.letterhead(tint)))
                    Text("New note").font(.system(size: TextSize.body, weight: .semibold)).foregroundStyle(PaperLook.words)
                }
                .frame(width: NotesGrid.cell, height: NotesGrid.cell)
                .background(PaperLook.color(NoteInk.paper(tint)))
                .overlay(alignment: .top) { Rectangle().fill(Color(nsColor: color)).frame(height: 5) }
                .overlay(alignment: .bottomTrailing) { FoldCorner().fill(.black.opacity(0.15)).frame(width: 24, height: 24) }
                .clipShape(.rect(cornerRadius: Radius.tile))
                .modifier(PaperShadow(glass: false))
                .contentShape(.rect)
            } else {
                Label("New note", systemImage: "plus")
            }
        }
        .accessibilityLabel("New note")
        .accessibilityHint("Click to write on the Desktop, or drag to a window to stick it there.")
        .help("Click for a Desktop note. Drag to a window to stick it there. Hold Option while dragging to keep it on screen.")
        .simultaneousGesture(DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .onChanged { _ in app.paper.dragPaper(ended: false) }
            .onEnded { _ in app.paper.dragPaper(ended: true) })
    }
}

struct FirstNote: View {
    let book: Notebook
    let look: NotesLook

    var body: some View {
        VStack(spacing: 12) {
            NewNoteButton(book: book, first: true).buttonStyle(.plain)
            Text("Click to write on the Desktop.\nDrag to a window to stick it there.")
                .font(.system(size: TextSize.body)).foregroundStyle(look.dim)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// By a notebook's title: New note, and "…" with its menu (on a canvas, adding an area or words too).
struct NotebookBar: View {
    @Environment(PetalApp.self) private var app
    @Environment(\.snapshotting) private var snapshotting
    let model: NotesModel
    let book: Notebook
    let look: NotesLook
    /// On a canvas: its layout, for what can be added to it.
    let layout: NoteCanvas?
    let empty: Bool

    private var more: some View { Image(systemName: "ellipsis").font(.system(size: TextSize.body)).foregroundStyle(look.text) }

    var body: some View {
        HStack(spacing: 12) {
            // On a canvas the sidebar, whose row says it, may be hidden.
            if book.isPrivate, layout != nil, !model.sidebar { PrivateMark(look: look) }
            if !empty {
                NewNoteButton(book: book)
                    .buttonStyle(.plain).font(.system(size: TextSize.callout)).foregroundStyle(look.text)
            }
            // (A menu draws as a placeholder in a snapshot: its mark stands in for it there.)
            if snapshotting { more } else {
            Menu {
                NotebookMenuItems(book: book, model: model, isDefault: NoteLibrary.same(app.paper.defaultNotebook, book.name))
                if let layout {
                    Divider()
                    CanvasMenuItems(model: model, book: book, layout: layout)
                }
            } label: { more }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Notebook options").accessibilityLabel("Notebook options for \(book.name)")
            }
        }
    }
}

/// A Private notebook's lock.
struct PrivateMark: View {
    let look: NotesLook

    var body: some View {
        Image(systemName: "lock.fill").font(.system(size: TextSize.small)).foregroundStyle(look.dim)
            .help("Private: only helpers in this notebook can read it").accessibilityLabel("Private")
    }
}

/// One notebook in the sidebar: its color, name and, on a Private one, a lock; its menu on a
/// right-click; notes dropped on it are moved there. Drawn again only when something it shows changed (`==`), so a
/// character typed in the search doesn't build every notebook's row and menu again.
struct NotebookRow: View, Equatable {
    @Environment(PetalApp.self) private var app
    let book: Notebook
    let on: Bool
    let isDefault: Bool
    let color: NSColor
    let look: NotesLook
    let droppable: Bool
    let model: NotesModel

    static func == (a: NotebookRow, b: NotebookRow) -> Bool {
        a.book == b.book && a.on == b.on && a.isDefault == b.isDefault && a.color == b.color && a.look == b.look
            && a.droppable == b.droppable && a.model === b.model
    }

    var body: some View {
        Button { model.query = ""; model.shelf = .notebook(book.name) } label: {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: Radius.chip).fill(Color(nsColor: color)).frame(width: 10, height: 10).frame(width: 16)
                Text(book.name).lineLimit(1)
                Spacer(minLength: 4)
                if book.isPrivate { PrivateMark(look: look) }
            }
            .font(.system(size: TextSize.body)).foregroundStyle(look.text)
            .padding(.horizontal, 8).frame(height: 32)
            .background(on ? look.picked : .clear, in: .rect(cornerRadius: Radius.control))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
        .help(isDefault ? "\(book.name)\nNew notes go here" : book.name)
        .modifier(NoteDropTarget(on: droppable) { drop($0, into: book.name) })
        .contextMenu { menu }
    }

    private var menu: some View { NotebookMenuItems(book: book, model: model, isDefault: isDefault) }

    /// Notes dropped on a notebook: each moved there (the one move: what's typed goes along).
    private func drop(_ providers: [NSItemProvider], into notebook: String) {
        for provider in providers {
            provider.loadDataRepresentation(forTypeIdentifier: UTType.petalNote.identifier) { data, _ in
                guard let data else { return }
                let id = String(decoding: data, as: UTF8.self)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let paper = app.paper.store.current(id) else { return }
                        app.paper.move(paper.key, to: notebook)
                    }
                }
            }
        }
    }
}

/// The colors a notebook can have (the sketch's, and the Mac's accent).
enum NotesColors {
    static let choices: [(name: String, value: String)] = [("Mac's accent color", "accent"), ("Blue", "#007aff"), ("Purple", "#a550a7"), ("Pink", "#f74f9e"),
                                                           ("Orange", "#f7821b"), ("Yellow", "#ffc600"), ("Green", "#62ba46"), ("Graphite", "#8c8c8c")]
}

/// Grid | Canvas, as the sketch's small toggle.
struct NotesViewToggle: View {
    let view: NoteLibrary.View
    let look: NotesLook
    let pick: (NoteLibrary.View) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach([NoteLibrary.View.grid, .canvas], id: \.self) { option in
                Button { pick(option) } label: {
                    Text(option == .grid ? "Grid" : "Canvas").font(.system(size: TextSize.callout))
                        .foregroundStyle(view == option ? (look.dark ? Color.white : Color(white: 0.07)) : look.dim)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background {
                            if view == option {
                                RoundedRectangle(cornerRadius: Radius.chip).fill(look.toggleOn).shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                            }
                        }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(view == option ? .isSelected : [])
            }
        }
        .padding(2)
        .background(look.toggle, in: .rect(cornerRadius: Radius.control))
    }
}

/// A note dragged out (to a notebook in the sidebar, or an app).
struct NoteDragSource: ViewModifier {
    let paper: PaperNote
    let on: Bool

    func body(content: Content) -> some View {
        if on { content.onDrag { NoteDrag.provider(paper) } } else { content }
    }
}

/// Notes dropped here (a notebook in the sidebar). Left out of snapshots, which can't draw a drop target.
struct NoteDropTarget: ViewModifier {
    let on: Bool
    let dropped: ([NSItemProvider]) -> Void

    func body(content: Content) -> some View {
        if on { content.onDrop(of: [.petalNote], isTargeted: nil) { dropped($0); return true } } else { content }
    }
}

/// Rows of fixed-width items, wrapping.
struct FlowRows<Item: Identifiable, Content: View>: View {
    let items: [Item]
    let width: CGFloat
    let gap: CGFloat
    @ViewBuilder let content: (Item) -> Content

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: width, maximum: width), spacing: gap, alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(items) { content($0) }
        }
    }
}

// MARK: - The grid

/// A notebook's notes as the sketch's grid: 150-point papers, 14 apart, the cover first and two rows tall.
/// Keep the grid as tall as all its rows, making just the papers near the viewport and keyboard focus.
/// VoiceOver and Switch Control need to be able to find a paper before it's scrolled into view.
struct NotesGrid: View {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl
    @FocusState private var focused: Identity?
    @Environment(\.snapshotting) private var snapshotting
    /// The grid's width as laid out (its height follows the columns that fit in it), and the rows in sight.
    @State private var sight = Sight(width: 900, first: 0, count: 6)
    let papers: [PaperNote]
    let cover: PaperNote?
    /// Notes from several notebooks (a view, a search): each says its notebook.
    let across: Bool
    let now: Date
    let reveal: (Identity) -> Void

    static let cell: CGFloat = 150
    static let gap: CGFloat = 14

    /// The grid's width, and the rows made: `count` of them from `first`.
    struct Sight: Equatable {
        var width: CGFloat
        var first: Int, count: Int
    }

    /// A conflict can have two papers for one note. A different note can also take a former paper's path.
    struct Identity: Hashable {
        let key: String
        let holder: String

        init(_ paper: PaperNote) {
            key = paper.key
            holder = paper.holder
        }
    }

    struct Placed: Identifiable {
        let paper: PaperNote
        let column: Int, row: Int
        let id: Identity
    }

    /// Rows made beyond what shows, above and below: there before they scroll in.
    static let ahead = 1
    /// Every row (no scroll view: a snapshot).
    static let everyRow = Int.max / 4

    /// The rows to make for the visible part of the grid, with a row to spare on either side.
    static func sight(width: CGFloat, showing visible: CGRect?) -> Sight {
        guard let visible, visible.height > 0 else { return Sight(width: width, first: 0, count: everyRow) }
        let pitch = cell + gap
        return Sight(width: width, first: max(0, Int((visible.minY / pitch).rounded(.down)) - ahead),
                     count: Int((visible.height / pitch).rounded(.up)) + 1 + 2 * ahead)
    }

    var body: some View {
        let columns = NoteLibrary.columns(width: sight.width, cell: Self.cell, gap: Self.gap)
        let slots = NoteLibrary.gridSlots(count: papers.count, columns: columns, cover: cover != nil)
        let all = snapshotting || voiceOver || switchControl
        let ids = papers.map(Identity.init)
        let current = focused.flatMap { ids.firstIndex(of: $0) }
        let focusRow = current.map { slots[$0].row }
        let made = papers.indices.compactMap { index -> Placed? in
            let slot = slots[index]
            let visible = slot.row >= sight.first && slot.row - sight.first < sight.count
            // Tab and Shift-Tab can enter from either end, even after scrolling away from it.
            let end = index == papers.startIndex || index == papers.count - 1
            guard all || end || visible || focusRow.map({ abs(slot.row - $0) <= Self.ahead }) == true else { return nil }
            return Placed(paper: papers[index], column: slot.column, row: slot.row, id: ids[index])
        }
        // Each paper put where its slot is, at its own size: the grid never asks a paper how big it would like to
        // be or where its edges are (GridSlots), so laying it out costs the same however much each paper holds.
        GridSlots(height: height(columns: columns)) {
            if let cover {
                CoverPaper(paper: cover)
                    .id(Identity(cover))
                    .focused($focused, equals: Identity(cover))
                    .layoutValue(key: GridSlots.Slot.self, value: GridSlots.Place(column: 0, row: 0, tall: true))
            }
            ForEach(made) { placed in
                GridPaper(paper: placed.paper, across: across, now: now).equatable()
                    .focused($focused, equals: placed.id)
                    .layoutValue(key: GridSlots.Slot.self, value: GridSlots.Place(column: placed.column, row: placed.row, tall: false))
            }
        }
        .scrollTargetLayout()
        .focusSection()
        // Keeping an offscreen paper mounted preserves its identity. Moving the keyboard to it
        // should also bring it into view, without pulling it back during manual scrolling.
        .onChange(of: focused) { _, target in
            if let target { reveal(target) }
        }
        .onMoveCommand { direction in
            guard let current else { return }
            let slot = slots[current]
            let next: Int?
            switch direction {
            case .left: next = current - 1
            case .right: next = current + 1
            case .up, .down:
                let row = slot.row + (direction == .up ? -1 : 1)
                next = slots.firstIndex { $0.row == row && $0.column == slot.column }
            default: next = nil
            }
            if let next, ids.indices.contains(next) { focused = ids[next] }
        }
        .onChange(of: ids) { old, new in
            guard let focused, let index = old.firstIndex(of: focused), !new.contains(focused) else { return }
            // A removed paper has no action left. Stay beside it if the next paper is still here.
            self.focused = NoteLibrary.neighbor(afterRemoving: index, from: old, remaining: new)
        }
        .onGeometryChange(for: Sight.self) { geometry in
            Self.sight(width: geometry.size.width, showing: geometry.bounds(of: .scrollView(axis: .vertical)))
        } action: { sight = $0 }
    }

    /// The grid's height: its rows at the columns that fit its width now.
    private func height(columns: Int) -> CGFloat {
        let rows = NoteLibrary.gridRows(count: papers.count, columns: columns, cover: cover != nil)
        return rows == 0 ? 0 : CGFloat(rows) * (Self.cell + Self.gap) - Self.gap + 4
    }
}

/// The grid's layout: as wide as it's offered and as tall as its rows, each paper placed at its slot (a cell of 150
/// points, the cover two rows tall) without being measured.
struct GridSlots: Layout {
    struct Place: Equatable {
        var column = 0, row = 0
        var tall = false
    }
    struct Slot: LayoutValueKey {
        static let defaultValue = Place()
    }
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 900, height: height)
    }

    // (No guides of its own: nothing that lines the grid up needs to place and measure its papers to find any.)
    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? { nil }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let pitch = NotesGrid.cell + NotesGrid.gap
        for subview in subviews {
            let place = subview[Slot.self]
            let size = CGSize(width: NotesGrid.cell, height: place.tall ? NotesGrid.cell * 2 + NotesGrid.gap : NotesGrid.cell)
            subview.place(at: CGPoint(x: bounds.minX + CGFloat(place.column) * pitch, y: bounds.minY + CGFloat(place.row) * pitch), anchor: .topLeading,
                          proposal: ProposedViewSize(size))
        }
    }
}

/// A paper can contain an independent control (a task's Open all), so don't nest buttons.
/// Combining the children keeps that control as an additional accessibility action.
private struct OpenPaper: ViewModifier {
    let open: () -> Void
    @State private var present = false

    func body(content: Content) -> some View {
        content
            .onTapGesture(perform: open)
            .focusable()
            .onKeyPress(keys: [.return, .space], phases: .down) { key in
                guard key.modifiers.isEmpty else { return .ignored }
                open()
                return .handled
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            // A client may retain a removed element through a filter or a notebook change.
            .onAppear { present = true }
            .onDisappear { present = false }
            .accessibilityAction(.default) { if present { open() } }
    }
}

/// One note in the grid: its words on its notebook's paper, and the one line of what's coming or where it's stuck.
/// Clicking it opens it on its own; it can be dragged to another notebook or into an app.
struct GridPaper: View, Equatable {
    /// Drawn again only when the note or how it's shown changed (not whenever the grid around it is laid out again).
    static func == (a: GridPaper, b: GridPaper) -> Bool {
        a.paper == b.paper && a.across == b.across && a.now == b.now && a.size == b.size && a.draggable == b.draggable && a.words == b.words
    }

    @Environment(PetalApp.self) private var app
    let paper: PaperNote
    var across = false
    let now: Date
    var size: CGFloat = NotesGrid.cell
    /// Before it opens on its own (a stack's fan closes).
    var opening: () -> Void = {}
    /// Dragged out to another notebook or an app (not on a canvas, where dragging moves it).
    var draggable = true
    /// Its words' size: a step smaller in the grid, a note's own on a canvas (the sketch's).
    var words: CGFloat = TextSize.callout

    var body: some View {
        let _ = BodyCount.hit("GridPaper")
        let color = app.paper.store.color(of: paper.notebook)
        let tint = PaperLook.rgb(color)
        let watch = NoteContract.watch(paper.file)
        let footer = NoteLibrary.footer(paper.file, place: Self.place(paper), now: now)
        let titled = NoteText.titled(paper.file.body)
        VStack(alignment: .leading, spacing: 0) {
            if across {
                Text(paper.notebook).font(.system(size: TextSize.small, weight: .semibold)).foregroundStyle(PaperLook.color(NoteInk.letterhead(tint)))
                    .lineLimit(1).padding(.bottom, 7)
            }
            VStack(alignment: .leading, spacing: 3) {
                if titled { Text(paper.file.title).font(.system(size: TextSize.heading, weight: .semibold)).lineLimit(2) }
                // (No more of its words than a paper this size can show: the rest would be laid out only to be cut off.)
                Text(String((titled ? paper.file.preview : [paper.file.paperTitle, paper.file.preview].filter { !$0.isEmpty }.joined(separator: " ")).prefix(Self.shownWords)))
                    .font(.system(size: words, weight: .medium)).lineLimit(Self.shownLines)
            }
            // The sketch's line pitch for a paper's words.
            .lineSpacing(PaperLook.lineSpacing(words))
            .foregroundStyle(PaperLook.words)
            .padding(.top, watch == nil ? 0 : watch?.history.isEmpty == false ? 46 : 34)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
            let tasks = NoteContract.taskItems(paper.file)
            if !tasks.isEmpty { TaskChips(items: tasks, tint: tint).padding(.bottom, 6) }
            Text(footer.text).font(.system(size: TextSize.small)).foregroundStyle(PaperLook.footer).lineLimit(1)
        }
        .padding(.top, 15).padding(.horizontal, 14).padding(.bottom, 12)
        .frame(width: size, height: size, alignment: .topLeading)
        .overlay(alignment: .topTrailing) { if let watch { WatchNumber(watch: watch, tint: tint).padding(14) } }
        .overlay(alignment: .top) { Rectangle().fill(Color(nsColor: color)).frame(height: 5) }
        .clipShape(.rect(cornerRadius: Radius.tile))
        .background { PaperLook.color(NoteInk.paper(tint)).clipShape(.rect(cornerRadius: Radius.tile)).modifier(PaperShadow(glass: false)) }
        .environment(\.colorScheme, .light)
        .contentShape(.rect(cornerRadius: Radius.tile))
        .modifier(OpenPaper { opening(); Self.open(paper, app: app) })
        .contextMenu {
            Button("Open") { opening(); Self.open(paper, app: app) }
            // A page's note: back to that page.
            if let page = paper.file.places.first(where: { $0.kind != .file && NoteTasks.web($0.url) != nil }) {
                Button("Open this page") { NoteTasks.openWeb(page.url) }
            }
            Divider()
            Button("Move to Trash") { app.paper.throwAway(paper.key) }
        }
        .modifier(NoteDragSource(paper: paper, on: draggable))
    }

    /// More lines and characters than a 150-point paper shows at this size (seven lines of about twenty): what's
    /// past them is never set in type only to be cut off.
    static let shownLines = 8
    static let shownWords = 170

    /// Opens it on its own, its corner by the pointer.
    static func open(_ paper: PaperNote, app: PetalApp) {
        guard app.paper.store.paper(paper.key)?.holder == paper.holder else { return }
        let mouse = NSEvent.mouseLocation
        app.paper.openStandalone(paper.key, at: CGPoint(x: mouse.x - 60, y: mouse.y + 60), fromLibrary: app.notesWindow.window?.isKeyWindow == true)
    }

    /// Where it's stuck, as the grid says it (its first place: a site, a file, a person, a Desktop).
    static func place(_ paper: PaperNote) -> String? {
        guard let first = paper.file.places.first else { return nil }
        switch first.kind {
        case .desktop: return first.desktop.map { "On Desktop \($0)" } ?? "On the Desktop"
        case .screen: return "On screen"
        case .window: return first.appName.isEmpty ? first.label() : first.appName + (first.title.isEmpty ? "" : ", " + first.title)
        case .person: return first.title
        default: return NoteText.site(first.label())
        }
    }
}

/// A task's parts as the sketch's chips, and Open all.
struct TaskChips: View {
    @Environment(PetalApp.self) private var app
    let items: [NoteContract.TaskItem]
    let tint: NoteInk.RGB

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                // The first part, and how many more: a 150-point paper has room for no more.
                if let first = items.first { chip(NoteTasks.chip(first)) }
                if items.count > 1 { chip("+\(items.count - 1)").fixedSize() }
            }
            Button { app.paper.openAll(items) } label: {
                Text("Open all \(items.count)").underline().font(.system(size: TextSize.caption, weight: .medium)).foregroundStyle(PaperLook.color(NoteInk.letterhead(tint)))
            }
            .buttonStyle(.plain)
            .help("Brings back its tabs, files and mail")
        }
    }

    private func chip(_ words: String) -> some View {
        Text(words).font(.system(size: TextSize.caption)).foregroundStyle(Color(white: 0.2)).lineLimit(1)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(PaperLook.color(NoteInk.mix(tint, 0.12, NoteInk.paper)), in: .rect(cornerRadius: Radius.chip))
            .overlay { RoundedRectangle(cornerRadius: Radius.chip).stroke(.black.opacity(0.12), lineWidth: 0.5) }
    }
}

/// A watcher's newest number, with the older ones struck (the sketch's corner).
struct WatchNumber: View {
    let watch: NoteContract.Watch
    let tint: NoteInk.RGB

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            Text(watch.last.isEmpty ? "…" : watch.last).font(.system(size: TextSize.title, weight: .semibold)).tracking(-0.48)
                .foregroundStyle(PaperLook.color(NoteInk.mix(tint, 0.65, NoteInk.black)))
            if !watch.history.isEmpty {
                WatchHistory(history: watch.history)
            }
            // A crossing that couldn't be confirmed: its number, faint, as on the note itself (WatchCorner); the last
            // accepted value stays above it.
            if !watch.unconfirmed.isEmpty {
                Text("Couldn't confirm " + watch.unconfirmed).font(.system(size: TextSize.micro)).foregroundStyle(Color(white: 0.6)).lineLimit(1)
            }
        }
    }
}

/// The notebook's cover, first and taller: what it's for, what Petal remembers there.
struct CoverPaper: View {
    @Environment(PetalApp.self) private var app
    let paper: PaperNote

    var body: some View {
        let color = app.paper.store.color(of: paper.notebook)
        let tint = PaperLook.rgb(color)
        let parts = NoteLibrary.cover(paper.file.body)
        VStack(alignment: .leading, spacing: 0) {
            Text("About this notebook").font(.system(size: TextSize.small, weight: .semibold)).foregroundStyle(PaperLook.color(NoteInk.letterhead(tint)))
                .padding(.bottom, 9)
            Text(parts.about.isEmpty ? "Write what this notebook is for." : parts.about).font(.system(size: TextSize.callout))
                .foregroundStyle(parts.about.isEmpty ? PaperLook.footer : PaperLook.words)
                .lineSpacing(PaperLook.lineSpacing(TextSize.callout)).lineLimit(6)
            if !parts.remembers.isEmpty {
                Text("Petal remembers").font(.system(size: TextSize.small, weight: .semibold)).foregroundStyle(Color(white: 0.47)).padding(.top, 10).padding(.bottom, 2)
            }
            ForEach(Array(parts.remembers.prefix(6).enumerated()), id: \.offset) { _, memory in
                Text(memory).font(.system(size: TextSize.small)).foregroundStyle(PaperLook.words).lineLimit(1).padding(.vertical, 3)
            }
            Spacer(minLength: 6)
        }
        .padding(.top, 15).padding(.horizontal, 14).padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .overlay(alignment: .top) { Rectangle().fill(Color(nsColor: color)).frame(height: 5) }
        .overlay(alignment: .bottomTrailing) { FoldCorner().fill(Color.black.opacity(0.13)).frame(width: 24, height: 24) }
        .clipShape(.rect(cornerRadius: Radius.tile))
        .background { PaperLook.color(NoteInk.paper(tint)).clipShape(.rect(cornerRadius: Radius.tile)).modifier(PaperShadow(glass: false)) }
        .environment(\.colorScheme, .light)
        .contentShape(.rect(cornerRadius: Radius.tile))
        .help("Petal AI reads this before it works in this notebook")
        .modifier(OpenPaper { GridPaper.open(paper, app: app) })
    }
}

/// A note untouched for a month: a faint line with its first words (still there; clicking opens it).
struct FadedLine: View {
    @Environment(PetalApp.self) private var app
    let paper: PaperNote
    let look: NotesLook

    var body: some View {
        Text(paper.file.title.isEmpty ? "A note" : paper.file.title).font(.system(size: TextSize.small)).foregroundStyle(look.dim).lineLimit(1)
            .padding(.horizontal, 9).frame(width: 150, height: 22, alignment: .leading)
            .background(look.faded, in: .rect(cornerRadius: Radius.control))
            .contentShape(.rect)
            .modifier(OpenPaper { GridPaper.open(paper, app: app) })
            .onDrag { NoteDrag.provider(paper) }
    }
}

// MARK: - Canvas

/// A notebook's canvas: the same notes laid out freely, labeled areas, arrows between notes and words written on
/// it, zoomed with − 100% +. Every change is one edit on the notebook's `.canvas.json` (NotesModel.edit).
struct NotesCanvasView: View {
    @Environment(PetalApp.self) private var app
    @Environment(\.snapshotting) private var snapshotting
    let model: NotesModel
    let book: Notebook
    let papers: [PaperNote]
    let look: NotesLook

    private var layout: NoteCanvas? {
        guard let canvas = model.canvas, NoteLibrary.same(canvas.notebook, book.name) else { return snapshotting ? NoteCanvas() : nil }
        return canvas.layout
    }

    var body: some View {
        let empty = papers.isEmpty && layout?.areas.isEmpty == true && layout?.texts.isEmpty == true
        VStack(spacing: 0) {
            // Give the picker its own space, even when the notebook name wraps.
            HStack(spacing: 10) {
                HStack(spacing: 10) {
                    Button { model.sidebar.toggle() } label: { Image(systemName: "sidebar.left").font(.system(size: TextSize.body)) }
                        .buttonStyle(.plain).foregroundStyle(look.dim).padding(.leading, model.sidebar ? 16 : 84)
                        .accessibilityLabel(model.sidebar ? "Hide sidebar" : "Show sidebar")
                    Text(book.name).font(.system(size: TextSize.body, weight: .semibold)).foregroundStyle(look.text)
                        .lineLimit(3).help(book.name).padding(.vertical, 6)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                NotesViewToggle(view: .canvas, look: look) { model.setView(book, $0) }
                    .fixedSize()
                NotebookBar(model: model, book: book, look: look, layout: layout, empty: empty)
                    .fixedSize().padding(.trailing, 16)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .frame(minHeight: 44)
            // Edits kept and tried again (NoteStore.editCanvas): never lost quietly.
            if app.paper.store.canvasUnsaved.contains(book.name) {
                Text("Not saved yet: Petal keeps your changes and tries again").font(.system(size: TextSize.small))
                    .foregroundStyle(look.dark ? Color.red : Color(red: 0.7, green: 0.15, blue: 0.12))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16).padding(.bottom, 8)
            }
            if let layout {
                CanvasBoard(model: model, book: book, papers: papers, layout: layout, look: look)
                    .overlay {
                        if empty { FirstNote(book: book, look: look) }
                    }
            } else if model.canvas != nil {
                Text("Petal can't read this notebook's canvas file, so it leaves it as it is.").font(.system(size: TextSize.body)).foregroundStyle(look.dim)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                look.canvas.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// The board itself: dots, areas, arrows, words and papers, scrolled and zoomed.
struct CanvasBoard: View {
    @Environment(PetalApp.self) private var app
    let model: NotesModel
    let book: Notebook
    let papers: [PaperNote]
    let layout: NoteCanvas
    let look: NotesLook

    var body: some View {
        let ids = papers.map(\.noteID)
        let spots = layout.spots(for: ids, columns: 6).merging(model.dragging) { _, dragged in dragged }
        let zoom = CGFloat(layout.zoom)
        let extent = extent(spots)
        let tint = app.paper.store.color(of: book.name)
        ZStack(alignment: .bottomTrailing) {
            Scroll2D {
                ZStack(alignment: .topLeading) {
                    CanvasDots(color: look.dots).frame(width: extent.width, height: extent.height)
                        .contentShape(.rect)
                        .contextMenu { boardMenu() }
                    ForEach(layout.areas) { area in
                        CanvasArea(area: area, color: tint, look: look, model: model, book: book, notes: layout.inside(area, spots: spots), spots: spots)
                    }
                    CanvasArrows(arrows: layout.arrows, spots: spots).allowsHitTesting(false)
                    ForEach(layout.texts) { words in
                        CanvasWords(words: words, look: look, model: model, book: book)
                    }
                    ForEach(papers, id: \.key) { paper in
                        if let spot = spots[paper.noteID] {
                            CanvasPaper(paper: paper, spot: spot, model: model, papers: papers, layout: layout)
                        }
                    }
                }
                .frame(width: extent.width, height: extent.height, alignment: .topLeading)
                .scaleEffect(zoom, anchor: .topLeading)
                .frame(width: extent.width * zoom, height: extent.height * zoom, alignment: .topLeading)
            }
            .background(look.canvas)
            HStack(spacing: 0) {
                zoomButton("−", "Zoom out", to: NoteCanvas.zoomOut(layout.zoom))
                Text("\(Int((layout.zoom * 100).rounded()))%").monospacedDigit().frame(minWidth: 40)
                zoomButton("+", "Zoom in", to: NoteCanvas.zoomIn(layout.zoom))
            }
            .buttonStyle(.plain)
            .font(.system(size: TextSize.callout)).foregroundStyle(look.text)
            .background(look.dark ? Color(white: 0.2) : .white, in: .rect(cornerRadius: Radius.control))
            .padding(.trailing, 20).padding(.bottom, 18)
        }
    }

    private func zoomButton(_ symbol: String, _ label: String, to zoom: Double) -> some View {
        Button { model.edit(book.name, .zoom(zoom)) } label: {
            Text(symbol).frame(width: 28, height: 28).contentShape(.rect)
        }
        .disabled(zoom == layout.zoom)
        .accessibilityLabel(label).help(label)
    }

    private func extent(_ spots: [String: NoteCanvas.Spot]) -> CGSize {
        var width = 1200.0, height = 760.0
        for spot in spots.values { width = max(width, spot.x + NoteCanvas.cell + 80); height = max(height, spot.y + NoteCanvas.cell + 80) }
        for area in layout.areas { width = max(width, area.x + area.w + 80); height = max(height, area.y + area.h + 80) }
        for words in layout.texts { width = max(width, words.x + 300); height = max(height, words.y + 80) }
        return CGSize(width: width, height: height)
    }

    private func boardMenu() -> some View { CanvasMenuItems(model: model, book: book, layout: layout) }
}

/// What can be added to a canvas: on a right-click on it, and in the "…" by its title.
struct CanvasMenuItems: View {
    let model: NotesModel
    let book: Notebook
    let layout: NoteCanvas

    var body: some View {
        Button("Add an area") {
            model.words(about: book.name, "A new area", "What does it hold?", value: "") { label, asked in
                let x = 60 + Double(layout.areas.count % 3) * 40, y = 50 + Double(layout.areas.count % 3) * 40
                model.edit(asked.notebook, .area(.init(id: UUID().uuidString, label: label, x: x, y: y, w: 520, h: 330)))
            }
        }
        Button("Write on the canvas") {
            model.words(about: book.name, "Write on the canvas", "Your words:", value: "") { text, asked in
                model.edit(asked.notebook, .words(.init(id: UUID().uuidString, text: text, x: 80, y: 40 + Double(layout.texts.count) * 30)))
            }
        }
    }
}

/// Scrolls down; while snapshotting (scroll views draw as placeholders there), a stand-in of the scroll view's own
/// size: its content from the top, cut where the scroll view ends, so a window smaller than its notes is drawn as
/// the window shows it.
struct ScrollDown<Content: View>: View {
    @Environment(\.snapshotting) private var snapshotting
    @ViewBuilder var content: Content

    var body: some View {
        if snapshotting {
            Color.clear.overlay(alignment: .topLeading) { content.fixedSize(horizontal: false, vertical: true) }.clipped()
        } else {
            ScrollView { content }
        }
    }
}

/// Scrolls both ways; a plain stack while snapshotting.
struct Scroll2D<Content: View>: View {
    @Environment(\.snapshotting) private var snapshotting
    @ViewBuilder var content: Content

    var body: some View {
        // Its content never sizes the view (it's larger than the window): what fits shows, the rest is cut off.
        if snapshotting { Color.clear.overlay(alignment: .topLeading) { content }.clipped() }
        else { ScrollView([.horizontal, .vertical]) { content } }
    }
}

/// The canvas's dotted paper: a dot every 22 points.
struct CanvasDots: View {
    let color: Color

    var body: some View {
        Canvas { context, size in
            let step: CGFloat = 22
            var y: CGFloat = step / 2
            while y < size.height {
                var x: CGFloat = step / 2
                while x < size.width {
                    context.fill(Path(ellipseIn: CGRect(x: x - 0.5, y: y - 0.5, width: 1, height: 1)), with: .color(color))
                    x += step
                }
                y += step
            }
        }
    }
}

/// A note on the canvas: dragged to move it (written when the drag ends), turned a little as the sketch has them,
/// clicked to open it on its own. Its menu draws or takes away arrows to other notes.
struct CanvasPaper: View {
    @Environment(PetalApp.self) private var app
    let paper: PaperNote
    let spot: NoteCanvas.Spot
    let model: NotesModel
    /// Every note on the canvas, this one too: the one list all its papers share. A list of its own for each (the
    /// others) was made and compared again for every paper at every step of a drag.
    let papers: [PaperNote]
    let layout: NoteCanvas
    @State private var start: NoteCanvas.Spot?
    private var others: [PaperNote] { papers.filter { $0.noteID != paper.noteID } }

    var body: some View {
        GridPaper(paper: paper, now: Date(), draggable: false, words: TextSize.body)
            .onMoveCommand { direction in
                var moved = spot
                switch direction {
                case .left: moved.x = max(0, moved.x - 10)
                case .right: moved.x += 10
                case .up: moved.y = max(0, moved.y - 10)
                case .down: moved.y += 10
                default: return
                }
                model.move(paper, to: moved)
            }
            .rotationEffect(.degrees(Self.turn(paper.noteID)))
            .offset(x: spot.x, y: spot.y)
            .gesture(DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .onChanged { value in
                    let from = start ?? spot
                    if start == nil { start = spot }
                    let zoom = layout.zoom
                    model.dragging[paper.noteID] = .init(x: max(0, from.x + value.translation.width / zoom), y: max(0, from.y + value.translation.height / zoom))
                }
                .onEnded { _ in
                    if let moved = model.dragging.removeValue(forKey: paper.noteID) { model.move(paper, to: moved) }
                    start = nil
                })
            .contextMenu {
                let others = others
                Button("Open") { GridPaper.open(paper, app: app) }
                Menu("Draw an arrow to") {
                    ForEach(others, id: \.key) { other in
                        Button(other.file.title.isEmpty ? "A note" : other.file.title) { model.arrow(from: paper, to: other) }
                    }
                }
                let mine = layout.arrows.filter { $0.from == paper.noteID || $0.to == paper.noteID }
                if !mine.isEmpty {
                    Menu("Take an arrow away") {
                        ForEach(mine) { arrow in
                            let other = arrow.from == paper.noteID ? arrow.to : arrow.from
                            Button(others.first { $0.noteID == other }?.file.title ?? "A note") { model.edit(paper.notebook, .removeArrow(arrow.id)) }
                        }
                    }
                }
            }
    }

    /// The sketch's papers lie a little turned: by their id, so each keeps its own.
    static func turn(_ id: String) -> Double { [-2, 1.5, -1, 1, -1.5][id.unicodeScalars.reduce(0) { ($0 &+ Int($1.value)) % 5 }] }
}

/// An area: a dashed rounded frame in the notebook's color with its label on its edge; dragged by its label (its
/// notes come along), resized from its corner.
struct CanvasArea: View {
    let area: NoteCanvas.Area
    let color: NSColor
    let look: NotesLook
    let model: NotesModel
    let book: Notebook
    let notes: [String]
    let spots: [String: NoteCanvas.Spot]
    @State private var moving: (dx: Double, dy: Double) = (0, 0)
    @State private var start: [String: NoteCanvas.Spot]?
    @State private var sizing: (dw: Double, dh: Double) = (0, 0)

    var body: some View {
        let tint = PaperLook.rgb(color)
        let w = max(160, area.w + sizing.dw), h = max(100, area.h + sizing.dh)
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: Radius.panel)
                .fill(PaperLook.color(tint).opacity(0.05))
                .overlay { RoundedRectangle(cornerRadius: Radius.panel).strokeBorder(PaperLook.color(tint).opacity(0.35), style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])) }
                .frame(width: w, height: h)
                .allowsHitTesting(false)
            Text(area.label).font(.system(size: TextSize.body, weight: .semibold)).foregroundStyle(Color(white: 0.33))
                .padding(.horizontal, 6).background(look.canvas)
                // The label is also the drag handle. Keep it reachable at the top of the board.
                .offset(x: 14, y: max(-9, -area.y - moving.dy))
                .gesture(DragGesture(coordinateSpace: .global)
                    .onChanged { value in
                        if start == nil { start = spots.filter { notes.contains($0.key) } }
                        guard let start else { return }
                        moving = area.dragOffset(dx: value.translation.width / model.canvasZoom,
                                                 dy: value.translation.height / model.canvasZoom, notes: start)
                        for (id, spot) in start { model.dragging[id] = .init(x: spot.x + moving.dx, y: spot.y + moving.dy) }
                    }
                    .onEnded { _ in
                        guard let start else { return }
                        var moved = area
                        moved.x += moving.dx
                        moved.y += moving.dy
                        // The area and its notes as one move: an id-less note gets its id first; one that can't, and the
                        // whole move is refused (everything snaps back).
                        var moves: [String: NoteCanvas.Spot] = [:]
                        for id in start.keys { if let spot = model.dragging[id] { moves[id] = spot } }
                        model.moveGroup(book.name, area: moved, notes: moves)
                        self.start = nil
                        moving = (0, 0)
                    })
                .contextMenu {
                    Button("Rename…") {
                        model.words(about: book.name, "Rename the area", "What does it hold?", value: area.label) { label, asked in
                            var renamed = area
                            renamed.label = label
                            model.edit(asked.notebook, .area(renamed))
                        }
                    }
                    Button("Remove the area") { model.edit(book.name, .removeArea(area.id)) }
                }
            Image(systemName: "arrow.down.right").font(.system(size: TextSize.micro, weight: .semibold)).foregroundStyle(PaperLook.color(tint).opacity(0.5))
                .frame(width: 18, height: 18).contentShape(.rect)
                .offset(x: w - 20, y: h - 20)
                .gesture(DragGesture(coordinateSpace: .global)
                    .onChanged { value in sizing = (value.translation.width / model.canvasZoom, value.translation.height / model.canvasZoom) }
                    .onEnded { _ in
                        var sized = area
                        sized.w = w
                        sized.h = h
                        model.edit(book.name, .area(sized))
                        sizing = (0, 0)
                    })
        }
        .offset(x: area.x + moving.dx, y: area.y + moving.dy)
    }
}

/// Words written on the canvas.
struct CanvasWords: View {
    let words: NoteCanvas.Words
    let look: NotesLook
    let model: NotesModel
    let book: Notebook
    @State private var moving: (dx: Double, dy: Double) = (0, 0)

    var body: some View {
        Text(words.text).font(.custom("Georgia", size: TextSize.heading).italic()).foregroundStyle(look.dark ? Color(white: 0.75) : Color(white: 0.33))
            .fixedSize()
            .offset(x: words.x + moving.dx, y: words.y + moving.dy)
            .gesture(DragGesture(coordinateSpace: .global)
                .onChanged { value in
                    moving = (max(-words.x, value.translation.width / model.canvasZoom),
                              max(-words.y, value.translation.height / model.canvasZoom))
                }
                .onEnded { _ in
                    var moved = words
                    moved.x = max(0, words.x + moving.dx)
                    moved.y = max(0, words.y + moving.dy)
                    model.edit(book.name, .words(moved))
                    moving = (0, 0)
                })
            .contextMenu {
                Button("Edit…") {
                    model.words(about: book.name, "Edit the words", "Your words:", value: words.text) { text, asked in
                        var edited = words
                        edited.text = text
                        model.edit(asked.notebook, .words(edited))
                    }
                }
                Button("Remove") { model.edit(book.name, .removeWords(words.id)) }
            }
    }
}

/// Arrows between notes: a gentle curve from one paper's edge to the other's, with a head.
struct CanvasArrows: View {
    let arrows: [NoteCanvas.Arrow]
    let spots: [String: NoteCanvas.Spot]

    var body: some View {
        Canvas { context, _ in
            let half = NoteCanvas.cell / 2
            for arrow in arrows {
                guard let a = spots[arrow.from], let b = spots[arrow.to] else { continue }
                let from = CGPoint(x: a.x + half, y: a.y + half), to = CGPoint(x: b.x + half, y: b.y + half)
                let start = Self.edge(from, toward: to), end = Self.edge(to, toward: from)
                var path = Path()
                path.move(to: start)
                let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 - 20)
                path.addQuadCurve(to: end, control: mid)
                let style = StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: arrow.dashed ? [5, 5] : [])
                context.stroke(path, with: .color(Color(white: 0.33)), style: style)
                let angle = atan2(end.y - mid.y, end.x - mid.x)
                var head = Path()
                head.move(to: end)
                head.addLine(to: CGPoint(x: end.x - 9 * cos(angle - 0.45), y: end.y - 9 * sin(angle - 0.45)))
                head.addLine(to: CGPoint(x: end.x - 9 * cos(angle + 0.45), y: end.y - 9 * sin(angle + 0.45)))
                head.closeSubpath()
                context.fill(head, with: .color(Color(white: 0.33)))
            }
        }
    }

    /// Where the line from a paper's middle toward `other` leaves the paper.
    static func edge(_ middle: CGPoint, toward other: CGPoint) -> CGPoint {
        let half = NoteCanvas.cell / 2 + 6
        let dx = other.x - middle.x, dy = other.y - middle.y
        let scale = half / max(abs(dx), abs(dy), 0.001)
        return CGPoint(x: middle.x + dx * min(1, scale), y: middle.y + dy * min(1, scale))
    }
}

extension NotesModel {
    var canvasZoom: Double { canvas?.layout?.zoom ?? 1 }
}
