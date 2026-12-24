import AppKit
import Observation
import QuartzCore
import SwiftUI

/// Magnification (`magnification`, `magnificationAmount`): icons grow under the pointer and their neighbours ease
/// aside, like macOS's Dock. Made to stay smooth at 120 Hz: nothing is laid out again while it runs. Every slot
/// keeps its place in the layout and only moves and grows by transforms; the glass stretches by a transform too; and
/// the panel is already big enough for the largest icons, so it never resizes.
///
/// The spread is anchored at the pointer: icons before it move back, icons after it move on, and the icon under the
/// pointer stays under it. So the icon you see under the pointer is always the one you click, even though each
/// slot's mouse area stays where the layout put it.
@MainActor @Observable
final class Magnifier {
    /// Where the pointer is along the dock (panel coordinates, top-left origin), and how far magnified (0–1).
    struct State: Equatable { var pointer: CGFloat = 0; var strength: CGFloat = 0 }
    private(set) var state = State()
    /// Where the easing is, every frame: `state` follows it only by steps big enough to draw.
    @ObservationIgnored private var live = State()

    /// The dock laid out, before any transform (panel coordinates, top-left origin).
    @ObservationIgnored private var layout = DockLayout()
    private var glass: CGRect { layout.glass }
    @ObservationIgnored private var slots: [String: MagnifyRules.Slot] = [:]
    @ObservationIgnored private var extra: [String: CGFloat] = [:]
    @ObservationIgnored private var link: CADisplayLink?
    @ObservationIgnored private var target: LinkTarget?
    @ObservationIgnored private var lastFrame: CFTimeInterval = 0
    @ObservationIgnored weak var dock: ScreenDock?

    var config: Config { PetalApp.shared.config }
    var on: Bool { Self.enabled }
    var amount: CGFloat { Self.amount }

    /// `Petal --snapshot` draws a magnified dock whatever the setting.
    static var forced = false
    static var enabled: Bool { forced || PetalApp.shared.config.bool("magnification") }
    static var amount: CGFloat { min(1, max(0.1, PetalApp.shared.config.number("magnificationAmount"))) }

    /// Draws the dock as if the pointer were at `pointer` (the settings' picture of it, and snapshots).
    func preview(pointer: CGFloat) {
        gliding?.invalidate()
        gliding = nil
        publish(State(pointer: pointer, strength: 1))
    }

    /// The same, eased there over a moment.
    func glide(to pointer: CGFloat, over duration: Double = 0.18) {
        gliding?.invalidate()
        guard !Headless.on, !DockMotion.reduced else { return preview(pointer: pointer) }
        let from = state.strength < 0.02 ? State(pointer: pointer, strength: 0) : state, start = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { return timer.invalidate() }
                let t = min(1, (CACurrentMediaTime() - start) / duration), eased = 1 - pow(1 - t, 3)
                self.publish(State(pointer: from.pointer + (pointer - from.pointer) * eased, strength: from.strength + (1 - from.strength) * eased))
                if t >= 1 { timer.invalidate() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        gliding = timer
    }
    @ObservationIgnored private var gliding: Timer?

    var vertical: Bool { layout.vertical }

    /// The most the dock can grow along its length, to one side: the room the panel keeps for it.
    static func room(slot: CGFloat, amount: CGFloat) -> CGFloat { MagnifyRules.room(slot: slot, amount: amount) }

    /// The dock laid out anew: everything grows from where it is now.
    func take(_ layout: DockLayout) {
        self.layout = layout
        let vertical = layout.vertical
        let lines = Set(layout.cells.compactMap { if case .divider(let id) = $0 { id } else { nil } } + [DockLayout.ownDivider])
        slots = Dictionary(uniqueKeysWithValues: layout.slots.map { id, rect in
            (id, MagnifyRules.Slot(low: vertical ? rect.minY : rect.minX, high: vertical ? rect.maxY : rect.maxX, scales: !lines.contains(id)))
        })
        if state.strength > 0 { publish(state) }
    }

    // MARK: Following the pointer

    /// The pointer may be at the dock: follow it, once a frame, until it has left and the icons have settled.
    func wake() {
        guard on, link == nil, let panel = dock?.panel, let view = panel.contentView else { return }
        let target = LinkTarget { [weak self] link in MainActor.assumeIsolated { self?.step(link) } }
        let link = view.displayLink(target: target, selector: #selector(LinkTarget.fire(_:)))
        link.add(to: .main, forMode: .common)
        self.target = target
        self.link = link
        lastFrame = 0
    }

    private func sleep() {
        link?.invalidate()
        link = nil
        target = nil
    }

    private func step(_ link: CADisplayLink) {
        let dt = lastFrame == 0 ? 1.0 / 120 : min(0.05, link.timestamp - lastFrame)
        lastFrame = link.timestamp
        advance(mouse: NSEvent.mouseLocation, dt: dt)
    }

    /// One frame: the pointer at `mouse` (screen coordinates), `dt` seconds after the last. The display link gives
    /// it the real pointer; `Petal --bench-dock` a made-up one.
    func advance(mouse: CGPoint, dt: Double) {
        guard let dock, let panel = dock.panel, on, glass != .zero else {
            settle()
            return
        }
        let point = CGPoint(x: mouse.x - panel.frame.minX, y: panel.frame.maxY - mouse.y)
        let along = vertical ? point.y : point.x
        // In while over the glass; staying in while over the grown icons too.
        let zone = MagnifyRules.zone(glass: glass, position: layout.position, slot: layout.metrics.pitch,
                                     amount: amount, strength: live.strength)
        let inside = zone.contains(point) && dock.dragging == nil && dock.sizing == nil && !panel.tucked
        // Critically damped easing toward where things should be: quick on the pointer, a little softer in and out.
        let follow = 1 - exp(-dt / 0.03), fade = 1 - exp(-dt / (inside ? 0.07 : 0.09))
        var next = live
        next.strength += ((inside ? 1 : 0) - next.strength) * fade
        if inside {
            next.pointer = live.strength < 0.02 ? along : next.pointer + (along - next.pointer) * follow
        }
        // (Eased from `live`, not from what was last drawn: the last steps out are too small to draw, and easing
        // from `state` stopped there, never settling, with the display link running on.)
        live = next
        if !inside && next.strength < 0.004 {
            settle()
            return
        }
        if abs(next.pointer - state.pointer) > 0.01 || abs(next.strength - state.strength) > 0.0005 { publish(next) }
    }

    private func settle() {
        sleep()
        live.strength = 0
        if state.strength != 0 { publish(State(pointer: state.pointer, strength: 0)) }
    }

    private func publish(_ next: State) {
        extra = MagnifyRules.growth(slots, pointer: next.pointer, grow: amount * next.strength, slot: layout.metrics.pitch)
        state = next
        live = next
        dock?.strip?.magnify()   // the layer strip moves its icons itself
    }

    // MARK: What each slot does

    /// How much a slot grows, and how far it moves along the dock.
    func effect(_ id: String) -> (scale: CGFloat, shift: CGFloat) {
        guard state.strength > 0 else { return (1, 0) }
        return MagnifyRules.effect(id, slots, extra, pointer: state.pointer)
    }

    /// The glass grows to hold the spread icons: how much, and from where.
    var glassStretch: (scale: CGFloat, anchor: CGFloat) {
        guard state.strength > 0 else { return (1, 0.5) }
        return MagnifyRules.stretch(slots, extra, pointer: state.pointer, length: vertical ? glass.height : glass.width)
    }

    /// A glass as magnification draws it now.
    func stretched(_ glass: CGRect) -> CGRect {
        let stretch = glassStretch
        if vertical {
            let height = glass.height * stretch.scale
            return CGRect(x: glass.minX, y: glass.minY + (glass.height - height) * stretch.anchor, width: glass.width, height: height)
        }
        let width = glass.width * stretch.scale
        return CGRect(x: glass.minX + (glass.width - width) * stretch.anchor, y: glass.minY, width: width, height: glass.height)
    }

    /// Icons grow away from the screen's edge: from the edge of the icon that's nearest it, in a slot as thick as the bar.
    var anchor: UnitPoint {
        let edge = 0.5 + layout.metrics.tile / layout.metrics.thickness / 2
        return switch layout.position { case "left": UnitPoint(x: 1 - edge, y: 0.5); case "right": UnitPoint(x: edge, y: 0.5); default: UnitPoint(x: 0.5, y: edge) }
    }
}

/// A display link's target (it needs an Objective-C object).
final class LinkTarget: NSObject {
    let action: (CADisplayLink) -> Void
    init(_ action: @escaping (CADisplayLink) -> Void) { self.action = action }
    @objc func fire(_ link: CADisplayLink) { action(link) }
}

/// One of Petal's own buttons, growing (or only making room) under the pointer. Only transforms: its layout never changes.
struct Magnified: ViewModifier {
    let dock: ScreenDock
    let id: String

    func body(content: Content) -> some View {
        if dock.magnifier.on {
            let effect = dock.magnifier.effect(id), vertical = dock.magnifier.vertical
            content.scaleEffect(effect.scale, anchor: dock.magnifier.anchor)
                .offset(x: vertical ? 0 : effect.shift, y: vertical ? effect.shift : 0)
        } else {
            content   // with magnification off a slot costs nothing more
        }
    }
}

/// The dock's glass, behind its icons; with magnification on, stretched to hold them as they spread.
struct DockGlass: View {
    let dock: ScreenDock
    let glass: Glass
    let radius: CGFloat

    var body: some View {
        let magnifier = dock.magnifier
        let stretch = magnifier.on ? magnifier.glassStretch : (scale: 1, anchor: 0.5)
        let vertical = magnifier.vertical
        Color.clear
            .glassEffect(glass, in: .rect(cornerRadius: radius))
            .scaleEffect(x: vertical ? 1 : stretch.scale, y: vertical ? stretch.scale : 1,
                         anchor: vertical ? UnitPoint(x: 0.5, y: stretch.anchor) : UnitPoint(x: stretch.anchor, y: 0.5))
    }
}
