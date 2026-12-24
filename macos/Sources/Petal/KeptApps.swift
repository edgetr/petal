import AppKit

/// The dock's apps as they last were. macOS's Dock never drops an app that went away (its disk was ejected, an update is
/// being put in place, it was deleted): it keeps the app's picture and name, after it starts again too, and shows a "?"
/// only for one it has no picture of. So the picture and the name of each app in the dock are kept, in Petal's own folder.
@MainActor
enum KeptApps {
    private struct Entry: Codable, Equatable {
        var name: String
        /// When the app was last changed on the disk: an update brings a new picture.
        var changed: Date?
        var picture: Data
    }

    nonisolated private static let file = Config.supportFolder.appending(path: "dock-apps.plist")
    nonisolated private static let queue = DispatchQueue(label: "petal.kept-apps", qos: .utility)
    private static var entries: [String: Entry] = read()
    private static var pictures: [String: NSImage] = [:]
    /// The apps and where they were, as last kept.
    private static var seen: [String: URL] = [:]

    private static func read() -> [String: Entry] {
        (try? Data(contentsOf: file)).flatMap { try? PropertyListDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    static func name(_ id: String) -> String? { entries[id]?.name }

    /// The app's picture from when it was last here.
    static func picture(_ id: String) -> NSImage? {
        if let known = pictures[id] { return known }
        guard let image = entries[id].flatMap({ NSImage(data: $0.picture) }) else { return nil }
        pictures[id] = image
        return image
    }

    /// An app was updated or moved: it's read again at the next look.
    static func changed(_ id: String) { seen[id] = nil }

    /// Keeps the dock's apps that are here now, off the main thread, and forgets those taken out of the dock.
    static func keep(_ ids: [String]) {
        guard !Headless.on else { return }
        let here = Dictionary(ids.compactMap { id in Sites.isWeb(id) ? nil : Apps.url(id).map { (id, $0) } }, uniquingKeysWith: { a, _ in a })
        let new = here.filter { seen[$0.key] != $0.value }, had = entries
        guard !new.isEmpty || had.keys.contains(where: { !ids.contains($0) }) else { return }
        seen = here
        queue.async {
            var read: [String: Entry] = [:], again: [String] = []
            for (id, url) in new {
                // Gone, or being replaced, since it was found: what's kept stands, and it's looked at again.
                guard let changed = Apps.stamp(url) else { again.append(id); continue }
                if had[id]?.changed == changed { continue }
                guard let picture = png(NSWorkspace.shared.icon(forFile: url.path)) else { continue }
                read[id] = Entry(name: Apps.title(of: url), changed: changed, picture: picture)
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    for id in again { seen[id] = nil }
                    let now = entries.merging(read) { _, new in new }.filter { ids.contains($0.key) }
                    guard now != entries else { return }
                    entries = now
                    for id in read.keys { pictures[id] = nil }
                    queue.async {
                        let encoder = PropertyListEncoder()
                        encoder.outputFormat = .binary
                        try? encoder.encode(now).write(to: file, options: .atomic)
                    }
                }
            }
        }
    }

    nonisolated private static func png(_ image: NSImage) -> Data? {
        let side = 256
        guard let pixels = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: pixels) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
        return pixels.representation(using: .png, properties: [:])
    }
}
