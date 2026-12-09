import AppKit
import Observation
import SwiftUI

extension NotePlace {
    /// The app a note looks at: its window's (still the same app), or for an app's note that app, wherever it is.
    @MainActor var running: NSRunningApplication? {
        if kind == .app { return Self.running(app) }
        return NSRunningApplication(processIdentifier: pid).flatMap { $0.bundleIdentifier == app && !$0.isTerminated ? $0 : nil }
    }

    /// One app running with that bundle id (the one in front first), from the list NSWorkspace keeps up to date as
    /// apps open and quit: never a question to Launch Services on the main thread.
    @MainActor static func running(_ bundleID: String) -> NSRunningApplication? {
        guard !bundleID.isEmpty else { return nil }
        if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier == bundleID, !front.isTerminated,
           !RunBrowsers.isRun(front.processIdentifier) { return front }
        return NSWorkspace.shared.personsApplications.first { $0.bundleIdentifier == bundleID && !$0.isTerminated }
    }

    /// As it may be kept or shown: a private app's (`aiNeverLook`) without its titles and addresses.
    @MainActor var sanitized: NotePlace { PetalApp.shared.assist.neverLook(app) ? scrubbed : self }
}

/// One AI session (the quick question chat, or a helper running on one of Petal Notes). Each has its own chat
/// process, so several work at once, and a helper looks at its own note's place wherever the person has gone since.
@MainActor @Observable
final class StickyNote {
    let agent = Agent()
    var id: UUID { agent.noteID }
    var draft = ""
    var attachments: [URL] = []
    var quotes: [ClaudePanel.Quote] = []
    /// Done while the person was somewhere else: the AI button wears a small nudge.
    var ready = false
    /// A helper in one of Petal Notes (NoteHelpers): that note's id. Its cards, steps and answer go on the note.
    @ObservationIgnored var paper: String?
    /// A helper of a note in a Private notebook: never in the AI button's previews (checked again when shown).
    @ObservationIgnored var secret = false
    /// A second opinion's helper (its own agent beside the note's).
    @ObservationIgnored var reviewer = false
    /// A helper whose note moved to a place that isn't in front: it waits for it (its default look and act refused).
    @ObservationIgnored var waitingForPlace = false

    var place: NotePlace? {
        get { agent.place }
        set { agent.place = newValue }
    }

    /// Bound to a window, tab or app.
    var attached: Bool { place != nil }
}

extension ClaudePanel {
    /// No more than this many notes work at once; the next waits for one to finish.
    static let atOnce = 4

    /// How many notes hold a place among the `atOnce` at work: those running, and a helper whose turn ended asking
    /// the person (Allow or Don't), which is the same run going on (`Agent.holdsPlace`).
    var working: Int { notes.filter { $0.agent.holdsPlace }.count }
    /// The same, not counting `agent`'s own place: what its next turn has to fit beside.
    func working(besides agent: Agent) -> Int { notes.filter { $0.agent !== agent && $0.agent.holdsPlace }.count }

    func note(withID id: String) -> StickyNote? { notes.first { $0.id.uuidString == id } }

    /// Why a note's helper can't look or act on its default target now (its note's place isn't in front), or nil.
    func helperWaiting(_ id: String?) -> String? {
        // Never named: what an AI is told of a place is only what NoteShield made of it.
        guard let id, let note = note(withID: id), note.paper != nil, note.waitingForPlace else { return nil }
        return "This note's place isn't in front: Petal is waiting for it. Say so in one line, and go on once it's there."
    }

    /// The place a helper's tools look at (nil for the quick question, which looks at what's in front).
    func placed(_ id: String?) -> NotePlace? {
        guard let id, let note = note(withID: id), note.paper != nil else { return nil }
        return note.place
    }

    /// The note holding a kept chat, if one does: a chat is only ever carried on by one note.
    func live(chat id: UUID) -> StickyNote? { notes.first { $0.agent.chatID == id } }

    /// The quick question is answering with its panel closed (the AI button shows it's working).
    var looseWorking: Bool { loose.agent.running && !(isOpen && current === loose) }

    /// The one chat stuck to no window: kept, so closing and opening again never loses it.
    var looseNote: StickyNote {
        if !notes.contains(where: { $0 === loose }) { notes.append(loose) }
        return loose
    }

    /// A chat picked from the list: becomes the quick question chat (stuck to no window).
    func restoreNote(_ chat: SavedChat) {
        // The chat being left stops using the person's apps, and its question waiting is answered Don't: it never
        // carries on (or asks) behind the chat picked. The one picked, when it's the same, carries on.
        if live(chat: chat.id) !== current { PetalApp.shared.assist.computer.end(current.id.uuidString) }
        if let note = live(chat: chat.id) {
            note.place = nil
            loose = note
        } else if loose.agent.running {
            let note = StickyNote()
            note.agent.restore(chat)
            notes.append(note)
            loose = note
        } else {
            loose.agent.restore(chat)
        }
        present(looseNote)
        prune()
    }

    /// Idle plain chats no longer showing are let go (all are kept in Chats).
    func prune(sparing spared: StickyNote? = nil) {
        let keep = { (note: StickyNote) in
            note === spared || note === self.current || note === self.loose || note.agent.running || note.ready || !note.agent.waiting.isEmpty
                || note.paper != nil
        }
        let gone = notes.filter { !keep($0) && $0.place == nil }
        notes.removeAll { !keep($0) && $0.place == nil }
        // A note let go takes its window's ids and what it was allowed in apps with it.
        for note in gone { PetalApp.shared.assist.computer.end(note.id.uuidString, forget: true) }
    }

    /// Where notes do their Accessibility work (looking up windows), never the main thread.
    nonisolated static let windowQueue = DispatchQueue(label: "petal.notes.windows", qos: .userInitiated)
    /// Where a browser is asked which tab it shows (AppleScript can take a while): never the main thread.
    nonisolated static let tabQueue = DispatchQueue(label: "petal.notes.tabs", qos: .userInitiated)

    /// What's in front in an app: its focused window's number, title and frame (Accessibility's, top-left origin),
    /// and in a browser Petal may read (not a private one) its active tab.
    struct FrontRead: Sendable {
        var window: CGWindowID?
        /// The app said it has no window in front (as Finder on the desktop): not a window Petal couldn't read.
        var none = false
        var title = ""
        var frame: CGRect?
        var tab: NoteTab?
    }

    /// Bumped when the apps kept private change: a tab read under way for an app made private meanwhile is dropped.
    nonisolated static let privacy = Generation()

    /// Reads what's in front in an app, off the main thread. The browser's tab is read from its front window, the
    /// window from Accessibility: the tab counts only when the same window is in front before and after it's read
    /// (once more if not, else no tab). An app made private meanwhile has nothing of its tab or title kept.
    /// `tabs: false` leaves the browser's tab unread (no AppleScript: Petal Notes asks only when a note needs it).
    static func readFront(of running: NSRunningApplication, tabs wanted: Bool = true, _ done: @escaping @MainActor (FrontRead) -> Void) {
        let pid = running.processIdentifier
        let bundle = running.bundleIdentifier ?? ""
        let tabs = wanted && Browsers.kind(bundle) != nil && !PetalApp.shared.assist.neverLook(bundle)
        let privacy = Self.privacy.now
        let finish: @Sendable (FrontRead) -> Void = { read in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    var read = read
                    // Checked again as it's used, on the main thread where the setting changes.
                    if !Self.privacy.current(privacy) { read.tab = nil }
                    if PetalApp.shared.assist.neverLook(bundle) { read.tab = nil; read.title = "" }
                    done(read)
                }
            }
        }
        windowQueue.async {
            let seen = focusedWindow(pid)
            guard tabs else { return finish(seen) }
            tabQueue.async {
                var read = seen
                for _ in 0..<2 {
                    guard Self.privacy.current(privacy) else { read.tab = nil; break }
                    let tab = Browsers.activeTab(pid: pid, bundleID: bundle)
                    let after = focusedWindow(pid)
                    if after.window == read.window, after.none == read.none {
                        read = after
                        read.tab = tab
                        break
                    }
                    // Another window came forward while the tab was read: the tab may be either's.
                    read = after
                    read.tab = nil
                }
                finish(read)
            }
        }
    }

    /// For a note stuck to a tab: the tab its window shows now, when that's the note's own tab (with the window's
    /// number), else nil: another tab shows, or Petal can't tell (`tabState` says which). A tab note's AI reads and
    /// acts only on its own tab (`NoteRules.surely`: its id, or its button in the tab strip, in the same run of the
    /// browser), never on whichever tab its window shows by then, nor one on its address. Asks Accessibility and the
    /// browser: never on the main thread.
    nonisolated static func tabShowing(_ place: NotePlace) -> (tab: NoteTab, window: CGWindowID)? {
        tabState(place).showing
    }

    /// The same, saying which when it isn't: another tab is showing (the browser answered with a tab Petal can tell
    /// apart, and it isn't the note's), or Petal can't tell (no answer, not allowed to ask the browser, its window not
    /// found among the browser's). Before it says it can't tell, one more way to be sure: the note's window is its
    /// browser's focused window, before and after the browser is asked, and the browser's front window's active tab
    /// is the note's own (by its id or button). Off the main thread.
    nonisolated static func tabState(_ place: NotePlace) -> TabShown {
        let access: Browsers.Access = Browsers.kind(place.app) == .gecko ? .allowed : Browsers.access(place.app)
        let unsure: TabShown = .unsure(access == .notAsked ? .notAsked : access == .denied ? .refused : .unknown)
        guard place.kind == .tab, place.tab != nil, Windows.trusted else { return unsure }
        let app = AXUIElementCreateApplication(place.pid)
        AXUIElementSetMessagingTimeout(app, 0.3)
        let element: AXUIElement?
        // Whether the browser listed its windows (and the note's isn't among them), or is gone.
        var listed = false
        if let number = place.window {
            let all: [AXUIElement]? = Windows.value(app, kAXWindowsAttribute)
            listed = all != nil || NSRunningApplication(processIdentifier: place.pid) == nil
            element = all?.first { Windows.id(of: $0) == number }
        } else {
            element = Windows.value(app, kAXFocusedWindowAttribute)
        }
        // Its window not among the browser's (closed, on another Desktop, the browser quit): said so, never "try again".
        if element == nil, listed { return .unsure(.noWindow) }
        guard let element, let number = Windows.id(of: element), let frame = Windows.frame(of: element) else { return unsure }
        let window = Browsers.Window(number: number, title: Windows.value(element, kAXTitleAttribute) ?? "", frame: frame)
        if let now = Browsers.shownTab(pid: place.pid, bundleID: place.app, window: window, element: element) {
            switch NoteRules.tabCheck(place, FrontPlace(pid: place.pid, app: place.app, window: number, tab: now)) {
            case .same: return .shown(tab: now, window: number)
            case .another: return .another
            case .unknown: break
            }
        }
        // Its window is the browser's focused one, and stays so while the browser tells its front window's tab, whose
        // title starts that window's own (so the front window the browser means is that very one).
        guard access == .allowed else { return unsure }
        let focused = { (Windows.value(app, kAXFocusedWindowAttribute) as AXUIElement?).flatMap { Windows.id(of: $0) } }
        guard focused() == number, let active = Browsers.activeTab(pid: place.pid, bundleID: place.app), focused() == number,
              !active.title.isEmpty, (Windows.value(element, kAXTitleAttribute) as String? ?? "").hasPrefix(active.title),
              NoteRules.tabCheck(place, FrontPlace(pid: place.pid, app: place.app, window: number, tab: active)) == .same
        else { return unsure }
        return .shown(tab: active, window: number)
    }

    /// What a tab note's AI hears when its tab isn't known to be showing in its window: Petal didn't read or use
    /// anything there. Another tab showing: the person is asked to show it; Petal can't tell: never that (they may be
    /// looking at it), but what helps. `browser`: the browser's name.
    nonisolated static func tabWords(_ state: TabShown, browser: String) -> String {
        let name = browser.isEmpty ? "the browser" : browser
        let help: String
        switch state {
        case .shown:
            return "This note's tab changed while Petal read it (another page, or it moved), so nothing of what was read is told: look again."
        case .another:
            return "Another tab is showing in this note's window, so Petal didn't read or use it: a tab's note works only on its own tab. Ask the person to switch back to that tab (if they closed it, the note has nothing to read); front: true uses what's in front instead."
        case .unsure(.notAsked):
            help = "Petal hasn't been allowed to see \(name)'s tabs yet: the person can allow it from this note's place menu (Let Petal see \(name)’s tabs…), then ask again."
        case .unsure(.refused):
            help = "\(name) refused to let Petal see its tabs: the person can allow it in System Settings › Privacy & Security › Automation, then ask again."
        case .unsure(.unknown):
            help = "Try once more in a moment."
        case .unsure(.noWindow):
            return "This note's window isn't open in \(name) where Petal can see it (it was closed, is on another Desktop, or \(name) quit), so nothing was read or used. Say so to the person in one line; front: true uses what's in front instead."
        }
        return "Petal couldn't tell which tab this note's window is showing, so nothing was read or used there (it never works on another tab). \(help) Don't ask the person to switch tabs: they may be looking at it."
    }

    /// The same where it isn't known which: nothing more was done on the note's tab.
    nonisolated static let tabNotShowing = "This note's tab isn't known to be the one showing in its window now (another tab is, or Petal can't tell which), so Petal didn't read or use it: it never works on another tab."

    /// What a note's AI hears when it was asked where its app showed no window (Finder's desktop): it has none.
    nonisolated static func noWindow(_ app: String) -> String {
        "This note was opened where \(app.isEmpty ? "its app" : app) showed no window, so it has no window to look at or use. front: true uses what's in front now."
    }

    /// A tab note's tab was just seen showing in its window (its AI read or used it there): the note follows it (a new
    /// address, place or window). Only while the note is still stuck where it was checked; a private app's words are
    /// never kept.
    func tabSeen(note id: String, was place: NotePlace, tab: NoteTab, window: CGWindowID) {
        let quiet = PetalApp.shared.assist.neverLook(place.app)
        guard let note = note(withID: id), note.place == place, var next = note.place, let old = next.tab else { return }
        next.tab = NoteRules.follow(old, to: tab, keepWords: !quiet)
        next.window = window
        if next != note.place { note.place = next }
    }

    /// An app's focused window: its number, title and frame; or that it has none (it answered so, rather than not
    /// answering). Off the main thread.
    nonisolated private static func focusedWindow(_ pid: pid_t) -> FrontRead {
        var read = FrontRead()
        guard Windows.trusted else { return read }
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.3)
        var raw: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, kAXFocusedWindowAttribute as CFString, &raw) {
        case .success:
            guard let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { break }
            let window = raw as! AXUIElement
            read.window = Windows.id(of: window)
            read.title = Windows.value(window, kAXTitleAttribute) ?? ""
            read.frame = Windows.frame(of: window)
        case .noValue:
            read.none = true
        default:
            break
        }
        return read
    }

    // MARK: Private apps and lifecycle

    /// Records the private apps list at launch and scrubs any kept chat whose app was made private while Petal was closed.
    func startNotes() {
        privateApps = PetalApp.shared.config.strings("aiNeverLook")
        Chats.list { chats in
            for var chat in chats {
                let sanitized = chat.place?.sanitized
                if sanitized != chat.place {
                    chat.place = sanitized
                    Chats.save(chat)
                }
            }
        }
    }

    /// Settings changed: if the apps kept private changed, drop tab reads under way and scrub titles and addresses.
    func notesSettingChanged() {
        let hidden = PetalApp.shared.config.strings("aiNeverLook")
        if hidden != privateApps {
            privateApps = hidden
            Self.privacy.cancel()
            forgetPrivateWords()
        }
    }

    /// An app was made private: what its windows and tabs said (titles, addresses) goes from every note and kept chat.
    private func forgetPrivateWords() {
        for note in notes {
            if let place = note.place, place.sanitized != place { note.place = place.sanitized }   // saved again by its chat
            if let kept = note.agent.keptPlace { note.agent.keptPlace = kept.sanitized }
        }
        Chats.list { [weak self] chats in
            guard let self else { return }
            for chat in chats {
                guard let place = chat.place, place.sanitized != place else { continue }
                if let note = self.live(chat: chat.id) {
                    if let now = note.agent.saved, now.id == chat.id { Chats.save(now) }
                } else {
                    var clean = chat
                    clean.place = place.sanitized
                    Chats.save(clean)
                }
            }
        }
    }

    /// A chat deleted from the list stays deleted: a note holding it starts afresh.
    func forget(_ chat: SavedChat) {
        for note in notes where note.agent.chatID == chat.id {
            note.agent.reset()
            note.ready = false
        }
    }

    // MARK: Done while away

    /// A note's turn ended.
    func finished(_ note: StickyNote) {
        startWaiting()
        // A helper in a note: its answer goes on the note.
        if note.paper != nil { return PetalApp.shared.paper.helpers.finished(note) }
        // The quick question (stuck nowhere): its answer came while its panel was closed.
        guard note === loose, !(isOpen && current === note), note.agent.messages.contains(where: { $0.kind == .user }) else { return }
        note.ready = true
    }

    /// Notes waiting for room start, in order, while fewer than `atOnce` work. Called whenever a run ends or is
    /// ended (a new chat, a chat picked from the list).
    func startWaiting() {
        // A helper's turn starts only while its run admits it (paused: it keeps waiting; stopped: never).
        for note in notes where !note.agent.waiting.isEmpty && working(besides: note.agent) < Self.atOnce && note.agent.admitted { note.agent.runWaiting() }
    }
}

/// An app's icon, never read from the disk on the main thread: the one Petal has already, else a plain one until
/// it's loaded in the background.
struct AppIconView: View {
    let id: String
    let size: CGFloat
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image = image ?? Apps.cachedIcon(id) {
                Image(nsImage: image).resizable()
            } else {
                Image(systemName: "app").resizable().foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .task(id: id) { if Apps.cachedIcon(id) == nil { Apps.loadIcon(id) { image = $0 } } }
    }
}
