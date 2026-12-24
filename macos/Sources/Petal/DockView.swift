import AppKit
import SwiftUI

/// The dock's glass, and Petal's own buttons ahead of Finder for who has them. The icons themselves are Core Animation
/// layers in the view over this one (DockStrip.swift). Everything is where the layout puts it (DockLayout).
struct DockView: View {
    @Environment(PetalApp.self) private var app
    @Environment(\.snapshotting) private var snapshotting
    let dock: ScreenDock

    static let padSlot = "notepad"

    var body: some View {
        let layout = dock.layout
        let metrics = layout.metrics
        ZStack(alignment: .topLeading) {
            DockGlass(dock: dock, glass: glass, radius: Self.radius(app.config, metrics))
                .background { if !snapshotting { RightClickCatcher { Menus.settings(for: dock) } } }
                .frame(width: layout.glass.width, height: layout.glass.height)
                .position(x: layout.glass.midX, y: layout.glass.midY)
            ForEach(dock.own, id: \.self) { id in
                if let rect = layout.slots[id] {
                    button(id, size: metrics.tile * 0.86)
                        .environment(\.slotReach, reach(layout, first: id == dock.own.first))
                        .frame(width: rect.width, height: rect.height)
                        .modifier(Magnified(dock: dock, id: id))
                        .position(x: rect.midX, y: rect.midY)
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                }
            }
            if let line = layout.slots[DockLayout.ownDivider], app.config.bool("separators") {
                Rectangle().fill(.primary.opacity(0.22))
                    .frame(width: layout.vertical ? metrics.thickness * 0.71 : 1, height: layout.vertical ? 1 : metrics.thickness * 0.71)
                    .modifier(Magnified(dock: dock, id: DockLayout.ownDivider))
                    .position(x: line.midX, y: line.midY)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(dock.moves ? .easeOut(duration: ScreenDock.glassAnimation) : nil, value: layout)
    }

    @ViewBuilder private func button(_ id: String, size: CGFloat) -> some View {
        switch id {
        case "claude": ClaudeButton(dock: dock, size: size)
        case Self.padSlot: NotePadButton(dock: dock, size: size)
        case "add": AddSlot(dock: dock, size: size)
        default: if let playing = app.signals.nowPlaying { NowPlayingSlot(dock: dock, playing: playing, icon: size) }
        }
    }

    /// How far past its slot a button's mouse reaches: out to the screen's edge, and the first one's to the dock's end, so
    /// no click by the dock's edge lands on the desktop.
    private func reach(_ layout: DockLayout, first: Bool) -> EdgeInsets {
        let end = first ? layout.metrics.side : 0
        return switch layout.position {
        case "left": EdgeInsets(top: end, leading: layout.gap, bottom: 0, trailing: 0)
        case "right": EdgeInsets(top: end, leading: 0, bottom: 0, trailing: layout.gap)
        default: EdgeInsets(top: 0, leading: end, bottom: layout.gap, trailing: 0)
        }
    }

    private var glass: Glass {
        guard let tint = NSColor(hex: app.config.string("dockColor")) else { return .regular }
        return .regular.tint(Color(nsColor: tint).opacity(max(0.15, app.config.number("dockOpacity"))))
    }

    static func radius(_ config: Config, _ metrics: DockMetrics) -> CGFloat {
        let setting = config.number("dockRadius")
        return setting >= 0 ? min(setting, metrics.thickness / 2) : metrics.radius
    }
}

/// The whole dock where it isn't one to use: the settings' picture of it, and `Petal --snapshot`'s.
struct DockPicture: View {
    @Environment(\.snapshotting) private var snapshotting
    let dock: ScreenDock

    var body: some View {
        ZStack {
            DockView(dock: dock).environment(\.snapshotting, true)   // (its buttons without their mouse)
            if snapshotting {
                // (A snapshot can't draw an AppKit view: its layers are drawn into a picture.)
                if let image = AppStripView.picture(of: dock) { Image(nsImage: image).resizable() }
            } else {
                StripView(dock: dock).allowsHitTesting(false)
            }
        }
        .frame(width: dock.layout.panel.width, height: dock.layout.panel.height)
    }

    private struct StripView: NSViewRepresentable {
        let dock: ScreenDock
        func makeNSView(context: Context) -> AppStripView {
            let view = AppStripView(dock: dock, live: false)
            dock.strip = view
            return view
        }
        func updateNSView(_ view: AppStripView, context: Context) {}
    }
}

extension ScreenDock {
    /// Fills a dock that's only a picture (the settings', a snapshot's, a check's): its apps (Finder comes first by
    /// itself), those running past them, what's by the Trash, and the length of the edge it's on.
    func picture(_ items: [DockItem], extras: [DockItem] = [], kept: [(path: String, file: Bool)] = [], minimized: [AppWindow] = [],
                 own: [String] = [], position: String? = nil, length: CGFloat) {
        let config = PetalApp.shared.config
        place = Place(position: position ?? config.position, length: length)
        let finder = DockItem(id: DockController.finder, pinned: true, running: true, windows: 0, here: true, active: false)
        let slots = DockController.slots(apps: [finder] + items.filter { $0.id != finder.id }, extras: extras, line: config.bool("recentApps"),
                                         kept: kept, minimized: minimized, trash: config.bool("trash"))
        if self.own != own { self.own = own }
        if self.slots != slots { self.slots = slots }
        relayout()
    }

    /// Apps for a picture: every third one open, the first in front.
    static func made(_ ids: [String], every: Int = 3) -> [DockItem] {
        ids.enumerated().map { index, id in
            DockItem(id: id, pinned: true, running: index % every == 0, windows: index % every == 0 ? (index == 0 ? 2 : 1) : 0, here: true, active: index == 0)
        }
    }
}

extension EnvironmentValues {
    /// How far past its slot a button's mouse reaches (`DockView.reach`).
    @Entry var slotReach = EdgeInsets()
}

extension View {
    /// A control's own surface on the dock's glass (the AI button, the note pad, "+"): clear Liquid Glass, so the layers
    /// read as glass on glass, not shapes stacked on it. Pressed, it shrinks a little and what's on it darkens; the glass
    /// itself stays clear (darkened, it turns into a dark disc).
    func clearGlass<S: Shape>(in shape: S, pressed: Bool = false) -> some View {
        brightness(pressed ? -0.22 : 0)
            .glassEffect(.clear.interactive(), in: shape)
            .scaleEffect(pressed ? 0.92 : 1)
            .animation(.easeOut(duration: pressed ? 0.06 : 0.14), value: pressed)
    }

    /// A button's mouse, over its whole slot (`DockView.reach`).
    func slotMouse(_ mouse: SlotMouse) -> some View { modifier(SlotMouseArea(mouse: mouse)) }
}

private struct SlotMouseArea: ViewModifier {
    @Environment(\.snapshotting) private var snapshotting
    @Environment(\.slotReach) private var reach
    let mouse: SlotMouse

    func body(content: Content) -> some View {
        if snapshotting { content } else {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(mouse.padding(EdgeInsets(top: -reach.top, leading: -reach.leading, bottom: -reach.bottom, trailing: -reach.trailing)))
        }
    }
}

/// Where a mark of a slot's own (a dot, the equalizer) sits: on the side of the screen's edge, as the apps' dots do,
/// `distance` past the slot's middle toward that edge from its edge-side alignment.
@MainActor
enum DockEdge {
    static var alignment: Alignment {
        switch PetalApp.shared.config.position { case "left": .leading; case "right": .trailing; default: .bottom }
    }

    static func offset(_ distance: CGFloat) -> CGSize {
        switch PetalApp.shared.config.position {
        case "left": CGSize(width: -distance, height: 0)
        case "right": CGSize(width: distance, height: 0)
        default: CGSize(width: 0, height: distance)
        }
    }

    /// Turned so what stands up from the bottom edge stands out from a side edge.
    static var turn: Angle {
        switch PetalApp.shared.config.position { case "left": .degrees(90); case "right": .degrees(-90); default: .zero }
    }
}

// MARK: - Claude button

struct ClaudeButton: View {
    @Environment(PetalApp.self) private var app
    let dock: ScreenDock
    let size: CGFloat
    @State private var hovering = false
    @State private var pressed = false
    /// A file is over it: it leans in, wide awake, with rings rippling out to say "give it here".
    @State private var fileOver = false
    /// Counts drops: each one plays the "gulp" (a squash and the file's icon falling in).
    @State private var swallowed = 0
    @State private var dropped: NSImage?

    var body: some View {
        ZStack {
            if fileOver { DropRipples(size: size, color: Color(nsColor: app.accent)) }
            ProviderMark(provider: app.chatProvider).foregroundStyle(.primary.opacity(0.9))
                .frame(width: size * 0.56, height: size * 0.56)
                .scaleEffect(fileOver ? 1.22 : hovering ? 1.08 : 1)
                .rotationEffect(.degrees(fileOver ? -10 : 0))
                .phaseAnimator(app.claude.looseWorking ? [1.0, 0.4] : [1.0]) { mark, phase in mark.opacity(phase) } animation: { _ in .easeInOut(duration: 0.8) }
            if app.config.bool("claudeUsage") { UsageRing(usage: app.usage, size: size) }
            if let dropped {
                Image(nsImage: dropped).resizable().frame(width: size * 0.5, height: size * 0.5)
                    .keyframeAnimator(initialValue: DropFall(), trigger: swallowed) { content, value in
                        content.offset(y: value.y).scaleEffect(value.scale).opacity(value.opacity)
                    } keyframes: { _ in
                        KeyframeTrack(\.y) { LinearKeyframe(-size * 0.9, duration: 0); CubicKeyframe(0, duration: 0.28) }
                        KeyframeTrack(\.scale) { LinearKeyframe(1, duration: 0); CubicKeyframe(0.2, duration: 0.3) }
                        KeyframeTrack(\.opacity) { LinearKeyframe(1, duration: 0.2); LinearKeyframe(0, duration: 0.1) }
                    }
            }
        }
        .frame(width: size, height: size)
        .scaleEffect(fileOver ? 1.12 : 1)
        .keyframeAnimator(initialValue: 1.0, trigger: swallowed) { content, scale in
            content.scaleEffect(x: scale, y: 2 - scale)
        } keyframes: { _ in
            KeyframeTrack { CubicKeyframe(1, duration: 0.22); SpringKeyframe(0.86, duration: 0.1); SpringKeyframe(1.0, duration: 0.35, spring: .bouncy) }
        }
        .clearGlass(in: .circle, pressed: pressed)
        // A sticky note waits for the person (its window in front, its tab showing, an answer): hovering shows which.
        .overlay(alignment: .topTrailing) {
            if app.claude.needsYou { Badge(text: "!", icon: size * 0.8).offset(x: size * 0.08, y: -size * 0.08) }
        }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.spring(response: 0.32, dampingFraction: 0.6), value: fileOver)
        .accessibilityElement()
        .accessibilityLabel("Petal AI")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { app.claude.toggle() }
        // A second click closes what the first opened.
        .slotMouse(SlotMouse(left: { app.claude.toggle() }, right: { Menus.settings(for: dock) },
                           hover: { on in
                               hovering = on
                               // The notes at work, as an app's windows show; with none, the usage tooltip.
                               if app.previews.hoverNotes(on, in: dock) { app.tooltips.hide() }
                               else { app.tooltips.show(on ? app.usageTooltip : nil, over: "claude", in: dock) }
                           },
                           // Dragged out onto a spot: a blank Petal Note there (on the window under it, or the Desktop),
                           // as from the note pad.
                           drag: app.config.bool("notes") ? { _, ended in app.paper.dragPaper(ended: ended) } : nil,
                           // A file dropped on it goes to the AI: "summarize it", "what's in it?".
                           files: { urls in
                               dropped = urls.first.map { NSWorkspace.shared.icon(forFile: $0.path) }
                               swallowed += 1
                               DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { app.claude.open(asking: nil, attaching: urls) }
                           },
                           fileOver: { over in fileOver = over },
                           dropOperation: .generic,
                           press: { pressed = $0 }))
    }
}

/// Where a dropped file's icon is as it falls into the AI button.
struct DropFall {
    var y: CGFloat = 0
    var scale: CGFloat = 1
    var opacity: Double = 0
}

/// Rings rippling out from the AI button while a file is over it.
struct DropRipples: View {
    let size: CGFloat
    let color: Color

    var body: some View {
        TimelineView(.animation) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            ZStack {
                ForEach(0..<2) { i in
                    let phase = (t / 1.1 + Double(i) / 2).truncatingRemainder(dividingBy: 1)
                    Circle().strokeBorder(color.opacity(0.7 * (1 - phase)), lineWidth: 2)
                        .frame(width: size * (0.9 + 0.7 * phase), height: size * (0.9 + 0.7 * phase))
                }
            }
        }
        .allowsHitTesting(false)
    }
}

/// Claude's mark, from Petal's own assets.
struct ClaudeMark: View {
    static let image: NSImage? = Bundle.main.url(forResource: "claude", withExtension: "svg").flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        if let image = Self.image {
            Image(nsImage: image).resizable().scaledToFit()
        } else {
            Image(systemName: "bubble.left.fill").resizable().scaledToFit().foregroundStyle(Color(red: 0.85, green: 0.47, blue: 0.34))
        }
    }
}

/// How much of the fullest Claude limit is used: the accent, then amber, then red as it fills.
struct UsageRing: View {
    let usage: Usage
    let size: CGFloat
    var line: CGFloat = 2.5

    static func color(_ used: Double) -> Color {
        used >= 0.9 ? Color(red: 1, green: 0.30, blue: 0.43) : used >= 0.7 ? Color(red: 1, green: 0.70, blue: 0.28)
            : Color(nsColor: PetalApp.shared.accent)
    }

    var body: some View {
        let used = usage.worst?.percent
        ZStack {
            if let used {
                Circle().trim(from: 0, to: max(0.02, used))
                    .stroke(Self.color(used), style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
        .frame(width: size, height: size)
    }
}

/// An app's icon, or a website shortcut's (the site's icon, with a globe badge).
struct DockIcon: View {
    let id: String
    let size: CGFloat

    var body: some View {
        if Sites.isWeb(id) {
            SiteIcon(id: id, size: size)
        } else {
            Image(nsImage: Apps.icon(id)).resizable().interpolation(.high).frame(width: size, height: size)
        }
    }
}

/// A mark on the AI button: something waits for the person. As an app's own badge looks (Tile.badge).
struct Badge: View {
    let text: String
    let icon: CGFloat

    var body: some View {
        let height = icon * 0.42
        Text(text)
            .font(.system(size: height * 0.7, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 4)
            .frame(minWidth: height, minHeight: height)
            .background(Color(nsColor: Tile.badgeColor), in: .capsule)
            .fixedSize()
    }
}

/// An app's own color, sampled from its icon: the saturated pixels count most, kept light enough to glow.
@MainActor
enum AppColor {
    private static var cache: [String: NSColor] = [:]

    static func of(_ id: String) -> NSColor {
        if let color = cache[id] { return color }
        let color = sample(Apps.icon(id)) ?? PetalApp.shared.accent
        cache[id] = color
        return color
    }

    private static func sample(_ image: NSImage) -> NSColor? {
        let side = 16
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        var r = 0.0, g = 0.0, b = 0.0, weight = 0.0, pr = 0.0, pg = 0.0, pb = 0.0, plain = 0.0
        for x in 0..<side {
            for y in 0..<side {
                guard let c = rep.colorAt(x: x, y: y), c.alphaComponent >= 0.5 else { continue }
                let maxC = max(c.redComponent, c.greenComponent, c.blueComponent)
                let minC = min(c.redComponent, c.greenComponent, c.blueComponent)
                let saturation = maxC == 0 ? 0 : (maxC - minC) / maxC
                let w = saturation * saturation * c.alphaComponent
                r += c.redComponent * w; g += c.greenComponent * w; b += c.blueComponent * w; weight += w
                pr += c.redComponent; pg += c.greenComponent; pb += c.blueComponent; plain += 1
            }
        }
        let base: NSColor
        if weight >= 3 { base = NSColor(red: r / weight, green: g / weight, blue: b / weight, alpha: 1) }
        else if plain > 0 { base = NSColor(red: pr / plain, green: pg / plain, blue: pb / plain, alpha: 1) }
        else { return nil }
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0
        (base.usingColorSpace(.sRGB) ?? base).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: nil)
        let gray = saturation < 0.08
        return NSColor(hue: gray ? 0.92 : hue, saturation: gray ? 0.6 : max(0.55, saturation),
                       brightness: min(0.98, max(0.82, brightness)), alpha: 1)
    }
}

/// "+", for who has it on (`addButton`): finds an app, a folder or a website and adds it. A plus on a clear glass tile.
struct AddSlot: View {
    @Environment(PetalApp.self) private var app
    let dock: ScreenDock
    let size: CGFloat
    @State private var hovering = false
    @State private var pressed = false

    var body: some View {
        let side = size * 0.92
        Image(systemName: "plus").font(.system(size: size * 0.4, weight: .semibold)).foregroundStyle(.primary.opacity(0.9))
            .scaleEffect(hovering ? 1.08 : 1)
            .frame(width: side, height: side)
            .clearGlass(in: .rect(cornerRadius: side * 0.28), pressed: pressed)
            .animation(.easeOut(duration: 0.12), value: hovering)
            .accessibilityElement()
            .accessibilityLabel(local("Add to Dock"))
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { app.search.open(in: dock) }
            .slotMouse(SlotMouse(left: { if app.search.isOpen { app.search.close() } else { app.popups.closeAll(); app.search.open(in: dock) } },
                                 right: { Menus.settings(for: dock) },
                                 hover: { on in
                                     hovering = on
                                     app.tooltips.show(on ? local("Add to Dock") : nil, over: "add", in: dock)
                                 },
                                 files: { urls in DockDrops.add(DockDrops.items(urls)) },
                                 takes: { urls in !DockDrops.items(urls).isEmpty },
                                 press: { pressed = $0 }))
    }
}

struct NowPlayingSlot: View {
    @Environment(PetalApp.self) private var app
    let dock: ScreenDock
    let playing: NowPlaying
    let icon: CGFloat
    @State private var hovering = false

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: icon * 0.24).fill(.primary.opacity(0.08))
            if let artwork = app.signals.artwork {
                Image(nsImage: artwork).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note").font(.system(size: icon * 0.5)).foregroundStyle(.primary.opacity(0.7))
            }
            if hovering || !playing.playing {
                Color.black.opacity(0.38)
                Image(systemName: playing.playing ? "pause.fill" : "play.fill").font(.system(size: icon * 0.36)).foregroundStyle(.white)
            }
        }
        .frame(width: icon, height: icon)
        .clipShape(.rect(cornerRadius: icon * 0.24))
        .overlay(alignment: DockEdge.alignment) {
            // Its bars stand up from the screen's edge: under the icon, or beside it on a side dock.
            if playing.playing {
                let bars = max(4, icon * 0.16)   // Equalizer's height; it's 10 points wide
                Equalizer(icon: icon).rotationEffect(DockEdge.turn)
                    .offset(DockEdge.offset(dock.vertical ? icon * 0.22 + 5 - bars / 2 : icon * 0.22))
            }
        }
        .accessibilityElement()
        .accessibilityLabel(playing.title)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { app.signals.control("playpause") }
        .slotMouse(SlotMouse(left: { app.signals.control("playpause") },
                           right: { Menus.media(playing) },
                           middle: { app.signals.control("next track") },
                           hover: { on in
                               hovering = on
                               // The song and its controls, in a pop-over that stays while the pointer moves into it.
                               app.previews.hoverMedia(on, in: dock)
                           }))
    }
}

/// The mouse of one of Petal's own buttons: clicks, hover, dragging off it, and files dropped on it. AppKit
/// does this directly, since the dock never becomes the key window.
struct SlotMouse: NSViewRepresentable {
    var left: () -> Void = {}
    var right: () -> Void = {}
    var middle: () -> Void = {}
    var hover: (Bool) -> Void = { _ in }
    var drag: ((CGFloat, Bool) -> Void)? = nil
    /// Files or web addresses dropped on it.
    var files: (([URL]) -> Void)? = nil
    /// Whether it takes what's dragged over it (nil: anything `files` would get).
    var takes: (([URL]) -> Bool)? = nil
    var fileOver: (Bool) -> Void = { _ in }
    /// A note dropped on it (Petal Notes): its id.
    var note: ((String) -> Void)? = nil
    /// What a drag over it shows: a copy ("+") into an app, or nothing extra where the slot has its own animation.
    var dropOperation: NSDragOperation = .copy
    /// The button went down (true) or up, or a drag took over (false): for feedback the moment it's pressed. What a
    /// click does still happens on the way up, so a press can turn into a drag.
    var press: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> MouseView { MouseView() }
    func updateNSView(_ view: MouseView, context: Context) { view.handlers = self }

    final class MouseView: NSView {
        var handlers: SlotMouse? {
            didSet {
                let wanted: [NSPasteboard.PasteboardType] = (handlers?.files != nil ? DockDrops.types : []) + (handlers?.note != nil ? [.petalNote] : [])
                if wanted != registered {
                    unregisterDraggedTypes()
                    if !wanted.isEmpty { registerForDraggedTypes(wanted) }
                    registered = wanted
                }
            }
        }
        private var registered: [NSPasteboard.PasteboardType] = []
        private var down: NSPoint?
        private var dragging = false
        private var area: NSTrackingArea?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let area { removeTrackingArea(area) }
            let new = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
            addTrackingArea(new)
            area = new
        }

        private var inside = false
        private var leftObserver: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let leftObserver { NotificationCenter.default.removeObserver(leftObserver) }
            leftObserver = nil
            guard let window else { return }
            // The dock stops taking the mouse as the pointer leaves it, sometimes before macOS says the pointer left
            // this slot: a slot would stay hovered (and keep its highlight). The dock says so instead.
            leftObserver = NotificationCenter.default.addObserver(forName: DockPanel.mouseLeft, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.inside else { return }
                    self.inside = false
                    self.handlers?.hover(false)
                }
            }
        }

        override func mouseEntered(with event: NSEvent) {
            (window as? DockPanel)?.dock.magnifier.wake()
            // Only where the dock takes the click: a tooltip never shows where a click would go to the desktop.
            if let panel = window as? DockPanel, !panel.takesMouse(at: NSEvent.mouseLocation) { return }
            inside = true
            handlers?.hover(true)
        }
        override func mouseExited(with event: NSEvent) {
            inside = false
            handlers?.hover(false)
        }

        override func mouseDown(with event: NSEvent) {
            // Control-click is a right click, as anywhere on the Mac.
            guard !event.modifierFlags.contains(.control) else { handlers?.right(); return }
            down = NSEvent.mouseLocation
            dragging = false
            handlers?.press(true)
        }

        override func mouseDragged(with event: NSEvent) {
            guard let down, let drag = handlers?.drag else { return }
            let point = NSEvent.mouseLocation
            let vertical = PetalApp.shared.config.position != "bottom"
            let delta = vertical ? down.y - point.y : point.x - down.x
            if !dragging && (abs(point.x - down.x) > 4 || abs(point.y - down.y) > 4) {
                dragging = true
                handlers?.press(false)
            }
            if dragging { drag(delta, false) }
        }

        override func mouseUp(with event: NSEvent) {
            if !dragging { handlers?.press(false) }
            guard down != nil else { return }
            if dragging { handlers?.drag?(0, true) } else {
                // Any click on the dock (an app, a website, Finder, the AI button, "+"): an earlier click
                // still bringing a window forward stands down, so it can't come up over what this one opens.
                Windows.focusing.cancel()
                handlers?.left()
            }
            down = nil
            dragging = false
        }

        override func rightMouseDown(with event: NSEvent) { handlers?.right() }

        override func otherMouseDown(with event: NSEvent) {
            if event.buttonNumber == 2 { handlers?.middle() }
        }

        override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
            PetalApp.shared.docks.revealAll()
            let note = handlers?.note != nil && sender.draggingPasteboard.types?.contains(.petalNote) == true
            if !note, let takes = handlers?.takes, !takes(Self.urls(sender)) { return [] }
            handlers?.fileOver(true)
            return handlers?.dropOperation ?? .copy
        }

        private static func urls(_ sender: NSDraggingInfo) -> [URL] { DockDrops.urls(sender) }

        override func draggingExited(_ sender: NSDraggingInfo?) { handlers?.fileOver(false) }

        override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
            handlers?.fileOver(false)
            if let id = sender.draggingPasteboard.data(forType: .petalNote).map({ String(decoding: $0, as: UTF8.self) }), let note = handlers?.note {
                note(id)
                return true
            }
            let urls = Self.urls(sender)
            guard !urls.isEmpty, let files = handlers?.files, handlers?.takes?(urls) ?? true else { return false }
            files(urls)
            return true
        }
    }
}

/// Right-clicking the dock's empty glass.
struct RightClickCatcher: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> CatcherView { CatcherView() }
    func updateNSView(_ view: CatcherView, context: Context) { view.action = action }

    final class CatcherView: NSView {
        var action: (() -> Void)?
        override func rightMouseDown(with event: NSEvent) { action?() }
        override func mouseDown(with event: NSEvent) { if event.modifierFlags.contains(.control) { action?() } }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}
