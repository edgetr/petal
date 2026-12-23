import AppKit
import Observation
import QuickLookThumbnailing

/// The dock's pictures that aren't just an app's icon: a folder's pile of what's in it, a file's preview, Calendar's date
/// and Clock's hands. Each is made off the main thread and has a version the dock knows it by, so a new one is drawn as
/// soon as it's there.
@MainActor @Observable
final class LiveIcons {
    static let shared = LiveIcons()

    struct Picture { var version = 0; var image: NSImage }

    private var pictures: [String: Picture] = [:]
    /// Apps' icons, by how often each was read anew (Apps.iconVersion).
    private var versions: [String: Int] = [:]
    @ObservationIgnored private var asked: Set<String> = []
    nonisolated private static let queue = DispatchQueue(label: "petal.pictures", qos: .userInitiated)

    // MARK: Folders and files

    func folder(_ path: String) -> Picture { picture(path, folder: true) }
    func file(_ path: String) -> Picture { picture(path, folder: false) }

    private func picture(_ path: String, folder: Bool) -> Picture {
        if let known = pictures[path] { return known }
        // Its plain icon until its own is in (kept by macOS: no wait).
        if asked.insert(path).inserted { DispatchQueue.main.async { MainActor.assumeIsolated { self.make(path, folder: folder) } } }
        return Picture(image: NSWorkspace.shared.icon(forFile: Stacks.url(path).path))
    }

    /// What's in a folder changed, or how it's shown.
    func look(_ path: String) {
        guard let kind = PetalApp.shared.docks?.keptKinds[path], kind != .missing else { return }
        make(path, folder: kind == .folder)
    }

    private func make(_ path: String, folder: Bool) {
        let view = PetalApp.shared.config.folderViews[path] ?? DockMirror.FolderView()
        Task {
            guard let image = await Self.drawn(path, folder: folder, view: view) else { return }
            pictures[path] = Picture(version: (pictures[path]?.version ?? 0) + 1, image: image)
        }
    }

    /// How large the pictures are made (points, at twice the pixels): the dock's largest icon.
    nonisolated private static let side: CGFloat = 128

    nonisolated private static func drawn(_ path: String, folder: Bool, view: DockMirror.FolderView) async -> NSImage? {
        let url = Stacks.url(path)
        guard folder else { return await thumbnail(url, side: side) }
        let first = view.display == 1 ? [] : await withCheckedContinuation { done in
            queue.async { done.resume(returning: Stacks.entries(path, sort: view.sort, limit: 3)) }
        }
        guard !first.isEmpty else { return NSWorkspace.shared.icon(forFile: url.path) }
        var layers: [NSImage] = []
        for entry in first { if let image = await thumbnail(entry.url, side: side) { layers.append(image) } }
        return pile(layers)
    }

    /// The first of what's in it in front, the next ones peeking out above, as macOS's Dock piles a stack.
    nonisolated private static func pile(_ layers: [NSImage]) -> NSImage {
        NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            let step = rect.height * 0.07, room = rect.width * 0.86
            for (index, image) in layers.enumerated().reversed() {
                let across = room * (1 - CGFloat(index) * 0.06)
                let size = image.size, scale = min(across / max(1, size.width), across / max(1, size.height))
                let drawn = CGSize(width: size.width * scale, height: size.height * scale)
                let low = rect.minY + rect.height * 0.04 + CGFloat(index) * step + (room - across) / 2 * (index == 0 ? 0 : 1)
                let place = CGRect(x: rect.midX - drawn.width / 2, y: low + (across - drawn.height) / 2, width: drawn.width, height: drawn.height)
                NSGraphicsContext.saveGraphicsState()
                let shadow = NSShadow()
                shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
                shadow.shadowBlurRadius = 2
                shadow.shadowOffset = NSSize(width: 0, height: -1)
                shadow.set()
                image.draw(in: place)
                NSGraphicsContext.restoreGraphicsState()
            }
            return true
        }
    }

    /// A picture of a file (a page, a photo, a film's first moment), or its icon when macOS has none.
    nonisolated static func thumbnail(_ url: URL, side: CGFloat) async -> NSImage? {
        // A folder or an app is its icon.
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
        if values?.isDirectory == true { return NSWorkspace.shared.icon(forFile: url.path) }
        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side), scale: 2, representationTypes: .thumbnail)
        if let found = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { return found.nsImage }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    // MARK: Apps' icons

    func version(of id: String) -> Int { versions[id] ?? 0 }

    /// An app's icon was read anew.
    func changed(_ id: String) { versions[id, default: 0] += 1 }

    /// The icons' look changed (dark, clear, tinted): every picture is made again.
    private func restyle() {
        Apps.forgetIcons()
        for id in versions.keys { versions[id]! += 1 }
        styled += 1
        for path in pictures.keys { look(path) }
        startDrawer()
    }
    /// Counts the changes of the icons' look: read with every app's version, so all of them are drawn again.
    private(set) var styled = 0

    // MARK: Calendar and Clock

    // Both draw their own icon for macOS's Dock, with a plug-in that comes with them: today's date, the time. A process of
    // its own runs the plug-ins (`Petal --dock-tile`, DockTileProcess), so nothing of theirs is loaded in the dock's.

    nonisolated static let calendar = "com.apple.iCal", clock = "com.apple.clock"
    @ObservationIgnored private var drawer: Process?
    @ObservationIgnored private var drawing: [String] = []
    @ObservationIgnored private var observers: [Any] = []
    @ObservationIgnored private var styles: SettingWatch?

    /// The apps the dock shows: which of them draw their own icon.
    func shows(_ ids: [String]) {
        guard !Headless.on else { return }
        watch()
        let wanted = [Self.calendar, Self.clock].filter { ids.contains($0) }
        guard wanted != drawing else { return }
        drawing = wanted
        startDrawer()
    }

    private func watch() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [Notification.Name.NSCalendarDayChanged, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange, NSLocale.currentLocaleDidChangeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.startDrawer() } })
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.startDrawer() }
        })
        // System Settings, Appearance: the icons' style, their tint, and dark or light.
        styles = SettingWatch(nil, ["AppleIconAppearanceTheme", "AppleIconAppearanceTintColor", "AppleIconAppearanceCustomTintColor", "AppleInterfaceStyle"]) { [weak self] in
            self?.styleChanged()
        }
    }

    /// Several of them change at once.
    private func styleChanged() {
        restyling?.cancel()
        let work = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.restyle() } }
        restyling = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }
    @ObservationIgnored private var restyling: DispatchWorkItem?

    private func startDrawer() {
        drawer?.terminationHandler = nil
        drawer?.terminate()
        drawer = nil
        let apps = drawing.compactMap { id in Apps.url(id).map { (id, $0) } }
        guard !apps.isEmpty, let program = Bundle.main.executableURL else { return }
        let process = Process(), out = Pipe()
        process.executableURL = program
        process.arguments = ["--dock-tile"] + apps.map(\.1.path)
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = Pipe()   // closed when Petal goes: the drawer goes with it
        // Each picture comes as a line: the app's path, a tab, the PNG in base 64.
        let lines = LineReader { [weak self] line in
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, let data = Data(base64Encoded: String(parts[1])), let image = NSImage(data: data),
                  let id = apps.first(where: { $0.1.path == parts[0] })?.0 else { return }
            image.size = NSSize(width: 128, height: 128)
            DispatchQueue.main.async { MainActor.assumeIsolated { if self?.drawing.contains(id) == true { Apps.setIcon(image, for: id) } } }
        }
        out.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { lines.take(data) }
        }
        guard (try? process.run()) != nil else { return }
        drawer = process
    }

    /// Splits what arrives in pieces into lines.
    private final class LineReader: @unchecked Sendable {
        private var held = Data()
        private let line: (String) -> Void
        init(_ line: @escaping (String) -> Void) { self.line = line }
        func take(_ data: Data) {
            held.append(data)
            while let end = held.firstIndex(of: 0x0A) {
                line(String(decoding: held[held.startIndex..<end], as: UTF8.self))
                held = Data(held[held.index(after: end)...])
            }
        }
    }
}

/// `Petal --dock-tile <app>…`: draws the icons of apps that draw their own for macOS's Dock (Calendar, Clock), one line
/// each on standard output. With Clock among them it goes on, a new one each minute, until Petal is gone.
@MainActor
enum DockTileProcess {
    static func run(_ apps: [String]) -> Never {
        NSApplication.shared.setActivationPolicy(.prohibited)
        // Petal gone: its end of this closes, and there's nobody to draw for.
        FileHandle.standardInput.readabilityHandler = { handle in if handle.availableData.isEmpty { exit(0) } }
        let tiles = apps.compactMap { path in tile(for: path).map { (path, $0) } }
        guard !tiles.isEmpty else { exit(1) }
        var last: [String: Data] = [:]
        func draw() {
            for (path, tile) in tiles {
                guard let data = picture(tile), data != last[path] else { continue }
                last[path] = data
                FileHandle.standardOutput.write(Data("\(path)\t\(data.base64EncodedString())\n".utf8))
            }
        }
        // (A plug-in puts its picture together over the first moments.)
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        draw()
        guard apps.contains(where: { $0.hasSuffix("/Clock.app") }) else { exit(0) }
        while true {
            let next = Calendar.current.nextDate(after: Date(), matching: DateComponents(second: 0), matchingPolicy: .nextTime) ?? Date().addingTimeInterval(60)
            RunLoop.main.run(until: next.addingTimeInterval(0.2))
            draw()
        }
    }

    private static var plugins: [NSObject] = []

    /// The plug-in an app brings for its icon, given a tile to draw in.
    private static func tile(for path: String) -> NSDockTile? {
        let app = URL(fileURLWithPath: path)
        // Apple's own only: nothing else's code is ever run here.
        guard path.hasPrefix("/System/"), let name = Bundle(url: app)?.object(forInfoDictionaryKey: "NSDockTilePlugIn") as? String else { return nil }
        let places = ["Contents/Resources", "Contents/PlugIns"].map { app.appending(path: $0).appending(path: name) }
        guard let bundle = places.lazy.compactMap({ Bundle(url: $0) }).first, bundle.load(), let made = bundle.principalClass as? NSObject.Type else { return nil }
        let plugin = made.init()
        let raw = (NSDockTile.self as AnyObject).perform(NSSelectorFromString("alloc")).takeUnretainedValue()
        guard raw.responds(to: NSSelectorFromString("initWithOwner:")), let owned = raw.perform(NSSelectorFromString("initWithOwner:"), with: NSApp)?.takeUnretainedValue() else { return nil }
        let tile = unsafeBitCast(owned, to: NSDockTile.self)
        plugins.append(plugin)
        plugin.perform(NSSelectorFromString("setDockTile:"), with: tile)
        return tile
    }

    private static var windows: [ObjectIdentifier: NSWindow] = [:]

    private static func picture(_ tile: NSDockTile) -> Data? {
        guard let view = tile.contentView else { return nil }
        // (Drawn in a window of its own, never shown: a view with layers draws nothing without one.)
        let window = windows[ObjectIdentifier(tile)] ?? {
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 128, height: 128), styleMask: .borderless, backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            windows[ObjectIdentifier(tile)] = window
            return window
        }()
        if window.contentView !== view {
            view.frame = CGRect(x: 0, y: 0, width: 128, height: 128)
            window.contentView = view
        }
        view.layoutSubtreeIfNeeded()
        view.display()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 256, pixelsHigh: 256, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: 128, height: 128)
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }
}

/// Hears a setting of the Mac's or another app's change, whichever process changes it. Told on the main thread; stops when
/// it's let go.
final class SettingWatch: NSObject {
    private let defaults: UserDefaults?
    private let keys: [String]
    private let changed: @MainActor () -> Void

    /// `domain` nil: the Mac's own settings (System Settings' Appearance, the language).
    init(_ domain: String?, _ keys: [String], _ changed: @escaping @MainActor () -> Void) {
        defaults = domain.map { UserDefaults(suiteName: $0) } ?? .standard
        self.keys = keys
        self.changed = changed
        super.init()
        for key in keys { defaults?.addObserver(self, forKeyPath: key, options: [], context: nil) }
    }

    deinit { for key in keys { defaults?.removeObserver(self, forKeyPath: key) } }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.changed() } }
    }
}
