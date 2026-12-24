import CoreGraphics
import Foundation

/// The dock's measurements, as macOS's Dock has them (measured on macOS 27.3 through Accessibility and from its
/// pictures): the same apps at the same size land on the same points, so the menus, stacks and Mission Control bar of
/// macOS's own Dock, hidden behind Petal's, line up with Petal's icons (NativeDock.swift). Pure, checked by
/// checks/DockMirrorCheck.swift.
struct DockMetrics: Equatable {
    /// An icon's size.
    let tile: CGFloat
    /// One slot along the dock.
    let pitch: CGFloat
    /// The bar, across.
    let thickness: CGFloat
    /// The bar past its first and last slot.
    let side: CGFloat
    /// The slot of the line between two parts of the dock.
    var divider: CGFloat { pitch * 0.45 }
    /// The bar's corners.
    var radius: CGFloat { thickness / 3 }
    /// A running app's dot, and how far its middle sits from the bar's edge on the screen's side.
    static let dot: CGFloat = 4
    static let dotInset: CGFloat = 6
    /// The bar's distance from the screen's edge.
    static let gap: CGFloat = 5
    /// What the dock keeps free of the screen's edge it runs along, both ends together.
    static let margins: CGFloat = 80
    /// The smallest and largest icons macOS's Dock has.
    static let smallest: CGFloat = 16
    static let largest: CGFloat = 128

    /// `padding`: the person's own space around each icon (`iconPadding`), or macOS's when negative.
    init(tile: CGFloat, padding: CGFloat = -1) {
        self.tile = tile
        if padding >= 0 {
            pitch = tile + padding * 2
            thickness = pitch + 8
            side = 4
        } else if tile < 48 {
            pitch = tile + 2
            thickness = tile + 14
            side = tile < 31 ? 6 : 3
        } else {
            pitch = tile + 4
            thickness = tile + 20
            side = 8
        }
    }

    /// The icons' size in a dock of `count` slots (its lines counted as slots, as macOS's Dock counts them) along an
    /// edge `length` long: the size asked for, or what fits.
    static func fitted(_ wanted: CGFloat, count: Int, length: CGFloat, padding: CGFloat = -1) -> CGFloat {
        let wanted = min(largest, max(smallest, wanted))
        guard count > 0 else { return wanted }
        let room = (length - margins) / CGFloat(count)
        guard DockMetrics(tile: wanted, padding: padding).pitch > room else { return wanted }
        if padding >= 0 { return max(smallest, room - padding * 2) }
        let large = room - 4
        return max(smallest, large >= 48 ? large : min(47.99, room - 2))
    }

    /// What a slot is, for laying it out.
    enum Slot: Equatable { case tile, divider }

    func length(_ slot: Slot) -> CGFloat { slot == .tile ? pitch : divider }

    /// Every slot's start and length along the dock, from the first slot's start.
    func lay(_ slots: [Slot]) -> (spans: [(start: CGFloat, length: CGFloat)], length: CGFloat) {
        var at: CGFloat = 0
        let spans = slots.map { slot -> (start: CGFloat, length: CGFloat) in
            let length = length(slot)
            defer { at += length }
            return (at, length)
        }
        return (spans, at)
    }

    /// How far off the middle of the screen's edge Petal's bar sits, so that its Finder is where macOS's Dock has it:
    /// that Dock is `apple` long and centred; Petal's has `before` more ahead of Finder (its own buttons, when the
    /// person has them) and is `whole` long in all. Kept on the screen: `length` is the edge's.
    static func shift(apple: CGFloat, before: CGFloat, whole: CGFloat, length: CGFloat) -> CGFloat {
        let wanted = (whole - apple) / 2 - before
        let most = max(0, (length - whole) / 2 - 4)
        return min(most, max(-most, wanted))
    }
}

/// Where everything in a dock is in its panel (top-left origin), worked out from numbers alone: nothing is measured, so
/// the glass, the icons, the clicks and macOS's own Dock behind them always agree. Petal's own buttons, when the person
/// has them, sit ahead of Finder past a line of their own; from Finder to the Trash the row is macOS's Dock's exactly.
struct DockLayout: Equatable {
    /// One place in the row: something in the dock, a line between two parts, or the room kept for what's being
    /// dragged there.
    enum Cell: Equatable {
        case tile(String), divider(String), gap

        var slot: DockMetrics.Slot { if case .divider = self { .divider } else { .tile } }
        var id: String? {
            switch self {
            case .tile(let id), .divider(let id): id
            case .gap: nil
            }
        }
    }

    /// The line after Petal's own buttons.
    static let ownDivider = "divider:petal"

    private(set) var metrics = DockMetrics(tile: 48)
    private(set) var position = "bottom"
    private(set) var panel = CGSize.zero
    private(set) var glass = CGRect.zero
    private(set) var slots: [String: CGRect] = [:]
    /// Every cell of the row in order, with where it starts along the dock (panel coordinates).
    private(set) var cells: [Cell] = []
    private(set) var starts: [CGFloat] = []
    /// The room between the glass and the screen's edge.
    private(set) var gap = DockMetrics.gap

    var vertical: Bool { position != "bottom" }

    init() {}

    /// `missing`: what macOS's Dock has at its end that this row doesn't (the Trash, turned off here).
    init(metrics: DockMetrics, position: String, panel: CGSize, gap: CGFloat, own: [String], cells: [Cell], missing: [DockMetrics.Slot] = []) {
        self.metrics = metrics
        self.position = position
        self.panel = panel
        self.gap = gap
        let vertical = position != "bottom"
        let length = vertical ? panel.height : panel.width
        let row = metrics.lay(cells.map(\.slot))
        let before = own.isEmpty ? 0 : CGFloat(own.count) * metrics.pitch + metrics.divider
        let whole = before + row.length + metrics.side * 2
        let apple = row.length + metrics.lay(missing).length + metrics.side * 2
        let start = (length - whole) / 2 + DockMetrics.shift(apple: apple, before: before, whole: whole, length: length)
        let across: CGFloat = switch position {
        case "left": gap
        case "right": panel.width - gap - metrics.thickness
        default: panel.height - gap - metrics.thickness
        }
        func rect(_ at: CGFloat, _ size: CGFloat) -> CGRect {
            vertical ? CGRect(x: across, y: at, width: metrics.thickness, height: size) : CGRect(x: at, y: across, width: size, height: metrics.thickness)
        }
        glass = rect(start, whole)
        var at = start + metrics.side
        for id in own {
            slots[id] = rect(at, metrics.pitch)
            at += metrics.pitch
        }
        if !own.isEmpty {
            slots[Self.ownDivider] = rect(at, metrics.divider)
            at += metrics.divider
        }
        self.cells = cells
        starts = row.spans.map { at + $0.start }
        for (index, cell) in cells.enumerated() {
            if let id = cell.id { slots[id] = rect(starts[index], row.spans[index].length) }
        }
    }

    /// The size of icons that fits: the one asked for, or smaller as macOS's Dock makes them (`DockMetrics.fitted`,
    /// counting what only macOS's Dock has too, so both come to the same size) and so that Petal's own buttons fit as well:
    /// they sit ahead of a row centred as macOS's Dock is, so as much is left free past its other end.
    static func tile(_ wanted: CGFloat, padding: CGFloat, own: Int, cells: Int, missing: Int, length: CGFloat) -> CGFloat {
        let size = DockMetrics.fitted(wanted, count: cells + missing, length: length, padding: padding)
        guard own > 0 else { return size }
        return min(size, DockMetrics.fitted(wanted, count: cells + missing + (own + 1) * 2, length: length, padding: padding))
    }

    /// The size macOS's Dock is asked for, for its icons to be `tile` too: `wanted` itself where it shrinks them to that
    /// on its own (so that what it says of its size stays the person's), else `tile`.
    static func asked(_ wanted: CGFloat, tile: CGFloat, cells: Int, length: CGFloat) -> CGFloat {
        abs(DockMetrics.fitted(wanted, count: cells, length: length) - tile) < 0.01 ? wanted : tile
    }

    /// Where a point along the dock would put something let go there, among cells `first` to `last` (both may be
    /// taken): the cell whose room it's over.
    func index(at along: CGFloat, from first: Int, through last: Int) -> Int {
        guard first < last else { return first }
        let origin = first < starts.count ? starts[first] : (starts.last.map { $0 + metrics.pitch } ?? 0)
        return min(last, max(first, first + Int(((along - origin) / metrics.pitch).rounded(.down))))
    }

    /// Along the dock, of a point in the panel.
    func along(_ point: CGPoint) -> CGFloat { vertical ? point.y : point.x }
}
