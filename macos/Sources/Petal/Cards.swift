import AppKit
import Observation
import SwiftUI

// What Petal shows over the other windows for a moment: Petal AI's question, what's at work, and a line it says. All
// of it hangs from Petal's mark in the menu bar (`Perch`).

/// Where Petal's cards hang: under its mark in the menu bar, on the screen the person is on; with no mark there (it's
/// switched off, or the menu bar hides), the top right corner of that screen.
@MainActor
enum Perch {
    /// The spot a card hangs from, in AppKit's coordinates, and its screen. The card's top edge goes under it.
    static var spot: (rect: CGRect, screen: NSScreen) {
        let screen = Screens.main ?? Screens.all[0], area = screen.visibleFrame
        if let mark = PetalApp.shared.menuBar.frame, mark.midX >= screen.frame.minX, mark.midX <= screen.frame.maxX,
           mark.midY >= screen.frame.minY, mark.midY <= screen.frame.maxY {
            return (CGRect(x: mark.minX, y: min(mark.minY, area.maxY), width: mark.width, height: 0), screen)
        }
        return (CGRect(x: area.maxX - 1, y: area.maxY, width: 0, height: 0), screen)
    }

    /// Where something `size` big goes: centered under the spot, whole on its screen.
    static func place(_ size: CGSize, under spot: CGRect, in area: CGRect, gap: CGFloat = 6) -> CGPoint {
        CGPoint(x: min(max(spot.midX - size.width / 2, area.minX + gap), area.maxX - gap - size.width),
                y: max(spot.minY - gap - size.height, area.minY + gap))
    }
}

/// A borderless glass panel over the other windows: Petal AI's question, what's at work, Petal's own pointer's words.
@MainActor
final class GlassPanel: NSPanel {
    private let hosting = NSHostingView(rootView: AnyView(EmptyView()))
    var interactive = true

    init(level: NSWindow.Level = .statusBar) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        contentView = hosting
        isFloatingPanel = true
        self.level = level
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        canHide = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    }

    /// Takes typing (a card asking for a secret), without bringing Petal forward.
    var takesKeys = false
    override var canBecomeKey: Bool { takesKeys }

    /// The Edit menu's keys (⌘C, ⌘V, ⌘X, ⌘A, ⌘Z…) in vault cards that take typing.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        EditMenu.keyEquivalent(event, window: self, viewsHandled: super.performKeyEquivalent(with: event))
    }

    /// Under Petal's mark in the menu bar.
    func show<Content: View>(_ content: Content) {
        hosting.rootView = AnyView(content.environment(PetalApp.shared))
        hang()
    }

    /// Under a card that hangs there already, so it never covers it.
    func show<Content: View>(_ content: Content, below card: NSRect) {
        hosting.rootView = AnyView(content.environment(PetalApp.shared))
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        place(NSRect(origin: Perch.place(size, under: card, in: Perch.spot.screen.visibleFrame, gap: 0), size: size))
    }

    /// Fits what it shows now, under the mark again.
    func hang() {
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize, spot = Perch.spot
        place(NSRect(origin: Perch.place(size, under: spot.rect, in: spot.screen.visibleFrame), size: size))
    }

    /// Just above `anchor` (a selection), kept on `screen`.
    func show<Content: View>(_ content: Content, over anchor: CGRect, on screen: NSScreen) {
        hosting.rootView = AnyView(content.environment(PetalApp.shared))
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize, area = screen.visibleFrame.insetBy(dx: 4, dy: 4)
        let origin = CGPoint(x: min(max(anchor.midX - size.width / 2, area.minX), area.maxX - size.width),
                             y: min(anchor.maxY + 4, area.maxY - size.height))
        place(NSRect(origin: origin, size: size))
    }

    /// By a point on the screen (Petal AI's own pointer): below and to the right of it, kept on the screen.
    func show<Content: View>(_ content: Content, near point: CGPoint, on screen: NSScreen) {
        hosting.rootView = AnyView(content.environment(PetalApp.shared))
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.fittingSize
        let area = screen.visibleFrame.insetBy(dx: 4, dy: 4)
        var origin = CGPoint(x: point.x + 12, y: point.y - 24 - size.height)
        if origin.y < area.minY { origin.y = point.y + 8 }
        origin.x = min(max(origin.x, area.minX), area.maxX - size.width)
        origin.y = min(max(origin.y, area.minY), area.maxY - size.height)
        place(NSRect(origin: origin, size: size))
    }

    private func place(_ frame: NSRect) {
        setFrame(frame.integral, display: true)
        ignoresMouseEvents = !interactive
        if alphaValue != 1 { Self.opaque(self) }
        orderFrontRegardless()
    }

    /// Fully visible again, also stopping a fade that's under way (setting alphaValue alone wouldn't).
    static func opaque(_ panel: NSWindow) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            panel.animator().alphaValue = 1
        }
    }

    /// Gone from sight, letting the mouse through, and showing nothing (so nothing in it keeps drawing), but still
    /// on the screen: taking a window with macOS's glass off the screen waits on the window server for up to half
    /// a second, which held Petal up every time a card or a message went away.
    /// One that took typing (a secret) gives it back to the app in front, so keys don't go on to a card no one can
    /// see.
    func hide() {
        guard alphaValue != 0 || !ignoresMouseEvents else { return }
        alphaValue = 0
        ignoresMouseEvents = true
        hosting.rootView = AnyView(EmptyView())
        releaseKeys()
    }

    /// Gives typing back to the app in front, if this has it, and clears the window's field editor so nothing typed
    /// for one card ever lingers in the next.
    func releaseKeys() {
        endEditing(for: nil)
        makeFirstResponder(nil)
        takesKeys = false
        guard isKeyWindow else { return }
        resignKey()
        if let front = NSWorkspace.shared.frontmostApplication, front != NSRunningApplication.current {
            front.activate(from: NSRunningApplication.current, options: [])
        }
    }

    /// Showing, not just on the screen (see `hide`).
    var shown: Bool { isVisible && alphaValue > 0 }
}

/// A line Petal says for a moment under its mark ("On Safari's tab"): where a note went, what couldn't be done.
@MainActor
final class Saying {
    private let panel: GlassPanel = {
        let panel = GlassPanel()
        panel.interactive = false
        return panel
    }()
    private var said = 0

    func say(_ text: String, for seconds: Double = 3.5) {
        guard !Headless.on, !text.isEmpty else { return }
        said += 1
        let turn = said
        if let card = PetalApp.shared.popups.frame { panel.show(SayingView(text: text), below: card) } else { panel.show(SayingView(text: text)) }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            MainActor.assumeIsolated { if let self, self.said == turn { self.hide() } }
        }
    }

    func hide() { panel.hide() }
}

struct SayingView: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: TextSize.callout, weight: .medium)).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .frame(maxWidth: 360)
            .fixedSize(horizontal: true, vertical: false)
            .glassEffect(.regular, in: .rect(cornerRadius: Radius.card))
            .padding(6)
    }
}

/// Petal AI's question, and what's at work, under the menu bar: one at a time, the question first.
@MainActor @Observable
final class Popups {
    @ObservationIgnored private let cardPanel = GlassPanel()
    @ObservationIgnored private let workPanel = GlassPanel()
    /// Petal AI's question is up (AskCard), for the person to answer there.
    private(set) var asking = false
    /// What's at work is open (AtWorkCard).
    private(set) var working = false
    @ObservationIgnored private var monitors: [Any?] = []
    /// Where the card that's up is.
    var frame: NSRect? { asking ? cardPanel.frame : working ? workPanel.frame : nil }

    init() {
        // A click anywhere else closes what's at work.
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.working, !self.workPanel.frame.contains(NSEvent.mouseLocation) else { return }
                self.closeWork()
            }
        })
        // In Petal's own windows too, which the ones for other apps never hear.
        monitors.append(NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.working else { return }
                if event.type == .keyDown ? event.keyCode == 53 : event.window !== self.workPanel { self.closeWork() }
            }
            return event
        })
        // Escape answers a non-form question Don't, and closes what's at work (it never takes the keyboard from the app
        // in front). A vault form card stays open until the person clicks Cancel or × so clicking or pressing Escape in
        // another app (e.g. a password manager) never dismisses it by accident.
        monitors.append(NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard event.keyCode == 53, let self else { return }
                if PetalApp.shared.assist.pending?.form == nil { self.closeAsk() }
                self.closeWork()
            }
        })
    }

    /// Petal AI's question (`Assist.pending`), when the chat or the note asking isn't showing it.
    func showAsk() {
        asking = true
        closeWork()
        PetalApp.shared.saying.hide()
        cardPanel.show(AskCard())
        // A question asking for a secret takes the keyboard for it.
        if PetalApp.shared.assist.pending?.takesKeys == true {
            cardPanel.takesKeys = true
            cardPanel.makeKey()
        } else {
            cardPanel.releaseKeys()
        }
    }

    /// The question goes; one that had no answer yet is answered Don't.
    func closeAsk() {
        guard asking else { return }
        asking = false
        PetalApp.shared.assist.cardClosed()
        cardPanel.hide()   // made opaque again as the next one shows
    }

    /// The question shows in its own chat now: the card goes, and the question waits there.
    func handOver() {
        guard asking else { return }
        asking = false
        cardPanel.hide()
    }

    /// What Petal AI is doing now: a picture of each, with Stop and Show me.
    func showWork() {
        guard !asking, !PetalApp.shared.atWork.items.isEmpty else { return }
        working = true
        PetalApp.shared.atWork.start()
        workPanel.show(AtWorkCard { [weak self] in self?.closeWork() })
    }

    /// Fits it to what it shows now.
    func refitWork() { if working { workPanel.hang() } }

    func closeWork() {
        guard working else { return }
        working = false
        workPanel.hide()
        PetalApp.shared.atWork.stop()
    }
}

/// A small round button (×, −) on clear glass over the glass it sits on; Petal's accent tints the glass under the
/// pointer.
struct RoundButton: View {
    let symbol: String
    var size: CGFloat = 20
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: (size * 0.45).rounded(), weight: .bold))
                .frame(width: size, height: size)
                .glassEffect(hovering ? .clear.tint(Color(nsColor: PetalApp.shared.accent)).interactive() : .clear.interactive(), in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

// MARK: - Petal AI's question

/// Petal AI wants to do something that changes things: Allow once, Always (for this kind), or Don't. The chat panel
/// shows the same question in the conversation when it's open. An agent outside Petal asking for the vault gets
/// Always allow in this project, Allow once, and Don't as the default (AgentVault.swift).
struct AskCard: View {
    @Environment(PetalApp.self) private var app

    var body: some View {
        Group {
            if let request = app.assist.pending {
                // Its own view per question: nothing typed for one is ever kept for the next.
                AskRequestView(request: request).id(request.id)
            }
        }
        .padding(16)
        .frame(minWidth: 300, maxWidth: 420)
        .glassEffect(.regular, in: .rect(cornerRadius: Radius.card, style: .continuous))
        .padding(6)
    }
}

struct AskRequestView: View {
    @Environment(PetalApp.self) private var app
    let request: Assist.Request
    /// On a note: the room its words get on this screen (they scroll past it); its buttons always stay below them.
    var room: CGFloat? = nil

    /// Whose question it is: the chat's AI, or an agent outside Petal (Claude Code, Codex, or a terminal's).
    @ViewBuilder private var mark: some View {
        if let agent = request.mark { AgentMark(agent: agent) } else { ProviderMark(provider: app.chatProvider) }
    }

    var body: some View {
        if let form = request.form { VaultFormView(request: request, form: form, room: room) } else { question }
    }

    private var question: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let room { BoundedScroll(maxHeight: room) { words } } else { words }
            actions.background(GeometryReader { Color.clear.preference(key: FormActionsHeight.self, value: $0.size.height) })
        }
    }

    private var words: some View {
            HStack(alignment: .top, spacing: 10) {
                mark.frame(width: 18, height: 18)
                VStack(alignment: .leading, spacing: 3) {
                    Text(request.title).font(.system(size: TextSize.body, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                    if !request.detail.isEmpty {
                        Text(request.detail).font(.system(size: TextSize.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
    }

    /// Allow, Don't, Always, Buy: never inside the scroll.
    private var actions: some View {
            HStack(spacing: 8) {
                Spacer()
                if request.warn {
                    // Something doesn't match, or it pays: Don't is the one to press without thinking.
                    if let keep = request.keep { Button(keep) { app.assist.choose(.always, for: request.id) }.buttonStyle(.glass) }
                    Button(request.allow) { app.assist.choose(.once, for: request.id) }.buttonStyle(.glass)
                    Button(request.refuse) { app.assist.choose(.no, for: request.id) }.buttonStyle(.glassProminent).tint(Color(nsColor: app.accent))
                } else {
                    Button(request.refuse) { app.assist.choose(.no, for: request.id) }.buttonStyle(.glass)
                    if !request.every { Button("Always allow") { app.assist.choose(.always, for: request.id) }.buttonStyle(.glass) }
                    Button(request.allow) { app.assist.choose(.once, for: request.id) }.buttonStyle(.glassProminent).tint(Color(nsColor: app.accent))
                }
            }
    }
}

/// The measured height of a card's buttons (on a note: kept below its scrolling words).
struct FormActionsHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
