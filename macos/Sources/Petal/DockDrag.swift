import AppKit
import QuartzCore
import SwiftUI

/// Dragging in the dock, as macOS's Dock has it: an app, a folder or a file lifted off it follows the pointer while the
/// rest makes room where it would land; taken well off the dock it says "Remove", and let go there it's gone, with a
/// moment to put it back; let go anywhere it doesn't fit, it flies back. What's dragged in from elsewhere opens room for
/// itself too, or goes into the app, the folder or the Trash it's held over. One for each dock's strip.
@MainActor
final class DockDrag {
    private unowned let strip: AppStripView
    private var dock: ScreenDock? { strip.dock }
    private var app: PetalApp { PetalApp.shared }
    private var config: Config { app.config }

    init(strip: AppStripView) { self.strip = strip }

    // MARK: Lifted off the dock

    private struct Lifted {
        let slot: DockSlot
        /// Its place in the row, and whether it's the dock's own (removed when it's let go outside) or only running or used
        /// lately.
        let home: Int
        let kept: Bool
        /// From the pointer to the icon's middle.
        let grab: CGSize
    }
    private var held: Lifted?
    /// Something follows the pointer now.
    var lifting: Bool { held != nil }
    private lazy var ghost = DockGhost()

    /// Lifts `slot` off the dock (Finder, a window, the Trash stay where they are: false).
    func lift(_ slot: DockSlot, at point: CGPoint, picture: Tile) -> Bool {
        guard let dock, let panel = dock.panel, let home = dock.slots.firstIndex(where: { $0.id == slot.id }), let frame = panel.screenFrame(of: slot.id) else { return false }
        let kept: Bool
        switch slot.kind {
        case .app(let item) where item.id != DockUpgrade.finder: kept = item.pinned
        case .folder, .file: kept = true
        default: return false
        }
        app.popups.closeAll()
        app.previews.hover(nil, in: dock)
        app.tooltips.hide()
        PutBack.shared.close()
        let middle = CGPoint(x: frame.midX, y: frame.midY)
        held = Lifted(slot: slot, home: home, kept: kept, grab: CGSize(width: middle.x - point.x, height: middle.y - point.y))
        ghost.show(picture.image, size: dock.icon, at: middle)
        dock.drag(lifted: slot.id, room: home)
        // Escape puts it back, the pointer moving or not. (The keyboard is another app's: asked, not told.)
        let look = Timer(timeInterval: 0.05, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.lifting else { return timer.invalidate() }
                if CGEventSource.keyState(.combinedSessionState, key: 53) { self.flyBack() }
            }
        }
        RunLoop.main.add(look, forMode: .common)
        return true
    }

    func moved(to point: CGPoint) {
        guard let held, let dock, let panel = dock.panel else { return }
        ghost.move(to: CGPoint(x: point.x + held.grab.width, y: point.y + held.grab.height))
        let out = DockRules.isOut(inward: panel.inward(of: point), slot: dock.layout.metrics.pitch)
        ghost.say(out && held.kept ? DockWords.remove : nil)
        dock.drag(lifted: held.slot.id, room: out ? nil : place(for: held, at: point))
    }

    /// Where it would land: among the dock's own apps, or among the folders and files; one only running or used lately,
    /// back where it is until it's over them.
    private func place(for held: Lifted, at point: CGPoint) -> Int {
        guard let dock, let panel = dock.panel else { return held.home }
        let folder = held.slot.path != nil
        let range = DockRules.room(places(without: held.slot.id), folder: folder)
        let along = dock.layout.along(panel.local(point))
        // (Its own part starts at the line, or, with none drawn, at the first of the others there.)
        let extra = dock.slots.first { $0.id != held.slot.id && $0.item?.pinned == false }?.id
        if !held.kept, let part = dock.layout.slots[DockSlot.recents.id] ?? extra.flatMap({ dock.layout.slots[$0] }),
           along > (dock.vertical ? part.minY : part.minX) { return held.home }
        return dock.layout.index(at: along, from: range.lowerBound, through: range.upperBound)
    }

    func letGo(at point: CGPoint) {
        guard let held, let dock, let panel = dock.panel else { return }
        moved(to: point)
        guard self.held != nil else { return }
        guard !DockRules.isOut(inward: panel.inward(of: point), slot: dock.layout.metrics.pitch) else {
            return held.kept ? remove(held, from: dock) : flyBack()
        }
        guard let room = dock.room else { return flyBack() }
        self.held = nil
        if room != held.home { keep([held.slot], at: room, of: dock.slots.filter { $0.id != held.slot.id }) }   // (one only running, moved among the dock's own, is kept)
        land(at: dock.room ?? room, in: dock)
    }

    /// The button came up without the strip hearing where: nothing of it is left standing.
    func released() { if held != nil { flyBack() } }

    private func flyBack() {
        guard let held, let dock else { return }
        self.held = nil
        dock.drag(lifted: held.slot.id, room: held.home)
        land(at: held.home, in: dock)
    }

    /// The icon goes to its place, and is in the row again as it gets there.
    private func land(at room: Int, in dock: ScreenDock) {
        guard let panel = dock.panel, room < dock.layout.starts.count else {
            ghost.hide()
            return dock.drag(lifted: nil, room: nil)
        }
        let glass = panel.glassFrame, middle = dock.layout.starts[room] + dock.layout.metrics.pitch / 2
        let target = dock.vertical ? CGPoint(x: glass.midX, y: panel.frame.maxY - middle) : CGPoint(x: panel.frame.minX + middle, y: glass.midY)
        ghost.fly(to: target) { [weak self, weak dock] in
            guard let self, !self.lifting else { return }
            dock?.drag(lifted: nil, room: nil)
            // (Drawn in the row before the one that flew goes, so it never blinks.)
            self.strip.layoutSubtreeIfNeeded()
            DispatchQueue.main.async { MainActor.assumeIsolated { if !self.lifting { self.ghost.hide() } } }
        }
    }

    /// Saves the dock with `new`, in order, at `room` of `row`.
    private func keep(_ new: [DockSlot], at room: Int, of row: [DockSlot]) {
        let ids = Set(new.map(\.id)), next = row.dropFirst(room).first { !ids.contains($0.id) }, last = row.prefix(room).last { !ids.contains($0.id) }
        let paths = new.compactMap(\.path), apps = new.filter { $0.path == nil }.map(\.id)
        if !paths.isEmpty {
            // (A default folder kept by another name than it shows by: known by what it shows.)
            config.set("stackFolders", DockRules.placed(paths, before: next?.path, after: last?.path, in: app.docks.keeps))
            DockDrops.showKept()
        }
        if !apps.isEmpty {
            func own(_ slot: DockSlot?) -> String? { slot?.item?.pinned == true && slot?.id != DockUpgrade.finder ? slot?.id : nil }
            config.setApps(DockRules.placed(apps, before: own(next), after: own(last), in: config.apps))
        }
        app.docks.refresh(quick: true)
    }

    /// Off the dock, with a moment to change one's mind.
    private func remove(_ held: Lifted, from dock: ScreenDock) {
        self.held = nil
        let folder = held.slot.path != nil, was = folder ? config.strings("stackFolders") : config.apps
        let place = dock.panel?.glassFrame
        ghost.vanish()
        Removal.take(held.slot)
        let left = folder ? config.strings("stackFolders") : config.apps, gone = was.filter { !left.contains($0) }
        dock.drag(lifted: nil, room: nil)
        app.docks.refresh(quick: true)
        guard let place, let panel = dock.panel else { return }
        let start = held.home < dock.layout.starts.count ? dock.layout.starts[held.home] : dock.vertical ? dock.layout.glass.midY : dock.layout.glass.midX
        let over = dock.vertical ? CGRect(x: place.minX, y: panel.frame.maxY - start - 1, width: place.width, height: 2) : CGRect(x: panel.frame.minX + start, y: place.minY, width: 2, height: place.height)
        PutBack.shared.show(DockWords.name(held.slot), over: over, dock: panel) { [config] in
            // (Into the dock as it is by then: what was changed meanwhile stays.)
            let now = folder ? config.strings("stackFolders") : config.apps, back = DockRules.putBack(gone, as: was, into: now)
            if folder { config.set("stackFolders", back) } else { config.setApps(back) }
        }
    }

    private func places(without id: String?) -> [DockRules.Place] {
        (dock?.slots ?? []).filter { $0.id != id }.map { slot in
            switch slot.kind {
            case .app(let item): item.id == DockUpgrade.finder ? .finder : item.pinned ? .own : .extra
            case .divider: .line
            case .folder, .file: .kept
            default: .other
            }
        }
    }

    // MARK: Dragged in from elsewhere

    /// The icon what's dragged would go into now, the one it's over (which opens when it's held there), and whether it
    /// holds a disk (the Trash ejects it then).
    private(set) var over: String?
    private var under: String?
    private(set) var ejecting = false
    /// One of Petal's own buttons takes what's over it itself (a file for Petal AI).
    private weak var button: SlotMouse.MouseView?
    /// What was dropped is being looked at: its room stays open until it's in.
    private var adding = false

    var springs: Bool { under != nil }

    func over(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard let dock, let panel = dock.panel else { return [] }
        let own = panel.hosting.superview.flatMap { panel.hosting.hitTest($0.convert(sender.draggingLocation, from: nil)) } as? SlotMouse.MouseView
        if own !== button {
            button?.draggingExited(sender)
            button = own
            if let own { set(nil, under: nil, room: nil); return own.draggingEntered(sender) }
        } else if let own { return own.draggingUpdated(sender) }

        let point = strip.convert(sender.draggingLocation, from: nil)
        let along = dock.layout.along(CGPoint(x: point.x, y: strip.bounds.height - point.y))
        let slot = strip.tile(at: point)?.slot
        let allowed = sender.draggingSourceOperationMask
        func one(of wanted: [NSDragOperation]) -> NSDragOperation { wanted.first { allowed.contains($0) } ?? (allowed.isEmpty ? [] : .generic) }

        // A note (Petal Notes) goes to any app.
        if sender.draggingPasteboard.types?.contains(.petalNote) == true {
            let app = slot?.item.flatMap { $0.missing || Sites.isWeb($0.id) ? nil : $0.id }
            set(app, under: nil, room: nil)
            return app == nil ? [] : one(of: [.copy])
        }
        let urls = DockDrops.urls(sender), items = DockDrops.items(urls)
        guard !items.isEmpty else { set(nil, under: nil, room: nil); return [] }
        let files = urls.allSatisfy(\.isFileURL)
        let disks = files && DockDrops.areDisks(urls)
        if disks != ejecting {
            ejecting = disks
            strip.targetChanged()
        }
        // Over the middle of what takes it: into that.
        if let slot, let rect = dock.layout.slots[slot.id] {
            let low = dock.vertical ? rect.minY : rect.minX, length = dock.vertical ? rect.height : rect.width
            let onto = DockRules.onto(Double((along - low) / max(1, length)))
            switch slot.kind {
            case .trash where files:
                set(slot.id, under: nil, room: nil)
                return disks ? one(of: [.generic]) : one(of: [.delete, .move, .generic])
            case .folder(let path) where files && onto && !disks:
                set(slot.id, under: slot.id, room: nil)
                return one(of: DockDrops.copies(urls, into: Stacks.url(path)) ? [.copy] : [.move, .generic, .copy])
            case .app(let item) where onto && !item.missing && !Sites.isWeb(item.id):
                if files, config.bool("dropToOpen"), DockDrops.accepts(item.id, urls) {
                    set(slot.id, under: slot.id, room: nil)
                    return one(of: [.generic, .copy])
                }
                if files, !items.contains(where: { if case .app = $0 { true } else { false } }) {
                    set(nil, under: slot.id, room: nil)   // held there, the app comes forward all the same
                    return []
                }
            default: break
            }
        }
        // Between what's there: room for it, where the dock keeps its kind.
        let folder = !items.contains { switch $0 { case .app, .site: true; default: false } }
        let range = DockRules.room(places(without: nil), folder: folder)
        let first = range.lowerBound < dock.layout.starts.count ? dock.layout.starts[range.lowerBound] : (dock.vertical ? dock.layout.glass.maxY : dock.layout.glass.maxX)
        guard !folder || along > first - dock.layout.metrics.pitch else { set(nil, under: nil, room: nil); return [] }
        set(nil, under: nil, room: dock.layout.index(at: along, from: range.lowerBound, through: range.upperBound))
        return one(of: [.copy, .link, .generic])
    }

    private func set(_ over: String?, under: String?, room: Int?) {
        self.under = under
        if over != self.over {
            self.over = over
            strip.targetChanged()
        }
        if !lifting, !adding { dock?.drag(lifted: nil, room: room) }
    }

    func left(_ sender: NSDraggingInfo?) {
        button?.draggingExited(sender)
        button = nil
        if ejecting { ejecting = false; strip.targetChanged() }
        set(nil, under: nil, room: nil)
    }

    /// Held over an app or a folder: the app comes forward (or opens), the folder opens in Finder.
    func springLoaded() {
        guard let under, let slot = dock?.slot(under) else { return }
        switch slot.kind {
        case .app(let item): app.docks.activate(item)
        case .folder(let path): NSWorkspace.shared.open(Stacks.url(path))
        default: break
        }
    }

    func dropped(_ sender: NSDraggingInfo) -> Bool {
        let operation = over(sender)
        if let button {
            self.button = nil
            return button.performDragOperation(sender)
        }
        guard let dock, !operation.isEmpty else { left(sender); return false }
        let target = over.flatMap { dock.slot($0) }, room = dock.room
        if let target, let note = sender.draggingPasteboard.data(forType: .petalNote).map({ String(decoding: $0, as: UTF8.self) }) {
            left(sender)
            app.paper.use(note, in: target.id)
            return true
        }
        let urls = DockDrops.urls(sender)
        switch target?.kind {
        case .trash: DockDrops.discard(urls)
        case .folder(let path): DockDrops.put(urls, into: Stacks.url(path), copying: operation == .copy)
        case .app(let item): app.docks.launch(item.id, files: urls)
        default:
            guard let room else { left(sender); return false }
            // Its room stays open until what it is has been read and it's in the dock.
            adding = true
            DockDrops.look(DockDrops.items(urls)) { [weak self, weak dock] found in
                guard let self else { return }
                self.adding = false
                if let dock { self.keep(found, at: room, of: dock.slots) }
                if !self.lifting { dock?.drag(lifted: nil, room: nil) }
            }
        }
        left(sender)
        return true
    }
}

/// Taking something out of the dock, however it's asked: off by dragging, or from its menu.
@MainActor
enum Removal {
    static func take(_ slot: DockSlot) {
        let config = PetalApp.shared.config
        if let path = slot.path {
            config.set("stackFolders", config.strings("stackFolders").filter { $0 != path && !($0 == Stacks.screenshots && path == Stacks.screenshotsFolder) })
        } else { config.removeApp(slot.id) }
    }
}

// MARK: - What follows the pointer

/// The icon lifted off the dock, in a window of its own over everything, with "Remove" above it once it's off the dock.
@MainActor
private final class DockGhost {
    private let panel: NSPanel = {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) + 2)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        return panel
    }()
    private let picture = CALayer()
    private let glass = NSGlassEffectView()
    private let label = NSTextField(labelWithString: "")
    private var made = false
    /// Counts what it carries, so an animation that ends late never hides the next.
    private var carrying = 0

    /// The window around the icon: room for the word above it.
    private static let room = CGSize(width: 260, height: 260)

    private func make() {
        made = true
        let content = NSView(frame: CGRect(origin: .zero, size: Self.room))
        content.wantsLayer = true
        picture.contentsGravity = .resizeAspect
        picture.delegate = NoActions.shared
        content.layer?.addSublayer(picture)
        label.font = .systemFont(ofSize: TextSize.callout, weight: .medium)
        label.textColor = .labelColor
        let inside = NSView()
        inside.addSubview(label)
        glass.contentView = inside
        glass.isHidden = true
        content.addSubview(glass)
        panel.contentView = content
    }

    func show(_ image: CGImage?, size: CGFloat, at middle: CGPoint) {
        if !made { make() }
        carrying += 1
        picture.removeAllAnimations()
        picture.contents = image
        picture.opacity = 1
        picture.contentsScale = panel.backingScaleFactor
        picture.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        picture.position = CGPoint(x: Self.room.width / 2, y: Self.room.height / 2)
        glass.isHidden = true
        move(to: middle)
        panel.alphaValue = 1
        if !Headless.on { panel.orderFrontRegardless() }   // (a check's is never shown)
    }

    func move(to middle: CGPoint) {
        panel.setFrame(CGRect(x: middle.x - Self.room.width / 2, y: middle.y - Self.room.height / 2, width: Self.room.width, height: Self.room.height), display: false)
    }

    func say(_ text: String?) {
        guard (text == nil) != glass.isHidden || label.stringValue != text ?? label.stringValue else { return }
        glass.isHidden = text == nil
        guard let text else { return }
        label.stringValue = text
        let words = label.intrinsicContentSize
        let pill = CGSize(width: ceil(words.width) + 24, height: ceil(words.height) + 12)
        glass.frame = CGRect(x: (Self.room.width - pill.width) / 2, y: Self.room.height / 2 + picture.bounds.height / 2 + 6, width: pill.width, height: pill.height)
        glass.cornerRadius = pill.height / 2
        label.frame = CGRect(x: 12, y: (pill.height - ceil(words.height)) / 2, width: ceil(words.width), height: ceil(words.height))
    }

    func fly(to middle: CGPoint, _ done: @escaping @MainActor () -> Void) {
        say(nil)
        let mine = carrying
        let target = CGRect(x: middle.x - Self.room.width / 2, y: middle.y - Self.room.height / 2, width: Self.room.width, height: Self.room.height)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = DockMotion.reduced ? 0 : 0.2
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(target, display: false)
        } completionHandler: { MainActor.assumeIsolated { if mine == self.carrying { done() } } }
    }

    /// Taken off the dock: it shrinks away where it is.
    func vanish() {
        say(nil)
        let mine = carrying
        guard !DockMotion.reduced else { return hide() }
        CATransaction.begin()
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { if mine == self.carrying { self.hide() } } }
        let shrink = CABasicAnimation(keyPath: "transform.scale"), fade = CABasicAnimation(keyPath: "opacity")
        shrink.toValue = 0.3
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [shrink, fade]
        group.duration = 0.18
        group.timingFunction = CAMediaTimingFunction(name: .easeIn)
        group.fillMode = .forwards
        group.isRemovedOnCompletion = false
        picture.add(group, forKey: "vanish")
        CATransaction.commit()
    }

    func hide() { panel.orderOut(nil) }
}

// MARK: - Put back

/// Something was just taken off the dock: a word about it with "Put Back", for a few seconds, where it was.
@MainActor
final class PutBack {
    static let shared = PutBack()
    private let panel = GlassPanel()
    private var timer: Timer?

    func show(_ name: String, over slot: CGRect, dock: DockPanel, _ undo: @escaping @MainActor () -> Void) {
        guard !Headless.on else { return }
        timer?.invalidate()
        GlassPanel.opaque(panel)
        panel.show(PutBackView(name: name) { [weak self] in
            undo()
            self?.close()
        }, over: slot, dock: dock)
        timer = Timer.scheduledTimer(withTimeInterval: 6, repeats: false) { [weak self] _ in MainActor.assumeIsolated { self?.close() } }
    }

    func close() {
        timer?.invalidate()
        timer = nil
        panel.hide()
    }
}

struct PutBackView: View {
    let name: String
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Text(DockWords.removed(name)).lineLimit(1).truncationMode(.middle).frame(maxWidth: 260)
            Button(DockWords.putBack, action: undo).buttonStyle(.glass)
        }
        .font(.system(size: TextSize.callout, weight: .medium))
        .fixedSize()
        .padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule)
        .padding(6)
    }
}
