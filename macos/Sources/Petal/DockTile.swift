import AppKit
import QuartzCore
import SwiftUI

// The dock's icons, drawn as macOS draws its own Dock's: one Core Animation layer tree per thing in it. A row changes
// only when what it holds does; hovering, pressing, bouncing, magnifying and moving are layer properties and animations
// the window server runs.

/// What the layers are drawn from; a change in any of it draws the row anew.
struct TileLook: Equatable {
    var metrics: DockMetrics
    var position: String
    var scale: CGFloat
    var dark: Bool
    var glow: Bool
    var accent: NSColor
    /// How large magnification can make an icon, of its size (it has a second picture made for that).
    var largest: CGFloat
    /// How much an icon grows under the pointer (`hoverLift`), 0 when it doesn't.
    var lift: CGFloat = 0

    var vertical: Bool { position != "bottom" }

    /// To a whole pixel: a picture drawn between two is blurred, which shows on a display that isn't Retina.
    func snapped(_ value: CGFloat) -> CGFloat { (value * scale).rounded() / scale }
    /// An icon's side as it's drawn.
    var side: CGFloat { max(1, snapped(metrics.tile)) }
    /// What an icon under the pointer grows by: a whole pixel or more on each side.
    var grown: CGFloat { lift > 0 ? 1 + 2 * max(1 / scale, snapped(side * lift / 2)) / side : 1 }
}

/// What every tile reads, read once each time the row is brought up to date.
@MainActor
struct TileState {
    let look: TileLook
    let launching: Set<String>
    let asking: Set<String>
    let badges: [String: String]
    /// Being installed or updated, 0 to 1, and downloads by the folder they land in.
    let progress: [String: Double]
    let downloads: [String: Double]
    let limited: Set<String>
    let trashFull: Bool
    let idle: CGFloat
    let glowStrength: CGFloat
    let dots: Bool
    let lines: Bool
    /// The icon whose menu is open, and the one something dragged over the dock would go into.
    var dark: Set<String> = []
    let ejecting: Bool

    init(app: PetalApp, dock: ScreenDock, look: TileLook, over: String?, ejecting: Bool) {
        let config = app.config
        self.look = look
        launching = config.bool("launchBounce") ? Set(app.launching.keys) : []
        asking = config.bool("bounce") ? app.signals.asking : []
        badges = config.bool("badges") ? app.signals.badges : [:]
        progress = app.signals.installing
        downloads = config.bool("progress") ? app.signals.progress : [:]
        limited = app.signals.limited
        trashFull = !app.signals.trashEmpty
        idle = config.number("idleOpacity")
        glowStrength = min(1, max(0, config.number("glowStrength")))
        dots = config.bool("dots")
        lines = config.bool("separators")
        dark = Set([dock.menuOver, dock.openPopup, over].compactMap { $0 })
        self.ejecting = ejecting
    }
}

// MARK: - The row

@MainActor
final class Row {
    let container = CALayer()
    private(set) var tiles: [String: Tile] = [:]
    private(set) var order: [String] = []

    var all: [Tile] { order.compactMap { tiles[$0] } }

    init() {
        container.masksToBounds = false
        container.delegate = NoActions.shared
    }

    /// Brings the row to what the dock holds: new things grow in, gone ones shrink away, the rest move to their places.
    func update(_ slots: [DockSlot], layout: DockLayout, bounds: CGRect, state: TileState, live: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.frame = bounds
        container.contentsScale = state.look.scale
        CATransaction.commit()
        let ids = Set(slots.map(\.id))
        for (id, tile) in tiles where !ids.contains(id) {
            tiles[id] = nil
            tile.leave(animated: live)
        }
        for slot in slots {
            let made = tiles[slot.id] == nil
            let tile = tiles[slot.id] ?? Tile(id: slot.id, in: container)
            tiles[slot.id] = tile
            tile.set(slot, state: state, live: !made)
            guard let rect = layout.slots[slot.id] else { tile.show(false); continue }   // lifted: it's under the pointer
            // (The layout counts from the top, layers from the bottom.)
            let back = !tile.shown
            tile.place(CGRect(x: rect.minX, y: bounds.height - rect.maxY, width: rect.width, height: rect.height), animated: live && !made && !back)
            tile.show(true)
            if made && live { tile.appear() }
        }
        order = slots.map(\.id)
    }
}

// MARK: - One thing in the dock

/// One icon's layers. Each concern has its own, so their transforms never fight: the place (where it is, and the way
/// magnification moves it aside), growing under the pointer, the hop (a bounce), the lift (hover), the holder (dimming),
/// and inside it the picture with the shade that darkens it; its badge and progress ride the picture, its dot stays by the
/// bar's edge.
@MainActor
final class Tile {
    let id: String
    private(set) var slot = DockSlot.trash
    /// Its slot in the view (y up), and whether it's in the row now (not lifted out of it).
    private(set) var frame = CGRect.zero
    private(set) var shown = true
    private(set) var leaving = false

    private let place = CALayer(), grow = CALayer(), hop = CALayer(), lift = CALayer(), holder = CALayer()
    private let glow = CAGradientLayer()
    private let picture = CALayer(), shade = CALayer(), shadeMask = CALayer()
    private let badge = CALayer(), dot = CALayer(), line = CALayer()
    private let bar = CALayer(), filled = CALayer()
    /// Its picture, pixel for pixel as it's shown at rest, and a larger one for when it has grown.
    private var plain: CGImage?, large: CGImage?

    private var drawn: (key: String, look: TileLook)?
    private var sized: TileLook?
    private var badgeText: String?
    private var amount: CGFloat = 0
    private var magnified: (scale: CGFloat, shift: CGFloat) = (1, 0)
    private var isDark = false
    private var pressed = false

    private var everything: [CALayer] { [place, grow, hop, lift, holder, glow, picture, shade, shadeMask, badge, dot, line, bar, filled] }

    init(id: String, in container: CALayer) {
        self.id = id
        for layer in everything {
            layer.delegate = NoActions.shared   // no implicit animations: each one is explicit
            layer.masksToBounds = false
        }
        glow.type = .radial
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        glow.locations = [0, 0.5, 1]
        glow.opacity = 0
        picture.contentsGravity = .resizeAspect
        shade.backgroundColor = NSColor.black.cgColor
        shade.opacity = 0
        shade.mask = shadeMask
        shadeMask.contentsGravity = .resizeAspect
        for layer in [badge, dot, line, bar] { layer.isHidden = true }
        bar.addSublayer(filled)
        for layer in [picture, shade, bar, badge] { holder.addSublayer(layer) }
        lift.addSublayer(glow)
        lift.addSublayer(holder)
        hop.addSublayer(lift)
        grow.addSublayer(hop)
        for layer in [grow, line, dot] { place.addSublayer(layer) }
        still { container.addSublayer(place) }
    }

    private func still(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    /// Changes a layer's value, drawn on the way there for `duration` seconds.
    private func ease(_ layer: CALayer, _ key: String, to value: Any, from: Any?, duration: Double) {
        guard duration > 0, let from, !DockMotion.reduced else { return layer.removeAnimation(forKey: key) }
        let animation = CABasicAnimation(keyPath: key)
        animation.fromValue = from
        animation.toValue = value
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: key)
    }

    private func setOpacity(_ layer: CALayer, _ value: Float, duration: Double) {
        guard layer.opacity != value else { return }
        let from = layer.presentation()?.opacity ?? layer.opacity
        layer.opacity = value
        ease(layer, "opacity", to: value, from: from, duration: duration)
    }

    // MARK: What it shows

    func set(_ new: DockSlot, state: TileState, live: Bool) {
        slot = new
        let look = state.look
        if sized != look {
            sized = look
            lay(look)
        }
        if new.kind == .divider {
            still {
                line.isHidden = !state.lines
                line.backgroundColor = (look.dark ? NSColor.white : NSColor.black).withAlphaComponent(look.dark ? 0.25 : 0.2).cgColor
            }
            return
        }
        let art = DockArt.picture(for: new, state: state)
        if drawn?.key != art.key || drawn?.look != look {
            drawn = (art.key, look)
            let image = art.image(), most = max(look.largest, look.grown)
            plain = DockArt.pixels(image, points: look.side, scale: look.scale)
            large = most > 1 ? DockArt.pixels(image, points: look.side * most, scale: look.scale) : nil
            still { showPicture() }
        }
        let item = new.item
        // The glow (`appGlow`): only the app in front, softly, in its own color.
        let glows = look.glow && item?.running == true
        let color = look.glow && item != nil ? AppColor.of(id) : look.accent
        still {
            glow.isHidden = !glows
            if glows { glow.colors = [color.withAlphaComponent(0.45).cgColor, color.withAlphaComponent(0.12).cgColor, NSColor.clear.cgColor] }
        }
        setOpacity(glow, Float((item?.active == true ? 0.6 : 0) * state.glowStrength), duration: live ? 0.2 : 0)
        // Apps that aren't running look as the rest do, unless the person has them dimmed (`idleOpacity`).
        let idle = item.map { !$0.running && $0.pinned && !Sites.isWeb($0.id) } ?? false
        setOpacity(holder, Float(idle ? state.idle : 1), duration: live ? 0.15 : 0)
        setBadge(item.flatMap { state.badges[$0.id] }, look)
        setProgress(item.flatMap { state.progress[$0.id] } ?? new.path.flatMap { state.downloads[$0] }, look)
        // The dot by the edge: it's open. Plain, as macOS's, or in the app's color with the glow.
        let on = state.dots && item?.running == true
        still {
            dot.backgroundColor = (look.glow ? color : look.dark ? NSColor.white.withAlphaComponent(0.75) : NSColor.black.withAlphaComponent(0.7)).cgColor
            dot.isHidden = !on
        }
        isDark = state.dark.contains(id)
        darken()
        // Opening, or asking for the person: it bounces until it's done.
        bounce(item.map { state.launching.contains($0.id) || state.asking.contains($0.id) } ?? false, look)
    }

    /// Everything's size and place in its slot.
    private func lay(_ look: TileLook) {
        let metrics = look.metrics, size = look.side
        let bounds = look.vertical ? CGRect(x: 0, y: 0, width: metrics.thickness, height: metrics.pitch) : CGRect(x: 0, y: 0, width: metrics.pitch, height: metrics.thickness)
        let middle = CGPoint(x: bounds.midX, y: bounds.midY)
        still {
            for layer in everything { layer.contentsScale = look.scale }
            place.bounds = bounds
            // It grows from the icon's edge that's nearest the screen's.
            grow.bounds = bounds
            switch look.position {
            case "left": grow.anchorPoint = CGPoint(x: (middle.x - size / 2) / bounds.width, y: 0.5)
            case "right": grow.anchorPoint = CGPoint(x: (middle.x + size / 2) / bounds.width, y: 0.5)
            default: grow.anchorPoint = CGPoint(x: 0.5, y: (middle.y - size / 2) / bounds.height)
            }
            grow.position = CGPoint(x: bounds.width * grow.anchorPoint.x, y: bounds.height * grow.anchorPoint.y)
            for layer in [hop, lift, holder] {
                layer.bounds = bounds
                layer.position = middle
            }
            glow.bounds = CGRect(x: 0, y: 0, width: metrics.pitch * 1.2, height: metrics.pitch * 1.2)
            glow.position = middle
            for layer in [picture, shade] {
                layer.bounds = CGRect(x: 0, y: 0, width: size, height: size)
                layer.position = middle
                // (Shrinking a picture made for a magnified icon; at rest it's shown as it is.)
                layer.minificationFilter = look.largest > 1 ? .trilinear : .linear
            }
            shadeMask.minificationFilter = picture.minificationFilter
            shadeMask.frame = shade.bounds
            dot.bounds = CGRect(x: 0, y: 0, width: DockMetrics.dot, height: DockMetrics.dot)
            dot.cornerRadius = DockMetrics.dot / 2
            switch look.position {
            case "left": dot.position = CGPoint(x: DockMetrics.dotInset, y: middle.y)
            case "right": dot.position = CGPoint(x: bounds.maxX - DockMetrics.dotInset, y: middle.y)
            default: dot.position = CGPoint(x: middle.x, y: DockMetrics.dotInset)
            }
            let long = look.snapped(metrics.thickness * 0.71)
            line.bounds = look.vertical ? CGRect(x: 0, y: 0, width: long, height: 1) : CGRect(x: 0, y: 0, width: 1, height: long)
            // (A line's slot is narrower than an icon's: its layer is centred on the place, whose bounds follow in `place`.)
            line.position = middle
            let track = CGRect(x: size * 0.1, y: 0, width: size * 0.8, height: max(4, size * 0.12))
            bar.bounds = track
            bar.position = CGPoint(x: middle.x, y: middle.y - size * 0.3)
            bar.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
            bar.cornerRadius = track.height / 2
            filled.backgroundColor = NSColor.white.cgColor
            filled.cornerRadius = max(1, track.height / 2 - 1)
            badgeText = nil
        }
    }

    // MARK: Badge and progress

    static let badgeColor = NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1)

    private func setBadge(_ text: String?, _ look: TileLook) {
        guard text != badgeText || (text == nil) != badge.isHidden else { return }
        badgeText = text
        still {
            guard let text, let image = DockArt.badge(text, icon: look.metrics.tile * look.largest, scale: look.scale) else {
                badge.isHidden = true
                return
            }
            let size = CGSize(width: image.size.width / look.largest, height: image.size.height / look.largest)
            badge.contents = image.image
            badge.bounds = CGRect(origin: .zero, size: size)
            badge.anchorPoint = CGPoint(x: 1, y: 1)
            // Over the corner of what's drawn of an icon, which keeps a margin inside its square.
            let corner = look.metrics.tile * 0.53
            let edge = look.side / 2 + look.snapped(corner - look.side / 2)   // whole pixels from the picture's, which is on them
            badge.position = CGPoint(x: holder.bounds.midX + edge, y: holder.bounds.midY + edge)
            badge.isHidden = false
        }
    }

    private func setProgress(_ value: Double?, _ look: TileLook) {
        still {
            bar.isHidden = value == nil
            guard let value else { return }
            let room = bar.bounds.insetBy(dx: 1, dy: 1)
            filled.frame = CGRect(x: room.minX, y: room.minY, width: max(room.height, room.width * min(1, max(0, value))), height: room.height)
        }
    }

    /// Its picture as it's drawn, for the one that follows the pointer.
    var image: CGImage? { plain }

    /// The picture made for the size it's shown at. (The caller turns implicit animations off.)
    private func showPicture() {
        let image = amount > 0 || magnified.scale > 1 ? large ?? plain : plain
        guard picture.contents == nil || (picture.contents as! CGImage) !== image else { return }
        picture.contents = image
        shadeMask.contents = image
    }

    // MARK: Where it is

    func place(_ rect: CGRect, animated: Bool) {
        frame = rect
        // What's drawn starts on a whole pixel: the slots after a line don't.
        var target = CGPoint(x: rect.midX, y: rect.midY)
        if let look = sized {
            let long = look.snapped(look.metrics.thickness * 0.71)
            let drawn = slot.kind != .divider ? CGSize(width: look.side, height: look.side) : look.vertical ? CGSize(width: long, height: 1) : CGSize(width: 1, height: long)
            target = CGPoint(x: look.snapped(target.x - drawn.width / 2) + drawn.width / 2, y: look.snapped(target.y - drawn.height / 2) + drawn.height / 2)
        }
        guard place.position != target else { return }
        let from = place.presentation()?.position ?? place.position
        still { place.position = target }
        ease(place, "position", to: NSValue(point: target), from: NSValue(point: from), duration: animated ? ScreenDock.glassAnimation : 0)
    }

    func show(_ on: Bool) {
        guard on != shown else { return }
        shown = on
        still { place.isHidden = !on }
    }

    /// Its slot where it's drawn this moment, along a move too (magnification's own growth aside).
    var frameNow: CGRect {
        let position = (place.presentation() ?? place).position
        return CGRect(x: position.x - frame.width / 2, y: position.y - frame.height / 2, width: frame.width, height: frame.height)
    }

    /// The icon as it's drawn: grown and moved aside (`now`: mid-animation too), in the row's coordinates.
    func pictureFrame(in container: CALayer, now: Bool) -> CGRect {
        guard now, let presented = picture.presentation(), let shown = container.presentation() else { return container.convert(picture.bounds, from: picture) }
        return shown.convert(presented.bounds, from: presented)
    }

    /// New in the row: it grows in from 70 %.
    func appear() {
        guard !DockMotion.reduced else { return }
        hop.add(Self.scaling(from: 0.7, to: 1, opacity: (0, 1)), forKey: "appear")
    }

    /// Gone from the row: it shrinks to 70 % and fades, then goes.
    func leave(animated: Bool) {
        leaving = true
        guard animated, shown, !DockMotion.reduced else { place.removeFromSuperlayer(); return }
        CATransaction.begin()
        CATransaction.setCompletionBlock { [place] in place.removeFromSuperlayer() }
        let going = Self.scaling(from: 1, to: 0.7, opacity: (1, 0))
        going.fillMode = .forwards
        going.isRemovedOnCompletion = false
        hop.add(going, forKey: "leave")
        CATransaction.commit()
        still { dot.isHidden = true }
    }

    private static func scaling(from: CGFloat, to: CGFloat, opacity: (Float, Float)) -> CAAnimationGroup {
        let size = CABasicAnimation(keyPath: "transform.scale")
        size.fromValue = from
        size.toValue = to
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = opacity.0
        fade.toValue = opacity.1
        let group = CAAnimationGroup()
        group.animations = [size, fade]
        group.duration = ScreenDock.glassAnimation
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return group
    }

    // MARK: Moving parts

    /// `distance` toward the inside of the screen, away from the dock's edge.
    private static func inward(_ position: String, _ distance: CGFloat) -> (key: String, value: CGFloat) {
        switch position {
        case "left": ("transform.translation.x", distance)
        case "right": ("transform.translation.x", -distance)
        default: ("transform.translation.y", distance)
        }
    }

    /// Hover lift (`hoverLift`): it grows a little and rises off the edge.
    func setLift(_ amount: CGFloat) {
        guard amount != self.amount, let look = sized else { return }
        self.amount = amount
        // By whole pixels, so it's as sharp there as at rest.
        let rise = Self.inward(look.position, look.snapped(look.metrics.tile * amount * 1.7)), size = amount > 0 ? look.grown : 1
        var transform = CATransform3DMakeScale(size, size, 1)
        transform.m41 = rise.key.hasSuffix("x") ? rise.value : 0
        transform.m42 = rise.key.hasSuffix("y") ? rise.value : 0
        let from = lift.presentation()?.transform ?? lift.transform
        still {
            lift.transform = transform
            showPicture()
        }
        ease(lift, "transform", to: NSValue(caTransform3D: transform), from: NSValue(caTransform3D: from), duration: 0.14)
    }

    /// Magnification: it grows, and moves along the dock. (The caller turns implicit animations off.)
    func magnify(scale: CGFloat, shift: CGFloat) {
        guard magnified.scale != scale || magnified.shift != shift, let look = sized else { return }
        magnified = (scale, shift)
        grow.transform = CATransform3DMakeScale(scale, scale, 1)
        showPicture()
        place.transform = look.vertical ? CATransform3DMakeTranslation(0, -shift, 0) : CATransform3DMakeTranslation(shift, 0, 0)
    }

    /// Pressed, its menu open or something held over it: it darkens, as macOS's icons do.
    func press(_ on: Bool) {
        pressed = on
        darken()
    }

    private func darken() { setOpacity(shade, pressed || isDark ? 0.4 : 0, duration: pressed || isDark ? 0 : 0.12) }

    private var bouncing: (since: CFTimeInterval, look: TileLook)?

    /// Starts bouncing, or stops as the bounce under way lands.
    private func bounce(_ on: Bool, _ look: TileLook) {
        guard on != (bouncing != nil) || (on && bouncing?.look != look) else { return }
        if on, !DockMotion.reduced {
            let since = bouncing?.since ?? CACurrentMediaTime()
            bouncing = (since, look)
            hop.add(Self.bouncing(look, times: .infinity, since: since), forKey: "bounce")
        } else if let was = bouncing {
            bouncing = nil
            let times = ((CACurrentMediaTime() - was.since) / DockMotion.cycle).rounded(.up)
            hop.add(Self.bouncing(look, times: Float(max(1, times)), since: was.since), forKey: "bounce")
        }
    }

    /// One bounce: something new landed in a folder.
    func hopOnce() {
        guard bouncing == nil, !DockMotion.reduced, let look = sized else { return }
        hop.add(Self.bouncing(look, times: 1, since: CACurrentMediaTime()), forKey: "bounce")
    }

    private static func bouncing(_ look: TileLook, times: Float, since: CFTimeInterval) -> CAAnimation {
        let up = inward(look.position, look.metrics.tile * DockMotion.height)
        let animation = CAKeyframeAnimation(keyPath: up.key)
        animation.values = [0, up.value, 0]
        animation.keyTimes = [0, 0.5, 1]
        // Up slowing, down speeding up: thrown, not swung.
        animation.timingFunctions = [CAMediaTimingFunction(controlPoints: 0.2, 0.6, 0.4, 1), CAMediaTimingFunction(controlPoints: 0.6, 0, 0.8, 0.4)]
        animation.duration = DockMotion.cycle
        animation.repeatCount = times
        animation.beginTime = since
        return animation
    }
}

/// A layer delegate that turns off implicit animations.
final class NoActions: NSObject, CALayerDelegate {
    static let shared = NoActions()
    func action(for layer: CALayer, forKey event: String) -> CAAction? { NSNull() }
}

// MARK: - Pictures

/// What each thing in the dock looks like.
@MainActor
enum DockArt {
    /// A picture and what it's known by: made again only when that changes.
    struct Art { let key: String; let image: () -> NSImage }

    static func picture(for slot: DockSlot, state: TileState) -> Art {
        switch slot.kind {
        case .app(let item):
            if item.missing {
                guard let picture = KeptApps.picture(item.id) else { return Art(key: "missing", image: { question }) }
                return Art(key: "gone:\(item.id)", image: { picture })
            }
            if Sites.isWeb(item.id) { return Art(key: "\(item.id)#\(Sites.shared.icon(item.id) != nil)", image: { Apps.icon(item.id) }) }
            let limited = state.limited.contains(item.id)
            let version = Apps.iconVersion(item.id)
            return Art(key: "\(item.id)#\(version)\(limited)", image: { limited ? held(Apps.icon(item.id)) : Apps.icon(item.id) })
        case .folder(let path):
            // A notebook of Petal Notes: a little pile of paper in its color.
            if let book = PetalApp.shared.paper.notebook(forStack: path) {
                let color = PetalApp.shared.paper.store.color(of: book.name)
                return Art(key: "book:\(color)") {
                    ImageRenderer(content: NotebookPile(color: color, icon: 128).frame(width: 128, height: 128)).nsImage ?? NSImage()
                }
            }
            let art = LiveIcons.shared.folder(path)
            return Art(key: "folder:\(path)#\(art.version)", image: { art.image })
        case .file(let path):
            let art = LiveIcons.shared.file(path)
            return Art(key: "file:\(path)#\(art.version)", image: { art.image })
        case .window(let window):
            let still = PetalApp.shared.previews.thumbnails[window.id]
            let app = NSRunningApplication(processIdentifier: window.pid).flatMap(AppKey.of) ?? ""
            return Art(key: "\(window.id)#\(still.map { ObjectIdentifier($0).hashValue } ?? 0)", image: { minimized(still, icon: Apps.icon(app)) })
        case .handoff(_, let path):
            let icon = path.map { NSWorkspace.shared.icon(forFile: $0) } ?? NSImage(named: NSImage.applicationIconName)!
            return Art(key: "handoff:\(path ?? "")", image: { icon })
        case .trash:
            if state.ejecting { return Art(key: "eject", image: { eject }) }
            let name = state.trashFull ? NSImage.trashFullName : NSImage.trashEmptyName
            return Art(key: name, image: { NSImage(named: name) ?? NSImage() })
        case .divider:
            return Art(key: "", image: { NSImage() })
        }
    }

    /// An image as pixels for a layer `points` across, exactly as many as it's shown with. An app's icon is drawn from the
    /// art made for 128 points or more: what it has nearest a small dock's size is made for 16 or 18, with less in it.
    static func pixels(_ image: NSImage, points: CGFloat, scale: CGFloat) -> CGImage? {
        let side = max(1, (points * scale).rounded()), from = max(128, side)
        let shape = image.size.width > 0 && image.size.height > 0 ? image.size : CGSize(width: 1, height: 1)
        let fit = from / max(shape.width, shape.height)
        var rect = CGRect(x: 0, y: 0, width: shape.width * fit, height: shape.height * fit)
        guard let art = image.cgImage(forProposedRect: &rect, context: nil, hints: [.interpolation: NSImageInterpolation.high.rawValue]) else { return nil }
        let space = art.colorSpace.flatMap { $0.model == .rgb && $0.supportsOutput ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: Int(side), height: Int(side), bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return art }
        context.interpolationQuality = .high
        let shrink = side / CGFloat(max(art.width, art.height)), size = CGSize(width: CGFloat(art.width) * shrink, height: CGFloat(art.height) * shrink)
        context.draw(art, in: CGRect(x: (side - size.width) / 2, y: (side - size.height) / 2, width: size.width, height: size.height))
        return context.makeImage()
    }

    private static func draw(_ side: CGFloat = 128, _ body: @escaping (CGRect) -> Void) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in body(rect); return true }
    }

    /// An app that isn't on this Mac, and that Petal never had a picture of: "?", as macOS's Dock shows one.
    static let question = draw { rect in
        let tile = rect.insetBy(dx: rect.width * 0.1, dy: rect.height * 0.1)
        NSColor(white: 0.55, alpha: 0.55).setFill()
        NSBezierPath(roundedRect: tile, xRadius: tile.width * 0.23, yRadius: tile.width * 0.23).fill()
        symbol("questionmark", in: tile, of: 0.5, .white)
    }

    /// The Trash while a disk is held over the dock.
    static let eject = draw { rect in symbol("eject.fill", in: rect, of: 0.6, .secondaryLabelColor) }

    private static func symbol(_ name: String, in rect: CGRect, of share: CGFloat, _ color: NSColor) {
        let configuration = NSImage.SymbolConfiguration(pointSize: rect.height * share, weight: .semibold).applying(.init(paletteColors: [color]))
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration) else { return }
        image.draw(in: CGRect(x: rect.midX - image.size.width / 2, y: rect.midY - image.size.height / 2, width: image.size.width, height: image.size.height))
    }

    /// An app Screen Time holds back now: dimmed, with an hourglass.
    private static func held(_ icon: NSImage) -> NSImage {
        draw { rect in
            icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 0.45)
            symbol("hourglass", in: rect, of: 0.4, .white)
        }
    }

    /// A minimized window: a picture of it, with its app's icon in the corner. Without a picture (no Screen Recording), an
    /// empty window.
    private static func minimized(_ still: NSImage?, icon: NSImage) -> NSImage {
        draw { rect in
            let room = rect.insetBy(dx: rect.width * 0.06, dy: rect.height * 0.1)
            let size = still?.size ?? NSSize(width: 4, height: 3)
            let scale = min(room.width / max(1, size.width), room.height / max(1, size.height))
            let window = CGRect(x: rect.midX - size.width * scale / 2, y: rect.midY - size.height * scale / 2, width: size.width * scale, height: size.height * scale)
            let shape = NSBezierPath(roundedRect: window, xRadius: 5, yRadius: 5)
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            if let still { still.draw(in: window) } else {
                NSColor(white: 0.93, alpha: 1).setFill()
                window.fill()
                NSColor(white: 0.8, alpha: 1).setFill()
                CGRect(x: window.minX, y: window.maxY - window.height * 0.18, width: window.width, height: window.height * 0.18).fill()
            }
            NSGraphicsContext.restoreGraphicsState()
            NSColor.black.withAlphaComponent(0.2).setStroke()
            shape.lineWidth = 0.5
            shape.stroke()
            let mark = rect.width * 0.42
            icon.draw(in: CGRect(x: rect.maxX - mark, y: rect.minY, width: mark, height: mark))
        }
    }

    private static var badges: [String: CGImage] = [:]

    /// A badge as macOS's Dock draws one: white on red.
    static func badge(_ text: String, icon: CGFloat, scale: CGFloat) -> (image: CGImage, size: CGSize)? {
        let height = (icon * 0.4).rounded()
        let font = NSFont.systemFont(ofSize: height * 0.72, weight: .regular)
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingMiddle
        let words = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: NSColor.white, .paragraphStyle: style])
        let measured = words.size()
        let width = min(icon * 1.05, max(height, ceil(measured.width) + height * 0.5))
        let size = CGSize(width: width, height: height)
        let key = "\(text):\(height):\(scale)"
        if let known = badges[key] { return (known, size) }
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int((width * scale).rounded(.up)), pixelsHigh: Int((height * scale).rounded(.up)),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        Tile.badgeColor.setFill()
        NSBezierPath(roundedRect: CGRect(origin: .zero, size: size), xRadius: height / 2, yRadius: height / 2).fill()
        let room = min(measured.width, width - height * 0.4)
        words.draw(in: CGRect(x: (width - room) / 2, y: (height - measured.height) / 2, width: ceil(room) + 1, height: measured.height))
        NSGraphicsContext.restoreGraphicsState()
        guard let image = rep.cgImage else { return nil }
        if badges.count > 60 { badges = [:] }
        badges[key] = image
        return (image, size)
    }
}
