import AppKit
import QuartzCore
import SwiftUI

/// `Petal --bench-dock`'s magnification step: the real dock (a `DockPanel` that's never shown, on the main screen's
/// place) with the pointer made up and held over its middle app, the magnifier stepped frame by frame as its display
/// link would, and what a person would see read back: how much the icon under the pointer grew, whether it's still
/// under the pointer, whether the glass, the icons and Petal's own buttons moved together, and whether everything grown
/// fits in what the panel draws. At the bottom, left and right, magnification on from the start and switched on while
/// the dock shows. Each case one line, "ok" or "FAIL"; the number of failures is returned.
@MainActor
enum DockMagnifyCheck {
    static func run(app: PetalApp, apps: [String], installed: [String] = [], folder: String?) -> Int {
        guard let screen = Screens.main else {
            print("magnification: no screen to lay the dock out for")
            return 1
        }
        print("magnification:")
        let was = (position: app.config.position, on: app.config.bool("magnification"), amount: app.config.number("magnificationAmount"))
        var failures = 0
        for position in ["bottom", "left", "right"] {
            for late in [false, true] {
                failures += drive(app: app, apps: apps, screen: screen, position: position, late: late, folder: folder)
            }
        }
        // One app, and so many (up to 60) that the icons shrink to fit along the screen's edge.
        let many = Array((apps + installed.filter { !apps.contains($0) }).prefix(60))
        for (list, label) in [(Array(apps.prefix(1)), "1 app"), (many, "\(many.count) apps")] where !list.isEmpty {
            failures += drive(app: app, apps: list, screen: screen, position: "bottom", late: false, folder: nil, label: label)
        }
        app.config.setDock("position", was.position)
        app.config.set("magnification", was.on)
        app.config.set("magnificationAmount", was.amount)
        return failures
    }

    /// Lays the panel out and draws it, as a frame would.
    private static func draw(_ panel: DockPanel, _ screen: NSScreen) {
        panel.place(on: screen)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        CATransaction.flush()
        RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }

    private static func drive(app: PetalApp, apps: [String], screen: NSScreen, position: String, late: Bool, folder: String?, label: String? = nil) -> Int {
        let name = "\(position), \(late ? "switched on" : "on from the start")" + (label.map { ", \($0)" } ?? "")
        let amount: CGFloat = 0.5
        app.config.setDock("position", position)
        app.config.set("magnificationAmount", Double(amount))
        app.config.set("magnification", !late)
        let panel = DockPanel()
        defer { panel.close() }
        let dock = panel.dock
        dock.desktop = 1
        panel.place(on: screen)
        dock.picture(ScreenDock.made(apps, every: 2), own: ["claude", "add"], length: dock.place.length)
        for _ in 0..<3 { draw(panel, screen) }
        if late {
            app.config.set("magnification", true)
            for _ in 0..<3 { draw(panel, screen) }
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        draw(panel, screen)
        var problems: [String] = []
        let items = dock.items
        let middle = items[items.count / 2].id
        guard let slot = panel.screenFrame(of: middle), let strip = dock.strip else {
            print("  FAIL \(name): the middle app has no frame")
            return 1
        }
        let vertical = position != "bottom"
        // A little past the icon's centre, as a pointer usually is.
        let mouse = CGPoint(x: slot.midX + (vertical ? 0 : slot.width * 0.2), y: slot.midY - (vertical ? slot.height * 0.2 : 0))
        let rest = shown(dock)
        for _ in 0..<60 {
            dock.magnifier.advance(mouse: mouse, dt: 1.0 / 120)
            draw(panel, screen)
        }
        let grown = shown(dock)
        let magnifier = dock.magnifier
        if magnifier.state.strength < 0.95 { problems.append(String(format: "strength %.2f", magnifier.state.strength)) }
        // The icon under the pointer: grown by the amount set, and still under the pointer.
        let effect = magnifier.effect(middle)
        if abs(effect.scale - (1 + amount)) > 0.05 { problems.append(String(format: "its scale %.2f", effect.scale)) }
        let point = panel.local(mouse)
        if let drawn = grown[middle] {
            let along = vertical ? drawn.height : drawn.width
            let was = vertical ? (rest[middle]?.height ?? 0) : (rest[middle]?.width ?? 0)
            if was == 0 || abs(along / was - (1 + amount)) > 0.05 { problems.append(String(format: "drawn %.0f → %.0f", was, along)) }
            if !drawn.insetBy(dx: -4, dy: -4).contains(point) { problems.append("not under the pointer") }
        } else {
            problems.append("not drawn")
        }
        // The order along the dock holds, nothing overlaps, and Petal's own buttons move with the icons.
        let order = (dock.own + dock.slots.filter { $0.kind != .divider }.map(\.id)).filter { grown[$0] != nil }
        for (a, b) in zip(order, order.dropFirst()) {
            guard let first = grown[a], let second = grown[b] else { continue }
            let gap = vertical ? second.minY - first.maxY : second.minX - first.maxX
            if gap < -1 { problems.append(String(format: "%@ over %@ by %.0f", short(a), short(b), -gap)) }
        }
        // All of it inside what the panel draws, and on the glass grown to hold it.
        let bounds = CGRect(origin: .zero, size: panel.frame.size)
        let glass = magnifier.stretched(dock.layout.glass)
        for (id, rect) in grown {
            if !bounds.insetBy(dx: -0.5, dy: -0.5).contains(rect) { problems.append("\(short(id)) outside the panel") }
            if vertical ? rect.minY < glass.minY - 1 || rect.maxY > glass.maxY + 1 : rect.minX < glass.minX - 1 || rect.maxX > glass.maxX + 1 {
                problems.append("\(short(id)) past the glass")
            }
        }
        // Tooltips, previews and stacks sit beyond the grown icons.
        let edge = panel.popupEdge
        let beyond: CGFloat = switch position {
        case "left": edge.maxX - panel.frame.minX
        case "right": edge.minX - panel.frame.minX
        default: panel.frame.maxY - edge.maxY
        }
        for (id, rect) in grown {
            let over = switch position { case "left": rect.maxX - beyond; case "right": beyond - rect.minX; default: beyond - rect.minY }
            if over > 0.5 { problems.append(String(format: "%@ under the tooltips by %.0f", short(id), over)); break }
        }
        let stretch = magnifier.glassStretch.scale
        // (By how far its ends move: a long dock's glass stretches by the same points, so less in proportion.)
        let length = vertical ? dock.layout.glass.height : dock.layout.glass.width
        if (stretch - 1) * length < (vertical ? slot.height : slot.width) * amount * 0.5 { problems.append(String(format: "glass ×%.2f", stretch)) }
        if let folder { write(dock, folder: folder, name: "magnified-\(position)\(late ? "-late" : "")") }
        // Across three icons, near the grown icons' outer end and across their middle: a click goes to the icon drawn
        // under the pointer.
        if let base = dock.layout.slots[middle] {
            let index = items.firstIndex { $0.id == middle } ?? 0
            let from = (vertical ? base.minY : base.minX) - (vertical ? base.height : base.width)
            var wrong: [String] = []
            var taken = 0
            let thick = vertical ? base.width : base.height
            // How far in from the bar's edge on the screen's side: near a grown icon's far end, and the bar's middle.
            let outer = (thick - dock.icon) / 2 + dock.icon * (1 + amount) * 0.93
            for depth in [outer, thick / 2] {
                for step in 0..<30 {
                    // (Off the exact edges between slots, where either side is right.)
                    let along = from + (CGFloat(step) + 0.37) * (vertical ? base.height : base.width) / 10
                    let across: CGFloat = switch position {
                    case "left": base.minX + depth
                    case "right": base.maxX - depth
                    default: base.maxY - depth
                    }
                    let point = vertical ? CGPoint(x: across, y: along) : CGPoint(x: along, y: across)
                    let onScreen = CGPoint(x: panel.frame.minX + point.x, y: panel.frame.maxY - point.y)
                    for _ in 0..<20 {   // (the pointer's easing settles in well under that)
                        dock.magnifier.advance(mouse: onScreen, dt: 1.0 / 120)
                        draw(panel, screen)
                    }
                    let now = shown(dock)
                    let under = items[max(0, index - 2)...min(items.count - 1, index + 2)].map(\.id).first { now[$0]?.contains(point) ?? false }
                    let reached = strip.slot(at: point)
                    if reached != nil { taken += 1 }
                    if let under, reached != under { wrong.append("\(short(under)) → \(reached.map(short) ?? "nothing")") }
                }
            }
            if taken == 0 { problems.append("no click reached an app") }
            if !wrong.isEmpty { problems.append("clicks: " + wrong.prefix(3).joined(separator: ", ") + " (\(wrong.count) of 60)") }
        }
        // The pointer leaves: everything goes back to where it was.
        let away = CGPoint(x: screen.frame.midX, y: screen.frame.midY)
        for _ in 0..<90 {
            dock.magnifier.advance(mouse: away, dt: 1.0 / 120)
            draw(panel, screen)
        }
        if magnifier.state.strength != 0 { problems.append(String(format: "never settled (%.4f)", magnifier.state.strength)) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        draw(panel, screen)
        let after = shown(dock)
        for (id, rect) in rest where after[id].map({ abs($0.midX - rect.midX) > 0.5 || abs($0.midY - rect.midY) > 0.5 || abs($0.width - rect.width) > 1 }) ?? true {
            problems.append("\(short(id)) not back (\(rect) at rest, \(after[id].map { "\($0)" } ?? "gone") now)")
            break
        }
        if !problems.isEmpty { print("    glass \(dock.layout.glass), pointer \(point), panel \(panel.frame)") }
        print(String(format: "  %@ %@ (icons %.0f pt): ×%.2f, glass ×%.2f%@", problems.isEmpty ? "ok  " : "FAIL", name, dock.icon, effect.scale, stretch,
                     problems.isEmpty ? "" : "; " + problems.joined(separator: ", ")))
        return problems.isEmpty ? 0 : 1
    }

    /// Where everything is drawn now, panel coordinates with the origin at its top left: the icons from their layers,
    /// Petal's own buttons from their place and the magnifier's transform for them.
    private static func shown(_ dock: ScreenDock) -> [String: CGRect] {
        var rects: [String: CGRect] = [:]
        for slot in dock.slots where slot.kind != .divider { rects[slot.id] = dock.strip?.drawnRect(of: slot.id) }
        let vertical = dock.vertical, icon = dock.icon
        for id in dock.own {
            guard let slot = dock.layout.slots[id] else { continue }
            let effect = dock.magnifier.effect(id), anchor = dock.magnifier.anchor
            let at = CGPoint(x: slot.minX + slot.width * anchor.x, y: slot.minY + slot.height * anchor.y)
            let drawn = CGRect(x: slot.midX - icon / 2, y: slot.midY - icon / 2, width: icon, height: icon)
            rects[id] = CGRect(x: at.x + (drawn.minX - at.x) * effect.scale + (vertical ? 0 : effect.shift),
                               y: at.y + (drawn.minY - at.y) * effect.scale + (vertical ? effect.shift : 0),
                               width: drawn.width * effect.scale, height: drawn.height * effect.scale)
        }
        return rects
    }

    private static func short(_ id: String) -> String { id.split(separator: ".").last.map(String.init) ?? id }

    /// The icons as they're drawn, as a PNG (without the glass).
    static func write(_ dock: ScreenDock, folder: String, name: String) {
        try? FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        guard let picture = AppStripView.picture(of: dock) else { return }
        let image = NSImage(size: picture.size, flipped: false) { rect in
            NSColor(white: 0.2, alpha: 1).setFill()
            rect.fill()
            picture.draw(in: rect)
            return true
        }
        let path = (folder as NSString).appendingPathComponent("\(name).png")
        guard let data = image.tiffRepresentation, let rep = NSBitmapImageRep(data: data) else { return }
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        print("  " + path)
    }
}
