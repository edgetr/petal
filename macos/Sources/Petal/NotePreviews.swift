import AppKit
import Observation
import ScreenCaptureKit
import SwiftUI

/// What's at work (`AtWorkCard`, from Petal's menu in the menu bar and in the Dock): each sticky note that's working,
/// waiting for the person, or done and not seen yet, with a live picture of the window it works in (refreshed once
/// a second while the card is open), its latest step, and Stop. Clicking one brings its window (and tab) forward
/// and opens the note there.
struct NotePreviewItem: Identifiable, Equatable {
    let id: UUID
    /// Its app's bundle id ("" for a chat stuck to no window).
    let app: String
    let appName: String
    /// The chat's first words.
    let title: String
    let line: String
    let working: Bool
    let needsYou: Bool
    /// A private app (`aiNeverLook`): no picture, only its name.
    let hidden: Bool
    let pid: pid_t
    /// The window it works in, when known (an app's note: the one its AI last looked at, or its app's first).
    let window: CGWindowID?
    /// Stuck to a window that's still there: it has a picture, and clicking it brings that window forward.
    let attached: Bool
    /// Stuck to all of its app: its picture may be any of that app's windows.
    var appWide = false
    /// The run works on a hidden display of its own (RunDisplays): the tile shows that display, live, with Show me.
    var display: UUID? = nil
    /// An AI session outside Petal (T3 Code, a terminal), which has no note: its display's own tile.
    var outside = false

    var seen: NotePicture.Seen {
        NotePicture.Seen(app: app, attached: attached, pid: pid, window: window, hidden: hidden, appWide: appWide)
    }
    /// Its picture may show: stuck to a window still there, of an app not kept private.
    var pictured: Bool { NotePicture.shows(seen) }
}

extension ClaudePanel {
    /// One note's line, from its chat and Petal AI's question waiting.
    func facts(_ note: StickyNote) -> NoteStatus.Facts {
        let agent = note.agent
        let asking = PetalApp.shared.assist.pending.flatMap { $0.owner == note.id.uuidString ? $0.title : nil }
        let waiting = !agent.running && !agent.waiting.isEmpty
        return NoteStatus.Facts(running: agent.running || waiting, ready: note.ready, asking: asking, needs: agent.needs,
                                activity: waiting ? "Waiting for another note to finish" : agent.activity.text,
                                waitingForDisplay: PetalApp.shared.displays.waits(note.id.uuidString),
                                waitingForApp: PetalApp.shared.displays.waitsForApp(note.id.uuidString))
    }

    /// The notes the card shows, waiting for the person first.
    var previewItems: [NotePreviewItem] {
        // A helper of a note in a Private notebook never shows here.
        let helpers = PetalApp.shared.paper.helpers
        let all = notes.filter { $0.paper == nil || helpers.previewable($0) }.map { ($0, facts($0)) }
        let assist = PetalApp.shared.assist
        let displays = PetalApp.shared.displays
        // An AI session outside Petal working on a display of its own has no note: a tile of its own, after the notes.
        let outside = displays.outside.map { display in
            NotePreviewItem(id: display.id, app: "", appName: "", title: display.label.isEmpty ? "An AI session" : display.label,
                            line: "Working on a hidden screen", working: true, needsYou: false, hidden: false, pid: 0, window: nil,
                            attached: false, display: display.id, outside: true)
        }
        return NoteStatus.order(all.map(\.1)).map { index in
            let (note, facts) = all[index]
            let place = note.attached ? note.place : nil
            let window = place.flatMap { $0.kind == .app ? assist.computer.maps[note.id.uuidString]?.windowID : $0.window }
            // Private by the app it was stuck to, even once that window is gone (or the chat kept it from before).
            let hidden = NotePicture.hidden(app: note.place?.app ?? note.agent.keptPlace?.app, private: assist.neverLook)
            // A helper's chat keeps no message of the person's: its tile is named by its note, its body redacted first
            // (the app's name while the vault's index isn't ready or can't be read).
            if note.paper != nil, VaultIndex.cached() == nil { VaultIndex.warm() }
            let title = note.paper.flatMap { PetalApp.shared.paper.helpers.paper($0) }.map { paper in
                NoteShield.previewTitle(body: paper.file.body, index: VaultIndex.cached(), fallback: place?.appName ?? "")
            } ?? note.agent.title
            return NotePreviewItem(id: note.id, app: place?.app ?? "", appName: place?.appName ?? "", title: title,
                                   line: NoteStatus.line(facts), working: facts.running, needsYou: NoteStatus.needsYou(facts),
                                   hidden: hidden, pid: place?.pid ?? 0, window: window, attached: place != nil,
                                   appWide: place?.kind == .app, display: displays.display(for: note.id.uuidString)?.id)
        } + outside
    }

    /// Some note waits for the person (its window in front, its tab showing, an answer) and isn't open in front of
    /// them: Petal's icon in the Dock wears a badge.
    var needsYou: Bool {
        notes.contains { (NoteStatus.needsYou(facts($0)) || $0.ready && $0.place == nil) && !(isOpen && current === $0) }
    }

    /// A note picked in the preview: its window (and tab) comes forward and it opens there; a chat stuck to no window
    /// (or one whose window is gone) opens as it is.
    func openFromPreview(_ id: UUID) {
        // An outside session's tile has no note to open: clicking it is Show me.
        guard let note = notes.first(where: { $0.id == id }) else { return showFromPreview(id) }
        if note.paper != nil { return PetalApp.shared.paper.helpers.show(note) }
        present(note)
    }

    /// Stop on a note in the preview: its reply ends where it is, and what it was doing in the app with it. One
    /// still waiting for room never starts: what it was to send goes back into the note, unsent.
    func stopFromPreview(_ id: UUID) {
        guard let note = notes.first(where: { $0.id == id }) else { return PetalApp.shared.displays.stop(tile: id) }
        stop(note)
    }

    /// Show me, on a run with a hidden display of its own: its windows come to the person's screen, and it goes on.
    func showFromPreview(_ id: UUID) {
        let displays = PetalApp.shared.displays
        if let note = notes.first(where: { $0.id == id }) { return displays.showMe(caller: note.id.uuidString) }
        if let display = displays.display(tile: id) { displays.showMe(group: display.group) }
    }

    /// Stop, from the preview or the note's own panel.
    func stop(_ note: StickyNote) {
        // A note's helper stops through its run (NoteHelpers.stop), wherever Stop was pressed.
        if let paper = note.paper { return PetalApp.shared.paper.helpers.stop(paper) }
        if let unsent = note.agent.withdrawWaiting() {
            note.draft = [unsent, note.draft].filter { !$0.isEmpty }.joined(separator: "\n\n")
            return
        }
        note.agent.stop()
    }
}

extension Capture {
    /// One picture of each note's window, by its window server number and process (covered windows too, and windows
    /// on another Desktop); only a note on all of an app falls back to that app's first ordinary window
    /// (NotePicture.pick). Each comes with the window it actually shows. Never a private app's.
    /// `excluding`: windows showing a Private notebook's note (NotePrivacy.excludedWindows): never pictured.
    static func notes(_ targets: [(id: UUID, seen: NotePicture.Seen)], height: CGFloat = 150, excluding: Set<Int> = []) async
        -> [UUID: (image: NSImage, shot: NotePicture.Shot)] {
        guard allowed, !targets.isEmpty, let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        else { return [:] }
        let windows = content.windows.filter { NotePrivacy.mayCapture(window: Int($0.windowID), excluded: excluding) }.compactMap { window in
            window.owningApplication.map { (shot: NotePicture.Shot(pid: $0.processID, window: window.windowID), window: window) }
        }
        let byShot = Dictionary(windows.map { ($0.shot.window, $0.window) }, uniquingKeysWith: { first, _ in first })
        var result: [UUID: (image: NSImage, shot: NotePicture.Shot)] = [:]
        for target in targets {
            let ordinary = { (shot: NotePicture.Shot) in
                byShot[shot.window].map { $0.windowLayer == 0 && $0.frame.width > 80 && $0.frame.height > 60 } ?? false
            }
            guard let shot = NotePicture.pick(target.seen, from: windows.map(\.shot), ordinary: ordinary),
                  let match = byShot[shot.window] else { continue }
            let configuration = SCStreamConfiguration()
            let scale = height * 2 / max(1, match.frame.height)
            configuration.width = Int(match.frame.width * scale)
            configuration.height = Int(match.frame.height * scale)
            configuration.showsCursor = false
            configuration.ignoreShadowsSingleWindow = true
            let filter = SCContentFilter(desktopIndependentWindow: match)
            if let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) {
                result[target.id] = (NSImage(cgImage: image, size: NSSize(width: image.width / 2, height: image.height / 2)), shot)
            }
        }
        return result
    }
}

/// What the card of what's at work shows, and the pictures in it, taken while it's open.
@MainActor @Observable
final class AtWork {
    @ObservationIgnored private var refresh: Timer?
    @ObservationIgnored private var capturing = false
    @ObservationIgnored private var count = 0
    @ObservationIgnored private var open = false
    /// Pictures of the windows the notes work in, by note, each with the note as it was when it was taken: shown only
    /// while the note still has that very window (`noteThumb`).
    private(set) var noteThumbs: [UUID: NotePicture.Kept<NSImage>] = [:]
    /// Made-up notes, for `Petal --snapshot`.
    @ObservationIgnored private var sample: [NotePreviewItem]?
    /// Made-up pictures of runs' hidden displays, for `Petal --snapshot`.
    @ObservationIgnored private var sampleDisplays: [UUID: NSImage] = [:]

    var items: [NotePreviewItem] { sample ?? PetalApp.shared.claude.previewItems }

    /// A note's picture, only if it's of the window the note has now: never its old window's after it moved.
    func noteThumb(_ item: NotePreviewItem) -> NSImage? { NotePicture.current(noteThumbs[item.id], now: item.seen) }

    /// The picture of a run's own hidden display (RunDisplays keeps the latest), for its tile.
    func displayThumb(_ item: NotePreviewItem) -> NSImage? {
        guard let id = item.display else { return nil }
        return sampleDisplays[id] ?? PetalApp.shared.displays.display(tile: id)?.picture
    }

    /// The card opened: pictures now, and new ones once a second until it closes (`stop`).
    func start() {
        open = true
        count = items.count
        capture()
        PetalApp.shared.displays.refreshPictures()
        refresh?.invalidate()
        refresh = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.again() }
        }
    }

    func stop() {
        open = false
        refresh?.invalidate()
        refresh = nil
        noteThumbs = [:]
    }

    /// Once a second while it's open: what's at work now (nothing: it closes), and new pictures.
    private func again() {
        let items = self.items
        if items.isEmpty { return PetalApp.shared.popups.closeWork() }
        if items.count != count {
            count = items.count
            PetalApp.shared.popups.refitWork()
        }
        // No picture kept of a window that's gone, of an app now kept private, or of a window the note left.
        keepCurrent()
        // The runs' own displays, live: a new picture of each about once a second while this is open.
        if sample == nil { PetalApp.shared.displays.refreshPictures() }
        capture()
    }

    private func keepCurrent() {
        let now = Dictionary(items.map { ($0.id, $0.seen) }, uniquingKeysWith: { first, _ in first })
        noteThumbs = noteThumbs.filter { id, kept in now[id].map { NotePicture.current(kept, now: $0) != nil } ?? false }
    }

    /// New pictures of the notes' windows, off the main thread (ScreenCaptureKit), one round at a time; none of a
    /// private app's.
    private func capture() {
        guard sample == nil, Capture.allowed, !capturing else { return }
        let items = self.items.filter(\.pictured)
        guard !items.isEmpty else { return }
        let taken = Dictionary(items.map { ($0.id, $0.seen) }, uniquingKeysWith: { first, _ in first })
        capturing = true
        Task {
            let excluded = PetalApp.shared.paper.privateWindowNumbers()
            let pictures = await Capture.notes(items.map { (id: $0.id, seen: $0.seen) }, excluding: excluded)
            capturing = false
            guard open else { return }
            // Kept only if it shows the window asked for (any of its app's only for a note on all of an app), its
            // note still has that very window, and its app wasn't made private meanwhile.
            let now = Dictionary(self.items.map { ($0.id, $0.seen) }, uniquingKeysWith: { first, _ in first })
            for (id, picture) in pictures {
                if let seen = taken[id], NotePicture.accepts(picture.shot, taken: seen, now: now[id]) {
                    noteThumbs[id] = NotePicture.Kept(seen: seen, image: picture.image)
                } else {
                    noteThumbs[id] = nil
                }
            }
            // A note with no new picture keeps its old one only while that's still of the window it has now.
            keepCurrent()
        }
    }

    /// What `Petal --snapshot` draws the card with.
    func preview(notes: [NotePreviewItem]?, thumbnails: [UUID: NSImage] = [:], displays: [UUID: NSImage] = [:]) {
        sample = notes
        sampleDisplays = displays
        let seen = Dictionary((notes ?? []).map { ($0.id, $0.seen) }, uniquingKeysWith: { first, _ in first })
        noteThumbs = Dictionary(uniqueKeysWithValues: thumbnails.compactMap { id, image in
            seen[id].map { (id, NotePicture.Kept(seen: $0, image: image)) }
        })
    }
}

/// What's at work, on glass under Petal's mark in the menu bar.
struct AtWorkCard: View {
    let done: () -> Void

    var body: some View {
        NotesPreview(done: done)
            .padding(12)
            .glassEffect(.regular, in: .rect(cornerRadius: Radius.card, style: .continuous))
            .padding(6)
    }
}

/// What's at work: a tile each, side by side; more than fit scroll sideways, so every note at work
/// (and every one waiting for room) keeps its Stop.
struct NotesPreview: View {
    @Environment(PetalApp.self) private var app
    let done: () -> Void
    static let tile: CGFloat = 200
    static let gap: CGFloat = 12

    var body: some View {
        let items = app.atWork.items
        let row = HStack(alignment: .top, spacing: Self.gap) {
            ForEach(items) { item in
                NoteTile(item: item, image: app.atWork.noteThumb(item), done: done)
            }
        }
        if NoteStatus.previewScrolls(items.count) {
            let fits = CGFloat(NoteStatus.tilesInView)
            ScrollView(.horizontal) { row.padding(.bottom, 10) }
                .scrollIndicators(.visible)
                .frame(width: fits * Self.tile + (fits - 1) * Self.gap)
        } else {
            row
        }
    }
}

struct NoteTile: View {
    @Environment(PetalApp.self) private var app
    let item: NotePreviewItem
    let image: NSImage?
    let done: () -> Void
    @State private var hovering = false

    var body: some View {
        let title = item.title.isEmpty ? (item.appName.isEmpty ? "Petal AI" : item.appName) : item.title
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: Radius.tile).fill(.black.opacity(0.25))
                if item.display != nil {
                    // Its own display, live; before the first picture (or without Screen Recording), a plain mark.
                    if let shown = app.atWork.displayThumb(item) {
                        Image(nsImage: shown).resizable().scaledToFit().padding(3)
                    } else {
                        Image(systemName: "display").font(.system(size: TextSize.large, weight: .light)).foregroundStyle(.white.opacity(0.7))
                    }
                } else if let image, item.pictured {
                    Image(nsImage: image).resizable().scaledToFit().padding(3)
                } else if item.attached {
                    VStack(spacing: 6) {
                        AppIconView(id: item.app, size: 36)
                        if item.hidden { Text("Private app").font(.system(size: TextSize.small)).foregroundStyle(.secondary) }
                    }
                } else {
                    ProviderMark(provider: app.chatProvider).foregroundStyle(.white.opacity(0.7)).frame(width: 30, height: 30)
                }
            }
            .frame(width: 200, height: 124)
            .overlay(RoundedRectangle(cornerRadius: Radius.tile).strokeBorder(hovering ? Color(nsColor: app.accent) : .white.opacity(0.12),
                                                                    lineWidth: hovering ? 2 : 1))
            .overlay(alignment: .topTrailing) {
                if item.working {
                    RoundButton(symbol: "stop.fill", size: 22) { app.claude.stopFromPreview(item.id) }
                        .accessibilityLabel("Stop “\(title)”").padding(6).help("Stop")
                }
            }
            .overlay(alignment: .bottomLeading) {
                if item.display != nil {
                    ShowMeButton { done(); app.claude.showFromPreview(item.id) }
                        .accessibilityLabel("Show me “\(title)”").padding(6)
                }
            }
            HStack(spacing: 6) {
                if item.attached { AppIconView(id: item.app, size: 14) }
                Text(title)
                    .font(.system(size: TextSize.callout, weight: .medium)).lineLimit(1).truncationMode(.tail)
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                if item.needsYou { Circle().fill(Color(nsColor: app.accent)).frame(width: 6, height: 6) }
                Text(item.line).font(.system(size: TextSize.small)).foregroundStyle(item.needsYou ? .primary : .secondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: 200, alignment: .leading)
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .onTapGesture { done(); app.claude.openFromPreview(item.id) }
    }
}

/// "Show me", on a run that works on a hidden display of its own: its window comes to the person's screen.
struct ShowMeButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text("Show me").font(.system(size: TextSize.small, weight: .medium))
                .padding(.horizontal, 9).frame(height: 22)
                .glassEffect(hovering ? .clear.tint(Color(nsColor: PetalApp.shared.accent)).interactive() : .clear.interactive(), in: .capsule)
                .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Bring its window to your screen")
    }
}

/// On an open note, while it waits for the person or works in the background: one quiet line saying so.
struct NoteActivityLine: View {
    @Environment(PetalApp.self) private var app
    let note: StickyNote

    var body: some View {
        let agent = note.agent
        HStack(spacing: 6) {
            if let needs = agent.needs {
                Text("Waiting for you: " + needs).font(.system(size: TextSize.small)).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            } else {
                Text("In the background: " + NoteStatus.step(agent.activity.text)).font(.system(size: TextSize.small)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
        }
    }

    /// Shown while the note waits for the person, or works in its window in the background.
    static func shows(_ agent: Agent) -> Bool { agent.needs != nil || (agent.running && agent.quietly) }
}
