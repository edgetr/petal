import AppKit
import Observation
import QuartzCore
import SwiftUI

/// The dock's icons and their mouse, over the glass: from Finder to the Trash, one view with a layer tree for each
/// (DockTile.swift), the way macOS's own Dock is drawn. It covers the whole panel and lets the mouse through wherever
/// there's no icon. What clicks, presses, drags and drops do is macOS's Dock's too: a click opens or brings forward, a
/// right click, Control-click or long press opens the icon's menu, ⌘ shows it in Finder, ⌥ hides the app before it, a
/// force click shows an app's windows, the line resizes the dock.
@MainActor
final class AppStripView: NSView {
    weak var dock: ScreenDock?
    /// Clicked and dragged; false in a picture of a dock (the settings).
    private let live: Bool
    private(set) lazy var drag = DockDrag(strip: self)

    private var row: Row?
    private var look: TileLook?
    private var hovered: String?
    private var pressed: String?
    private var dirty = true
    private var fresh: [String: Int] = [:]

    var app: PetalApp { PetalApp.shared }

    init(dock: ScreenDock, live: Bool = true) {
        self.dock = dock
        self.live = live
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = false
        fresh = PetalApp.shared.signals.bounces
        guard live else { return }
        registerForDraggedTypes(DockDrops.types + [.petalNote])
        pressureConfiguration = NSPressureConfiguration(pressureBehavior: .primaryDeepClick)
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel("Dock")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Keeping current

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { observe() }
        if live { watchMouseLeaving() }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsSync()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsSync()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { needsSync() }
    }

    /// The dock is laid out anew: the icons go to their places with it.
    func laidOut() { needsSync() }

    /// Something the layers show changed: they're brought up to date in the window's next layout pass, before it
    /// draws (so the change is drawn in the same frame, and `petal bench` counts it).
    private func needsSync() {
        dirty = true
        needsLayout = true
    }

    override func layout() {
        super.layout()
        if dirty { observe() }
    }

    /// Brings the layers up to date, and does it again whenever anything they show changes.
    private func observe() {
        guard window != nil else { return }
        dirty = false
        withObservationTracking { sync() } onChange: { [weak self] in
            if Thread.isMainThread { MainActor.assumeIsolated { self?.needsSync() } }
            else { DispatchQueue.main.async { MainActor.assumeIsolated { self?.needsSync() } } }
        }
        magnify()
        guard live else { return }
        updateHover()
        lift()
        accessibility()
    }

    /// How much an icon grows under the pointer (`hoverLift`), 0 when it doesn't.
    private var liftAmount: CGFloat { app.config.bool("hoverLift") && !Magnifier.enabled ? min(0.3, max(0, app.config.number("hoverLiftAmount"))) : 0 }

    private func sync(scale: CGFloat? = nil, dark: Bool? = nil) {
        guard let dock else { return }
        let config = app.config
        let now = TileLook(metrics: dock.layout.metrics, position: dock.layout.position, scale: scale ?? window?.backingScaleFactor ?? 2,
                           dark: dark ?? (effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua), glow: config.bool("appGlow"),
                           accent: app.accent, largest: Magnifier.enabled ? 1 + Magnifier.amount : 1, lift: liftAmount)
        // (Another size while the line is dragged keeps the row: it's only laid out larger or smaller.)
        if let look, look.position != now.position || look.scale != now.scale {
            row?.container.removeFromSuperlayer()
            row = nil
        }
        let moves = look?.metrics == now.metrics && dock.moves && !DockMotion.reduced
        look = now
        let state = TileState(app: app, dock: dock, look: now, over: drag.over, ejecting: drag.ejecting)
        let made = row == nil
        let row = self.row ?? Row()
        if made {
            layer?.addSublayer(row.container)
            self.row = row
        }
        row.update(dock.slots, layout: dock.layout, bounds: bounds, state: state, live: !made && moves)
        // Something new in a folder (or a check asking): its icon hops, once for each.
        for (id, count) in app.signals.bounces where count != fresh[id] {
            fresh[id] = count
            row.tiles[id]?.hopOnce()
        }
    }

    /// A dock's icons as a picture (`Petal --snapshot`, where an AppKit view isn't drawn).
    static func picture(of dock: ScreenDock, scale: CGFloat = 2) -> NSImage? {
        let size = dock.layout.panel
        guard size.width > 0, let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let view = AppStripView(dock: dock, live: false)
        view.frame = CGRect(origin: .zero, size: size)
        view.sync(scale: scale, dark: NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        view.magnify()
        context.scaleBy(x: scale, y: scale)
        CATransaction.flush()
        view.row?.container.render(in: context)
        return context.makeImage().map { NSImage(cgImage: $0, size: size) }
    }

    // MARK: Where things are

    /// A slot in the panel's coordinates (top-left origin) as it's drawn: grown and moved aside by magnification; `now`,
    /// this very moment, along an animation too (`Petal --dock-check`).
    func drawnRect(of id: String, now: Bool = false) -> CGRect? {
        guard let row, let tile = row.tiles[id] else { return nil }
        let rect = tile.pictureFrame(in: row.container, now: now)
        return CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Magnification: each icon grows and moves by a transform.
    func magnify() {
        guard let dock, let row else { return }
        let magnifier = dock.magnifier
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for tile in row.all {
            let effect: (scale: CGFloat, shift: CGFloat) = magnifier.on ? magnifier.effect(tile.id) : (1, 0)
            tile.magnify(scale: effect.scale, shift: effect.shift)
        }
        CATransaction.commit()
    }

    /// An icon's layers, as a drag of it starts (`Petal --dock-check`).
    func lifted(_ id: String) -> Tile? { row?.tiles[id] }

    /// The things showing, in order.
    var shownOrder: [String] { row?.order ?? [] }

    // MARK: Whose the mouse is

    /// What's under a point (this view's coordinates): its slot where it's drawn now, out to the screen's edge, inward
    /// over its grown or lifted icon, and the first and last one's along to the dock's ends, as macOS's Dock has it.
    func tile(at point: NSPoint) -> Tile? {
        guard let row, let look, let dock else { return nil }
        let layout = dock.layout
        let inward = Magnifier.enabled ? look.metrics.tile * Magnifier.amount * max(0.2, dock.magnifier.state.strength) : app.config.bool("hoverLift") ? look.metrics.tile * 0.2 : 0
        let tiles = row.all.filter { $0.shown && !$0.leaving }
        for (index, tile) in tiles.enumerated() {
            var area = tile.frameNow   // where it's drawn now: along a move, the click goes to the icon under it
            switch look.position {
            case "left": area = CGRect(x: bounds.minX, y: area.minY, width: area.maxX + inward - bounds.minX, height: area.height)
            case "right": area = CGRect(x: area.minX - inward, y: area.minY, width: bounds.maxX - area.minX + inward, height: area.height)
            default: area = CGRect(x: area.minX, y: bounds.minY, width: area.width, height: area.maxY + inward - bounds.minY)
            }
            let side = layout.metrics.side
            // (The layout counts down a side dock from the top: its first slot is the highest here.)
            if index == 0, dock.own.isEmpty { area = look.vertical ? area.extended(top: side) : area.extended(left: side) }
            if index == tiles.count - 1 { area = look.vertical ? area.extended(bottom: side) : area.extended(right: side) }
            if area.contains(point) { return tile }
        }
        return nil
    }

    /// The slot a click at `point` (panel coordinates, top-left origin) goes to (`Petal --bench-dock`).
    func slot(at point: CGPoint) -> String? { tile(at: CGPoint(x: point.x, y: bounds.height - point.y))?.id }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard live, let superview else { return nil }
        return tile(at: convert(point, from: superview)) != nil ? self : nil
    }

    // MARK: Hovering

    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard live else { return }
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        if let panel = window as? DockPanel { DockCover.shared.warm(panel) }
        dock?.magnifier.wake()
        updateHover()
    }
    override func mouseMoved(with event: NSEvent) { updateHover() }
    override func mouseExited(with event: NSEvent) { setHover(nil) }

    /// The dock says when the pointer has left it, in case macOS doesn't get to: an icon would stay hovered.
    private func watchMouseLeaving() {
        if let leftObserver { NotificationCenter.default.removeObserver(leftObserver) }
        leftObserver = nil
        guard let window else { return }
        leftObserver = NotificationCenter.default.addObserver(forName: DockPanel.mouseLeft, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.setHover(nil) }
        }
    }
    private var leftObserver: Any?

    private func updateHover() {
        guard live, let window, let dock, dock.dragging == nil, dock.sizing == nil else { return }
        let point = convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil)
        // Only where the dock takes the click: a name never shows where a click would go to the desktop.
        let inside = (window as? DockPanel)?.takesMouse(at: NSEvent.mouseLocation) ?? false
        setHover(inside ? tile(at: point)?.id : nil)
    }

    /// `petal bench`: the pointer reaching an icon, without moving it.
    func benchHover(_ id: String?) { setHover(id) }

    private func setHover(_ id: String?) {
        guard id != hovered, let dock else { return }
        let old = hovered
        hovered = id
        if let old { hover(old, false, dock) }
        if let id { hover(id, true, dock) }
        sizeCursor(id.map { dock.slot($0)?.kind == .divider } ?? false)
        Perf.span("hover: lift") { lift() }
    }

    private func hover(_ id: String, _ on: Bool, _ dock: ScreenDock) {
        guard on, let slot = dock.slot(id), slot.kind != .divider else {
            app.previews.hover(nil, in: dock, id: id)
            app.tooltips.show(nil, over: id, in: dock)
            return
        }
        Perf.span("hover: magnifier") { dock.magnifier.wake() }
        // The preview first: the last app's goes (or this one's swaps in) before the tooltip asks whether one is open.
        Perf.span("hover: preview") { app.previews.hover(slot.item ?? DockItem(id: id, pinned: true, running: false, windows: 0, here: false, active: false), in: dock, id: id) }
        Perf.span("hover: tooltip") { app.tooltips.show(DockWords.name(slot), over: id, in: dock) }
        if let item = slot.item, item.running { Perf.span("hover: new item") { Apps.prefetchNewItem(item.id) } }   // what ⌘N is, for its menu
    }

    private func lift() {
        guard let row, let dock else { return }
        let amount = liftAmount
        for tile in row.all { tile.setLift(tile.id == hovered && dock.dragging == nil && dock.slot(tile.id)?.kind != .divider ? amount : 0) }
    }

    /// Over the line between two parts the pointer says it can be dragged. (An app that isn't in front may set the pointer
    /// only once it has told the window server so.)
    private func sizeCursor(_ on: Bool) {
        guard on != sizing, let dock else { return }
        sizing = on
        if on {
            Self.backgroundCursor
            (dock.vertical ? NSCursor.resizeLeftRight : .resizeUpDown).set()
        } else { NSCursor.arrow.set() }
    }
    private var sizing = false

    private static let backgroundCursor: Void = {
        typealias Set = @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32
        guard let id = NativeDock.Symbols.connection?(), let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGSSetConnectionProperty") else { return }
        _ = unsafeBitCast(symbol, to: Set.self)(id, id, "SetsCursorInBackground" as CFString, kCFBooleanTrue)
    }()

    // MARK: Pressing

    private var down: (point: NSPoint, id: String, icon: CGFloat)?
    private var hold: Timer?
    /// The press already did something (its menu opened, an app's windows are showing): letting go does nothing more.
    private var spent = false
    /// An icon was lifted by this press: let go, or flown back by Escape, it's neither lifted again nor clicked.
    private var carried = false
    /// The menu opened under a button still held: letting go over it chooses what's there.
    private var held = false

    private func setPressed(_ id: String?) {
        guard id != pressed else { return }
        if let pressed { row?.tiles[pressed]?.press(false) }
        pressed = id
        if let id, dock?.slot(id)?.kind != .divider { row?.tiles[id]?.press(true) }
    }

    override func mouseDown(with event: NSEvent) {
        guard let dock, let tile = tile(at: convert(event.locationInWindow, from: nil)) else { return }
        spent = false
        held = false
        carried = false
        if event.modifierFlags.contains(.control) { return menu(tile.id) }   // a right click, as anywhere on the Mac
        down = (NSEvent.mouseLocation, tile.id, dock.icon)
        if tile.slot.kind == .divider {
            if event.clickCount == 2 {
                down = nil
                app.config.setDock("autoHide", !app.config.autoHide)
            }
            return
        }
        setPressed(tile.id)
        hold?.invalidate()
        // Held, it opens its menu, as macOS's Dock's icons do.
        hold = Timer(timeInterval: 0.5, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let down = self.down, !self.drag.lifting, !self.spent else { return }
                self.held = true
                self.menu(down.id, held: true)
            }
        }
        RunLoop.main.add(hold!, forMode: .common)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down, let dock, !spent else { return }
        let point = NSEvent.mouseLocation
        if dock.slot(down.id)?.kind == .divider { return resize(from: down, to: point) }
        if drag.lifting { return drag.moved(to: point) }
        guard !carried, abs(point.x - down.point.x) > 4 || abs(point.y - down.point.y) > 4 else { return }
        hold?.invalidate()
        guard let slot = dock.slot(down.id), let art = row?.tiles[down.id], drag.lift(slot, at: down.point, picture: art) else { return setPressed(nil) }
        carried = true
        setPressed(nil)
        setHover(nil)
        drag.moved(to: point)
    }

    override func mouseUp(with event: NSEvent) {
        defer { down = nil }
        hold?.invalidate()
        setPressed(nil)
        guard let down, let dock else { return }
        if held {
            // Let go over the open menu, it chooses what's there; still on the icon, the menu stays.
            let point = NSEvent.mouseLocation
            if dock.panel?.screenFrame(of: down.id)?.contains(point) != true, let top = Screens.all.first?.frame.maxY {
                NativeDock.shared.release(at: CGPoint(x: point.x, y: top - point.y))
            }
            return
        }
        guard !spent else { return }
        if dock.sizing != nil { return resized() }
        if drag.lifting { return drag.letGo(at: NSEvent.mouseLocation) }
        guard !carried else { return }
        // Released somewhere else: no click.
        guard let slot = dock.slot(down.id), slot.kind != .divider, tile(at: convert(event.locationInWindow, from: nil))?.id == down.id else { return }
        // Any click on the dock: an earlier one still bringing a window forward stands down, so it can't come up over what
        // this one opens.
        Windows.focusing.cancel()
        click(slot, event.modifierFlags.intersection([.command, .option]))
    }

    /// A force click on an app shows its windows (App Exposé), as on macOS's Dock.
    override func pressureChange(with event: NSEvent) {
        guard event.stage == 2, !spent, !drag.lifting, let down, let item = dock?.slot(down.id)?.item, item.running, !Sites.isWeb(item.id) else { return }
        spent = true
        hold?.invalidate()
        setPressed(nil)
        app.popups.closeAll()
        app.tooltips.hide()
        if let path = Apps.url(item.id)?.path { NativeDock.shared.showWindows(of: path) }
    }

    override func rightMouseDown(with event: NSEvent) {
        if let tile = tile(at: convert(event.locationInWindow, from: nil)) { menu(tile.id) }
    }

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2, let tile = tile(at: convert(event.locationInWindow, from: nil)) else { return }
        switch tile.slot.kind {
        case .app(let item) where !item.missing: app.docks.newWindow(item.id)
        case .folder(let path), .file(let path): NSWorkspace.shared.open(Stacks.url(path))
        case .window(let window): Windows.focus(window)
        default: break
        }
    }

    private func menu(_ id: String, held: Bool = false) {
        guard let dock, let slot = dock.slot(id) else { return }
        spent = true
        setPressed(nil)
        Menus.show(slot, in: dock, held: held)
    }

    /// What a click does, whatever is clicked.
    func click(_ slot: DockSlot, _ keys: NSEvent.ModifierFlags = []) {
        guard let dock else { return }
        if case .folder = slot.kind {} else { app.popups.closeAll() }
        app.previews.hover(nil, in: dock)
        app.tooltips.hide()
        // ⌘: where it is, in Finder.
        if keys == .command, let file = slot.file { return NSWorkspace.shared.activateFileViewerSelecting([file]) }
        switch slot.kind {
        case .app(let item):
            if keys == [.command, .option], item.running { app.docks.hideOthers(item) }
            else if keys == .option { app.docks.hidePrevious(item) }
            else { app.docks.activate(item) }
        case .folder(let path): app.popups.openFolder(path, in: dock)
        case .file(let path): NSWorkspace.shared.open(Stacks.url(path))
        case .window(let window): Windows.focus(window)
        case .handoff: NativeDock.shared.pressHandoff()
        case .trash: Stacks.openTrash()
        case .divider: break
        }
    }

    // MARK: Resizing

    /// Dragging the line: toward the middle of the screen the dock grows, toward its edge it shrinks, as it's dragged.
    private func resize(from down: (point: NSPoint, id: String, icon: CGFloat), to point: NSPoint) {
        guard let dock else { return }
        let distance: CGFloat = switch dock.layout.position {
        case "left": point.x - down.point.x
        case "right": down.point.x - point.x
        default: point.y - down.point.y
        }
        guard dock.sizing != nil || abs(distance) > 2 else { return }
        let size = min(DockMetrics.largest, max(DockMetrics.smallest, (down.icon + distance).rounded()))
        guard size != dock.sizing else { return }
        app.tooltips.hide()
        dock.sizing = size
        dock.panel?.placeAgain()
    }

    private func resized() {
        guard let dock, let size = dock.sizing else { return }
        dock.sizing = nil
        app.config.set("iconSize", Double(size))
    }

    // MARK: Something dragged over the dock

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        app.docks.revealAll()
        return drag.over(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { drag.over(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { drag.left(sender) }
    override func draggingEnded(_ sender: NSDraggingInfo) { drag.left(sender) }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { drag.dropped(sender) }
    /// (Asked again while it's held still too: what an app opens is found out as it's over it.)
    override func wantsPeriodicDraggingUpdates() -> Bool { true }

    /// What it would go into changed: its icon darkens.
    func targetChanged() { needsSync() }

    // MARK: VoiceOver

    private var elements: [String: SlotElement] = [:]

    /// One button for each thing in the dock, saying what it is and how it is.
    private func accessibility() {
        guard let dock else { return }
        let slots = dock.slots.filter { $0.kind != .divider }
        let ids = Set(slots.map(\.id))
        elements = elements.filter { ids.contains($0.key) }
        let children = slots.map { slot -> SlotElement in
            let element = elements[slot.id] ?? SlotElement(id: slot.id, strip: self)
            elements[slot.id] = element
            return element
        }
        setAccessibilityChildren(children)
    }

    fileprivate final class SlotElement: NSAccessibilityElement {
        private let id: String
        private weak var strip: AppStripView?

        init(id: String, strip: AppStripView) {
            self.id = id
            self.strip = strip
            super.init()
            setAccessibilityParent(strip)
            setAccessibilityRole(.button)
        }

        /// (macOS asks on the main thread.)
        private func with<T: Sendable>(_ body: @MainActor (AppStripView, DockSlot) -> T?) -> T? {
            MainActor.assumeIsolated {
                guard let strip, let slot = strip.dock?.slot(id) else { return nil }
                return body(strip, slot)
            }
        }

        override func accessibilityFrame() -> NSRect { with { strip, slot in strip.dock?.panel?.screenFrame(of: slot.id) } ?? .zero }
        override func accessibilityLabel() -> String? { with { _, slot in DockWords.name(slot) } }
        override func accessibilityValue() -> Any? { with { strip, slot in DockWords.state(slot, strip.app) } }
        override func accessibilityPerformPress() -> Bool {
            with { strip, slot in strip.click(slot); return true } ?? false
        }
        override func accessibilityPerformShowMenu() -> Bool {
            with { strip, slot in strip.menu(slot.id); return true } ?? false
        }
    }
}

extension AppStripView: NSSpringLoadingDestination {
    /// Held over an app or a folder, what's dragged opens it, after macOS's own delay.
    func springLoadingActivated(_ activated: Bool, draggingInfo: any NSDraggingInfo) { if activated { drag.springLoaded() } }
    func springLoadingHighlightChanged(_ draggingInfo: any NSDraggingInfo) {}
    func springLoadingEntered(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { drag.springs ? .enabled : .disabled }
    func springLoadingUpdated(_ draggingInfo: any NSDraggingInfo) -> NSSpringLoadingOptions { drag.springs ? .enabled : .disabled }
}

extension DockSlot {
    /// Where it is on the disk.
    @MainActor var file: URL? {
        switch kind {
        case .app(let item): item.missing || Sites.isWeb(item.id) ? nil : Apps.url(item.id)
        case .folder(let path), .file(let path): Stacks.url(path)
        default: nil
        }
    }
}

private extension CGRect {
    func extended(top: CGFloat = 0, left: CGFloat = 0, bottom: CGFloat = 0, right: CGFloat = 0) -> CGRect {
        CGRect(x: minX - left, y: minY - bottom, width: width + left + right, height: height + top + bottom)
    }
}
