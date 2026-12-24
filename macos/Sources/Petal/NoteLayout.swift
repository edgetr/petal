import CoreGraphics
import Foundation

// The pure side of AI sticky notes (StickyNotes.swift): what a note is stuck to, which notes fit what's in front,
// and telling browser tabs apart; and where a paper of Petal Notes the person moved sits on its window (NoteSpot).
// No AppKit, so macos/checks/run.sh checks it on its own.

/// What a note is stuck to: one browser tab, one window, or every window of an app ("All of Slack").
enum NoteScope: String, Codable, Sendable, CaseIterable {
    case tab, window, app
}

/// One browser tab, as far as Petal can tell it apart from the others.
/// - Chromium browsers: `id`, the tab's own id, which lasts as long as the browser runs (a tab dragged to another
///   window keeps it, and so does a Petal restart). `shared`: how many tabs of the whole browser (every window) have
///   its address (`NoteRules.sameURL`), itself included; nil when unknown. After the browser restarted (new ids), a
///   tab is found again by its address only when no other tab of the browser has it, now and when the note last saw
///   it, and no other note or kept chat fits it as well (`NoteRules.fitting`).
/// - Safari, Firefox and Zen give tabs no id: `element` stands for the tab's own button in its window's tab strip
///   (an Accessibility element, the same for as long as the tab lives, wherever it moves in its strip and whatever
///   page it shows). It means something only while this Petal runs, so it's never saved, and it's the only way such
///   a tab is found: after Petal or the browser restarts, its chat waits in Chats and opens as a plain chat. A tab
///   dragged to another window gets another button and loses its note. No strip (Safari hides it for a window's only
///   tab): no element. Their `shared` is always nil.
/// - `index`, `count`: its place in its window (1 is the first) and how many tabs the window had.
struct NoteTab: Codable, Equatable, Sendable {
    var id: String?
    var element: Int?
    var index: Int?
    var count: Int?
    var shared: Int?
    var url: String
    var title: String

    init(id: String? = nil, element: Int? = nil, index: Int? = nil, count: Int? = nil, shared: Int? = nil, url: String, title: String) {
        self.id = id
        self.element = element
        self.index = index
        self.count = count
        self.shared = shared
        self.url = url
        self.title = title
    }

    /// `element` is left out: it means nothing once Petal quits.
    enum CodingKeys: String, CodingKey { case id, index, count, shared, url, title }

    /// Petal can tell this tab from every other while the browser runs: by its id or its strip's button.
    var known: Bool { id != nil || element != nil }
}

/// Where the person left a note's paper on its window (Petal Notes; the chat's own panel never moves): tied to the
/// window's nearest corner, so it keeps its spot when the window moves or resizes. `dx`, `dy`: from that corner of the window to the same corner of the note (points,
/// y going up, as AppKit's screen coordinates).
struct NoteSpot: Codable, Equatable, Sendable {
    enum Corner: String, Codable, Sendable {
        case topLeft, topRight, bottomLeft, bottomRight
        var right: Bool { self == .topRight || self == .bottomRight }
        var top: Bool { self == .topLeft || self == .topRight }
    }

    var corner: Corner
    var dx: Double
    var dy: Double

    static func point(_ corner: Corner, of rect: CGRect) -> CGPoint {
        CGPoint(x: corner.right ? rect.maxX : rect.minX, y: corner.top ? rect.maxY : rect.minY)
    }

    /// The note at `panel`, stuck to the corner of `window` nearest its centre.
    static func stick(panel: CGRect, window: CGRect) -> NoteSpot {
        let right = panel.midX > window.midX
        let top = panel.midY > window.midY
        let corner: Corner = top ? (right ? .topRight : .topLeft) : (right ? .bottomRight : .bottomLeft)
        let a = point(corner, of: window), b = point(corner, of: panel)
        return NoteSpot(corner: corner, dx: Double(b.x - a.x), dy: Double(b.y - a.y))
    }

    /// The note's frame at `size` on `window`, kept whole on `screen` (the window's screen). Its stuck corner stays
    /// put as it grows: stuck by a top corner it grows down, by a bottom one up.
    func frame(size: CGSize, window: CGRect, screen: CGRect) -> CGRect {
        let a = Self.point(corner, of: window)
        let b = CGPoint(x: a.x + CGFloat(dx), y: a.y + CGFloat(dy))
        var x = corner.right ? b.x - size.width : b.x
        var y = corner.top ? b.y - size.height : b.y
        x = min(max(x, screen.minX), max(screen.minX, screen.maxX - size.width))
        // Too tall for the screen: its top stays on it (the header, where it's dragged).
        y = min(max(y, screen.minY), screen.maxY - size.height)
        return CGRect(x: x, y: y, width: size.width, height: size.height).integral
    }

    /// The same, for a paper the person may have left anywhere (`screens`: every screen's visible frame): kept
    /// whole on the screen the spot itself is mostly on, so a note dragged to another screen than its window's stays
    /// there; on none of them (a screen unplugged), on the window's (`screen`).
    func frame(size: CGSize, window: CGRect, screen: CGRect, screens: [CGRect]) -> CGRect {
        let free = frame(size: size, window: window, screen: CGRect(x: -1e7, y: -1e7, width: 2e7, height: 2e7))
        func area(_ visible: CGRect) -> CGFloat { let cut = visible.intersection(free); return cut.isNull ? 0 : cut.width * cut.height }
        let best = screens.max { area($0) < area($1) }
        return frame(size: size, window: window, screen: best.flatMap { area($0) > 0 ? $0 : nil } ?? screen)
    }
}

/// The window a note is stuck to: the app, the window server's number for the window and its title then; for a tab,
/// which tab. Kept with the chat (Chats.swift), so the chat still knows where it was asked. (A chat kept by an earlier
/// Petal may also say `spot`, where its panel was dragged to, and `mode`, the mode it was asked in: no longer read.)
struct NotePlace: Codable, Equatable, Sendable {
    var pid: Int32
    var app: String          // bundle id
    var appName: String
    var window: UInt32?      // CGWindowID; nil for an app with no window
    var title: String
    var desktop: Int?
    /// nil: a window (chats kept before notes could stick to tabs and apps).
    var scope: NoteScope? = nil
    var tab: NoteTab? = nil

    var kind: NoteScope { scope ?? .window }

    /// What the note's AI reads and uses (petal_look, petal_ui): its own window; for an app's note, and a tab's that
    /// knows its tab (checked before and after reading), its app's focused window; for a note asked where its app
    /// showed no window (Finder's desktop), nothing: never a window that app shows later.
    var target: NoteTarget {
        if kind == .app { return .focused }
        if let window { return .window(window) }
        return kind == .tab && tab != nil ? .focused : .nothing
    }

    /// Without anything a private app's window or tab said: its title, and its tab's address and title (the tab's
    /// place stays, so the note still knows its tab while the browser runs).
    var scrubbed: NotePlace {
        var place = self
        place.title = ""
        place.tab?.url = ""
        place.tab?.title = ""
        return place
    }
}

/// One of a browser's windows as its AppleScript lists it: the browser's own id for it, its scripted name, its frame
/// (top-left origin, as Accessibility counts) and its active tab's title.
struct ScriptedWindow: Equatable, Sendable {
    var id: String
    var name: String
    var frame: CGRect
    var tabTitle: String
}

/// Whether a tab note's own tab is the one its window shows (`NoteRules.tabCheck`).
enum TabCheck: Equatable, Sendable { case same, another, unknown }

/// The same, as a tab note's AI is told it: its tab showing (with that tab as read now and its window's number),
/// another tab showing, or Petal can't tell which, and why: no answer it could be sure of, or the browser hasn't been
/// asked yet whether Petal may see its tabs, or said no.
enum TabShown: Equatable, Sendable {
    /// `noWindow`: the note's window isn't among its browser's windows here (closed, on another Desktop, or the
    /// browser quit).
    enum Unsure: Equatable, Sendable { case unknown, notAsked, refused, noWindow }

    case shown(tab: NoteTab, window: UInt32)
    case another
    case unsure(Unsure)

    var showing: (tab: NoteTab, window: UInt32)? {
        if case .shown(let tab, let window) = self { return (tab, window) }
        return nil
    }
}

/// The window a note's AI reads and uses: its app's focused one, one window by its number, or none at all.
enum NoteTarget: Equatable, Sendable { case focused, window(UInt32), nothing }

/// What's in front, as notes see it: the app, its focused window, and the browser's active tab (nil when it isn't
/// a browser, Petal may not ask it, or it's kept private). `window` nil: no window, when the app said it has none in
/// front (`none`, as Finder on the desktop), else Petal couldn't read it (one still opening, an app slow to answer).
struct FrontPlace: Equatable, Sendable {
    var pid: Int32
    var app: String
    var window: UInt32?
    var tab: NoteTab?
    var none = false
}

enum NoteRules {
    /// The same address: a trailing slash doesn't count, a #fragment does (an app's own pages often differ only by it).
    static func sameURL(_ a: String, _ b: String) -> Bool {
        let x = plain(a, fragment: true), y = plain(b, fragment: true)
        return !x.isEmpty && x == y
    }

    /// How many of the browser's tabs (`urls`: every tab of every window) have the address `url` (`sameURL`, as
    /// matching uses), itself included; nil when unknown: no address, or the listing doesn't have it.
    static func shared(_ url: String, among urls: [String]) -> Int? {
        let count = urls.filter { sameURL($0, url) }.count
        return count > 0 ? count : nil
    }

    /// The same page, whatever its #fragment.
    static func samePage(_ a: String, _ b: String) -> Bool {
        let x = plain(a, fragment: false), y = plain(b, fragment: false)
        return !x.isEmpty && x == y
    }

    private static func plain(_ url: String, fragment keep: Bool) -> String {
        var text = url.trimmingCharacters(in: .whitespaces)
        var fragment = ""
        if let hash = text.firstIndex(of: "#") {
            fragment = String(text[text.index(after: hash)...])
            text = String(text[..<hash])
        }
        while text.hasSuffix("/") { text.removeLast() }
        return keep && !fragment.isEmpty && !text.isEmpty ? text + "#" + fragment : text
    }

    /// Whether `front` is the note's tab. While the browser runs, only its own id (Chromium) or its own button in
    /// the tab strip (Safari, Firefox, Zen) says so: wherever it moved, whatever page it shows, never another tab on
    /// the same address. A Chromium tab after its browser restarted: only an address no other tab of the browser
    /// has, now and when the note last saw its tab (`byAddress`). Safari, Firefox and Zen tabs never by address.
    static func sameTab(_ note: NoteTab, pid notePID: Int32, _ front: NoteTab, pid frontPID: Int32) -> Bool {
        if notePID == frontPID {
            if let a = note.id, let b = front.id { return a == b }
            if let a = note.element, let b = front.element { return a == b }
            // It has its own id or element, and the tab in front another kind or none: not its tab.
            if note.known { return false }
        }
        return byAddress(note, front)
    }

    /// Whether the tab read a moment ago still shows, on the same page: by its id or its button, and a window's only tab
    /// that has neither (Safari hides the strip then) by being its only one still.
    static func stillShows(_ was: NoteTab, _ now: NoteTab) -> Bool {
        guard sameURL(now.url, was.url) else { return false }
        if was.known { return was.id != nil && was.id == now.id || was.element != nil && was.element == now.element }
        return !now.known && was.count == 1 && now.count == 1
    }

    /// A Chromium tab found again by its address alone, after its browser restarted: the only tab of the whole
    /// browser with it, as it was when the note last saw its tab, onto a tab with an id of its own.
    static func byAddress(_ note: NoteTab, _ front: NoteTab) -> Bool {
        note.id != nil && front.id != nil && note.shared == 1 && front.shared == 1 && sameURL(note.url, front.url)
    }

    /// A tab note that fits by the tab's own id or element in the same run of the browser: certain.
    static func surely(_ place: NotePlace, _ front: FrontPlace) -> Bool {
        guard place.kind == .tab, place.pid == front.pid, let tab = place.tab, let now = front.tab else { return false }
        if let a = tab.id, let b = now.id { return a == b }
        if let a = tab.element, let b = now.element { return a == b }
        return false
    }

    /// Two frames the same, give or take the 2 points browsers and Accessibility round differently.
    static func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) <= 2 && abs(a.minY - b.minY) <= 2 && abs(a.width - b.width) <= 2 && abs(a.height - b.height) <= 2
    }

    /// Which of a browser's windows, as its AppleScript lists them (`rows`), is the window Accessibility calls `title`
    /// at `frame` (Chromium browsers: their script's window id isn't the window server's number). The frame must
    /// match: one window there is that window; among several, the one whose name or active tab's title `title` starts
    /// with (a browser adds its own name after it, " - Google Chrome", and may add a mark to its scripted name while a
    /// tab plays sound, "… 🔊"); anything else, none. Never a guess between two.
    static func scriptedWindow(title: String, frame: CGRect, rows: [ScriptedWindow]) -> Int? {
        let there = rows.indices.filter { sameFrame(rows[$0].frame, frame) }
        if there.count == 1 { return there[0] }
        let pool = there.isEmpty && !rows.isEmpty && rows.allSatisfy({ $0.frame.isEmpty }) ? Array(rows.indices) : there
        let named = pool.filter { index in
            [rows[index].name, rows[index].tabTitle].contains { !$0.isEmpty && title.hasPrefix($0) }
        }
        if named.count == 1 { return named[0] }
        return there.isEmpty && pool.count == 1 && !rows[0].tabTitle.isEmpty && title.contains(rows[0].tabTitle) ? 0 : nil
    }

    /// What a tab note's own window shows, from the browser's answer (`front`: that window, its tab as the browser
    /// tells it): its own tab (by its id or its strip's button), another tab (the browser told a tab Petal can tell
    /// apart, and it isn't the note's), or not known (a tab Petal can't tell apart, or no tab at all).
    static func tabCheck(_ place: NotePlace, _ front: FrontPlace) -> TabCheck {
        if surely(place, front) { return .same }
        guard place.kind == .tab, place.pid == front.pid, let tab = place.tab, let now = front.tab else { return .unknown }
        if let a = tab.id, let b = now.id, a != b { return .another }
        if tab.id == nil, now.id == nil, let a = tab.element, let b = now.element, a != b { return .another }
        return .unknown
    }

    /// The note's tab as it is now: its id or element, place, address and title follow it (a private app's address
    /// and title are never kept). A read that didn't count the tabs sharing its address (`shared` nil) keeps the
    /// count made for the same address; a new address drops it.
    static func follow(_ tab: NoteTab, to front: NoteTab, keepWords: Bool) -> NoteTab {
        var next = tab
        if front.id != nil { next.id = front.id }
        if front.element != nil { next.element = front.element }
        next.index = front.index
        next.count = front.count
        if front.shared != nil || !sameURL(tab.url, front.url) { next.shared = front.shared }
        if keepWords {
            next.url = front.url
            next.title = front.title
        }
        return next
    }

    /// An Accessibility frame (top-left origin, y going down) in AppKit's screen coordinates (bottom-left, y up).
    static func appKitFrame(_ frame: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
    }

    /// The screen a window is on: the one it covers most (else the first).
    static func screen(for window: CGRect, in screens: [CGRect]) -> CGRect? {
        func covered(_ screen: CGRect) -> CGFloat {
            let part = screen.intersection(window)
            return part.isNull ? 0 : part.width * part.height
        }
        let best = screens.max { covered($0) < covered($1) }
        return (best.map(covered) ?? 0) > 0 ? best : screens.first
    }
}
