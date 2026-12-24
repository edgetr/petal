import AppKit
import SwiftUI

/// The panel a dock lives in: borderless, see-through, above windows, on every Desktop (not over full-screen apps),
/// never taking focus from the app in front. It runs the screen's whole edge and never resizes while the dock grows or
/// shrinks; only the dock itself takes the mouse.
@MainActor
final class DockPanel: NSPanel {
    let dock = ScreenDock()
    /// What slides off the screen's edge as the dock hides: the glass with Petal's own buttons, and the icons over it.
    private let slider = NSView()
    private(set) var hosting: NSHostingView<AnyView>!
    private(set) var strip: AppStripView!
    private(set) weak var screenRef: NSScreen?

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        dock.panel = self
        hosting = NSHostingView(rootView: AnyView(DockView(dock: dock).environment(PetalApp.shared)))
        hosting.sizingOptions = []   // the panel's size is the layout's alone
        strip = AppStripView(dock: dock)
        dock.strip = strip
        let content = NSView()
        content.wantsLayer = true
        content.layer?.masksToBounds = true   // sliding out, it ends at the screen's edge, never on a display beside it
        slider.wantsLayer = true
        for view in [hosting as NSView, strip as NSView] {
            view.translatesAutoresizingMaskIntoConstraints = true
            view.autoresizingMask = [.width, .height]
            slider.addSubview(view)
        }
        content.addSubview(slider)
        contentView = content
        isFloatingPanel = true
        level = Self.resting
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        // Said outright from the start, never left to the window server's guess from what's drawn: the panel takes the
        // mouse exactly where `updateMouseThrough` says.
        ignoresMouseEvents = true
        setAccessibilityLabel("Petal")
        // A check's dock (`Petal --bench-dock`) is laid out and drawn without ever being shown or following the mouse.
        guard !Headless.on else { return }
        orderFrontRegardless()
        // The pointer, wherever it goes: heard as it moves, never asked for on a timer.
        let moved: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.pointerMoved() } }
        let down: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.buttonDown() } }
        mouseMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged], handler: moved) as Any,
            NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { moved($0); return $0 } as Any,
            NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: down) as Any,
        ]
    }

    private var mouseMonitors: [Any] = []

    /// macOS's Dock's own. (DockCover puts it above that one while a menu of its is open.)
    static let resting = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)))

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func close() {
        for timer in [edgeTimer, hideTimer, heldTimer, outTimer, glassTimer, peekTimer] { timer?.invalidate() }
        for monitor in mouseMonitors { NSEvent.removeMonitor(monitor) }
        mouseMonitors = []
        super.close()
    }

    var config: Config { PetalApp.shared.config }
    var position: String { dock.layout.position }

    // MARK: Where it is

    func place(on screen: NSScreen) {
        screenRef = screen
        let area = screen.frame
        let bottom = config.position == "bottom"
        // Beside the menu bar, never under it. (Not `visibleFrame`, which has the dock's own room taken off.)
        let length = bottom ? area.width : area.height - Self.menuBar(on: screen)
        dock.place = ScreenDock.Place(position: config.position, length: length)
        dock.relayout()
        fit()
    }

    /// How tall the menu bar is on a screen (0 with none there, or while it hides).
    static func menuBar(on screen: NSScreen) -> CGFloat { max(0, screen.frame.maxY - screen.visibleFrame.maxY) }

    /// Places the panel again on its screen.
    func placeAgain() { if let screenRef { place(on: screenRef) } }

    /// The layout changed (ScreenDock.relayout): the panel, the icons and the mouse go by it from now.
    func laidOut() {
        fit()
        strip?.laidOut()
        updateMouseThrough()
    }

    private func fit() {
        guard let screenRef else { return }
        let area = screenRef.frame, size = dock.layout.panel
        let origin = position == "right" ? CGPoint(x: area.maxX - size.width, y: area.minY) : area.origin
        let wanted = CGRect(origin: origin, size: size).integral
        if frame != wanted {
            setFrame(wanted, display: true)
            slide(animated: false)
        } else {
            slide(animated: true)
        }
        updateMouseThrough()
    }

    /// The glass itself, on the screen: tooltips, previews and stacks sit just above this, as they do over macOS's Dock.
    var glassFrame: CGRect { onScreen(dock.layout.glass) }

    private func onScreen(_ rect: CGRect) -> CGRect {
        CGRect(x: frame.minX + rect.minX, y: frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The slot `id` in screen coordinates.
    func screenFrame(of id: String) -> CGRect? { dock.layout.slots[id].map(onScreen) }

    /// The slot `id` as Accessibility and macOS's Dock count it: top-left origin of the main screen.
    func flippedFrame(of id: String) -> CGRect? {
        guard let rect = screenFrame(of: id), let top = Screens.all.first?.frame.maxY else { return nil }
        return CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The dock with the room around it that's its own: out to the screen's edge.
    var contentFrame: CGRect {
        let glass = glassFrame
        switch position {
        case "left": return CGRect(x: frame.minX, y: glass.minY, width: glass.maxX - frame.minX, height: glass.height)
        case "right": return CGRect(x: glass.minX, y: glass.minY, width: frame.maxX - glass.minX, height: glass.height)
        default: return CGRect(x: glass.minX, y: frame.minY, width: glass.width, height: glass.maxY - frame.minY)
        }
    }

    /// What tooltips, previews and stacks sit beyond: the glass, and with magnification on, the icons grown past it.
    var popupEdge: CGRect {
        var edge = glassFrame
        guard Magnifier.enabled else { return edge }
        let grown = max(0, dock.icon * Magnifier.amount - (dock.layout.metrics.thickness - dock.icon) / 2)
        switch position {
        case "left": edge.size.width += grown
        case "right": edge.origin.x -= grown; edge.size.width += grown
        default: edge.size.height += grown
        }
        return edge
    }

    /// How far a point on the screen is past the glass, away from the screen's edge (negative: over the glass or
    /// beyond it toward the edge).
    func inward(of point: CGPoint) -> CGFloat {
        let glass = glassFrame
        switch position {
        case "left": return point.x - glass.maxX
        case "right": return glass.minX - point.x
        default: return point.y - glass.maxY
        }
    }

    /// How far the glass reaches in from the screen's edge: windows kept clear of the dock end right there.
    var reach: CGFloat { dock.layout.gap + dock.layout.metrics.thickness }

    /// A point on the screen in the panel (top-left origin, as the layout counts).
    func local(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x - frame.minX, y: frame.maxY - point.y) }

    // MARK: Taking the mouse

    /// Takes the mouse only over the dock (its glass, out to the screen's edge, and icons grown or lifted past it), never
    /// over the clear rest of the panel, and not at all while it's hidden.
    ///
    /// Decided from the glass as it's drawn now (`ScreenDock.glassNow`), whenever the pointer moves or the glass changes.
    func updateMouseThrough() {
        // (While a press that began on the dock is held, it keeps the mouse: an app dragged out of the dock is let
        // go there.)
        let held = pressing && NSEvent.pressedMouseButtons & 1 != 0   // (never stuck, should a release go unseen)
        let wanted = tucked || (!held && !takesMouse(at: NSEvent.mouseLocation))
        guard ignoresMouseEvents != wanted else { return }
        ignoresMouseEvents = wanted
        if wanted { NotificationCenter.default.post(name: Self.mouseLeft, object: self) }
    }

    /// While the glass grows or shrinks, whether the panel takes the mouse is decided again at the display's rate, not only
    /// on the pointer's moves, so the dock's ends take the click wherever they're drawn.
    func followGlass() {
        followUntil = ProcessInfo.processInfo.systemUptime + ScreenDock.glassAnimation + 0.25
        guard glassTimer == nil, !Headless.on else { return }
        glassTimer = repeating(1.0 / 120) { [weak self] in
            guard let self else { return }
            self.updateMouseThrough()
            if ProcessInfo.processInfo.systemUptime > self.followUntil {
                self.glassTimer?.invalidate()
                self.glassTimer = nil
            }
        }
    }
    private var glassTimer: Timer?
    private var followUntil: Double = 0

    /// Whether a click at `point` (screen coordinates) is the dock's (`DockRules.takesMouse`). Hover goes by it too, so an
    /// icon that shows its name always takes the click.
    func takesMouse(at point: CGPoint) -> Bool {
        guard !tucked else { return false }
        var glass = dock.glassNow
        let magnifier = dock.magnifier
        var inward = config.bool("hoverLift") ? dock.icon * 0.2 : 0
        if magnifier.on {
            glass = magnifier.stretched(glass)
            inward = magnifier.state.strength > 0.01 ? dock.icon * Magnifier.amount * magnifier.state.strength : 0
        }
        return DockRules.takesMouse(local(point), glass: glass, panel: frame.size, position: position, inward: inward)
    }

    /// The left button went down on the dock and hasn't come up yet.
    private(set) var pressing = false

    /// A click while an icon's menu is open closes that and does nothing else, as over macOS's Dock.
    private var closing = false

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown { closing = PetalApp.shared.docks.usingNative }
        if closing, [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type) { return }
        switch event.type {
        case .leftMouseDown: pressing = true
        case .leftMouseUp: pressing = false
        default: break
        }
        super.sendEvent(event)
        guard event.type == .leftMouseUp else { return }
        updateMouseThrough()
        // The release ends any drag of an icon: one whose slot went while it was held never heard it, and a drag left
        // standing would keep the dock out, its icons from growing and lifting, for good.
        strip.drag.released()
    }

    /// Posted as the dock stops taking the mouse: whatever was hovered in it isn't any more.
    static let mouseLeft = Notification.Name("PetalDockMouseLeft")

    // MARK: Hiding

    /// Something open over the dock keeps it out while auto-hide is on: a menu, a stack, a window preview or the player's
    /// controls, a drag, the chat, a question, or the "+" search.
    var busy: Bool {
        let app = PetalApp.shared
        return dock.openPopup != nil || dock.menuOver != nil || dock.dragging != nil || dock.sizing != nil || app.overlayOpen || app.popups.kind != nil
            || app.search.isOpen || peeking
    }

    /// The screen shows a full-screen app: the dock keeps out of its way.
    var fullScreen = false {
        didSet {
            guard fullScreen != oldValue else { return }
            dock.revealed = !hides
        }
    }

    /// Out of the way until the pointer reaches the edge: auto-hide, or a full-screen app.
    var hides: Bool { config.autoHide || fullScreen }

    /// macOS's own Dock is out in its place (Mission Control, a folder's fan, a menu with no DockCover): this one steps aside, at once, until it goes.
    var aside = false {
        didSet {
            guard aside != oldValue else { return }
            alphaValue = aside ? 0 : 1
            slide(animated: false)
            updateMouseThrough()
        }
    }

    var tucked: Bool { aside || (hides && !dock.revealed && !busy) }

    /// How long the pointer rests at the edge before the dock comes out, and how long it takes: the person's own Dock's.
    private static var timing: (delay: Double, slide: Double) = (0.2, 0.35)
    static func readTiming() {
        let delay = (SystemDock.own("autohide-delay") as? NSNumber)?.doubleValue ?? 0.2
        let speed = (SystemDock.own("autohide-time-modifier") as? NSNumber)?.doubleValue ?? 1
        timing = (min(2, max(0, delay)), min(1.5, max(0, 0.35 * speed)))
    }

    private var slidOut = false

    /// Slides the dock past the screen's edge, or back (with Reduce Motion, it fades).
    private func slide(animated: Bool) {
        guard let content = contentView else { return }
        let out = tucked && !aside
        let size = content.bounds.size
        let away: CGPoint = switch position {
        case "left": CGPoint(x: -size.width, y: 0)
        case "right": CGPoint(x: size.width, y: 0)
        default: CGPoint(x: 0, y: -size.height)
        }
        let fades = DockMotion.reduced
        let origin = out && !fades ? away : .zero
        guard animated, out != slidOut, !Headless.on else {
            // (Never cuts a slide that's under way short: the same place is asked for again and again meanwhile.)
            guard out != slidOut || slider.frame.size != size else { return }
            slidOut = out
            slider.frame = CGRect(origin: origin, size: size)
            slider.alphaValue = out && fades ? 0 : 1
            return
        }
        slidOut = out
        NSAnimationContext.runAnimationGroup { context in
            context.duration = fades ? 0.15 : Self.timing.slide
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            slider.animator().setFrameOrigin(origin)
            slider.animator().alphaValue = out && fades ? 0 : 1
        }
    }

    func reveal() {
        dock.revealed = true
        slide(animated: true)
        updateMouseThrough()
        if hides { watchWhileOut() }
    }

    private func tuck() {
        guard hides, dock.revealed else { return }
        dock.revealed = false
        slide(animated: true)
        updateMouseThrough()
    }

    /// Comes out for a moment by itself: an app asks for the person.
    func peek() {
        guard hides, !dock.revealed, !fullScreen else { return }
        peekTimer?.invalidate()
        peeking = true
        reveal()
        peekTimer = once(2.5) { [weak self] in self?.peeking = false }
    }
    private var peeking = false
    private var peekTimer: Timer?

    /// The pointer moved, anywhere.
    private func pointerMoved() {
        updateMouseThrough()
        let mouse = NSEvent.mouseLocation
        guard hides else {
            if !dock.revealed { reveal() }
            if !aside, contentFrame.contains(mouse) { dock.magnifier.wake() }
            return
        }
        if !tucked, contentFrame.contains(mouse) { dock.magnifier.wake() }
        if dock.revealed { weighHiding() } else if atEdge(mouse) { if edgeTimer == nil { comeOutSoon() } } else {
            edgeTimer?.invalidate()
            edgeTimer = nil
        }
    }

    private func atEdge(_ point: CGPoint) -> Bool {
        guard let area = screenRef?.frame, !aside else { return false }
        switch position {
        case "left": return point.x <= area.minX + 1 && point.y >= area.minY && point.y <= area.maxY
        case "right": return point.x >= area.maxX - 2 && point.y >= area.minY && point.y <= area.maxY
        default: return point.y <= area.minY + 2 && point.x >= area.minX && point.x <= area.maxX
        }
    }

    private var edgeTimer: Timer?
    private func comeOutSoon() {
        edgeTimer = once(Self.timing.delay) { [weak self] in
            guard let self else { return }
            self.edgeTimer = nil
            if self.hides, !self.dock.revealed, self.atEdge(NSEvent.mouseLocation) { self.reveal() }
        }
    }

    /// The pointer is off the dock: it goes, a moment later, unless it comes back or something of it is open.
    private var hideTimer: Timer?
    private func weighHiding() {
        let mouse = NSEvent.mouseLocation
        let over = contentFrame.insetBy(dx: -8, dy: -8).contains(mouse) || atEdge(mouse) || takesMouse(at: mouse)
        if over || busy {
            hideTimer?.invalidate()
            hideTimer = nil
        } else if hideTimer == nil {
            hideTimer = once(0.15) { [weak self] in
                guard let self else { return }
                self.hideTimer = nil
                let mouse = NSEvent.mouseLocation
                if !self.busy, !self.contentFrame.insetBy(dx: -8, dy: -8).contains(mouse), !self.atEdge(mouse) { self.tuck() }
            }
        }
    }

    /// While a hiding dock is out, what keeps it out may end with the pointer still (a menu closing, an answer given):
    /// looked at a few times a second, only then.
    private var outTimer: Timer?
    private func watchWhileOut() {
        guard outTimer == nil, !Headless.on else { return }
        outTimer = repeating(0.3) { [weak self] in
            guard let self else { return }
            if self.hides, self.dock.revealed { self.weighHiding() } else {
                self.outTimer?.invalidate()
                self.outTimer = nil
            }
        }
    }

    /// The button went down in another app: something may be dragged onto the dock, which macOS tells nobody about on the
    /// way, so the pointer is looked at until it's let go.
    private var heldTimer: Timer?
    private func buttonDown() {
        guard heldTimer == nil else { return }
        heldTimer = repeating(0.05) { [weak self] in
            guard let self else { return }
            if NSEvent.pressedMouseButtons & 1 == 0 {
                self.heldTimer?.invalidate()
                self.heldTimer = nil
            }
            self.pointerMoved()
        }
    }

    private func once(_ seconds: Double, _ action: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated { action() } }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    private func repeating(_ seconds: Double, _ action: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: seconds, repeats: true) { _ in MainActor.assumeIsolated { action() } }
        timer.tolerance = seconds / 10
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}
