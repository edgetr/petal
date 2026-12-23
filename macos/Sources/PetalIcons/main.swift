import AppKit

// PetalIcons <app>…: draws the icons of apps that draw their own for macOS's Dock (Calendar's date, Clock's hands), one
// line each on standard output: the app's path, a tab, the picture (PNG, base 64). With Clock among them it goes on, a
// new one each minute, until Petal, which starts it (LiveIcons), is gone.
//
// Both apps bring a plug-in for it, which this runs. It's a program of its own (Petal.app/Contents/Helpers) and not Petal
// started another way: a plug-in that fails takes only this down, and running one makes a process known to macOS as an
// app, which, were it Petal's own program, would be taken for Petal itself: opening Petal would then reach this.

/// What a plug-in is given to draw on: only keeps its view.
final class Tile: NSDockTile {
    private var view: NSView?
    override var size: NSSize { NSSize(width: 128, height: 128) }
    override var contentView: NSView? {
        get { view }
        set { view = newValue }
    }
    override func display() {}
}

func tile(for path: String) -> (Tile, NSObject)? {
    let app = URL(fileURLWithPath: path)
    // Apple's own only: nothing else's code is ever run here.
    guard path.hasPrefix("/System/"), let name = Bundle(url: app)?.object(forInfoDictionaryKey: "NSDockTilePlugIn") as? String else { return nil }
    let places = ["Contents/Resources", "Contents/PlugIns"].map { app.appending(path: $0).appending(path: name) }
    guard let bundle = places.lazy.compactMap({ Bundle(url: $0) }).first, bundle.load(), let made = bundle.principalClass as? NSObject.Type else { return nil }
    let plugin = made.init(), take = NSSelectorFromString("setDockTile:"), tile = Tile()
    guard plugin.responds(to: take) else { return nil }
    plugin.perform(take, with: tile)
    return (tile, plugin)
}

func picture(_ tile: Tile) -> Data? {
    guard let view = tile.contentView else { return nil }
    view.frame = CGRect(origin: .zero, size: tile.size)
    view.layoutSubtreeIfNeeded()
    guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 256, pixelsHigh: 256, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                     colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
    rep.size = tile.size
    view.cacheDisplay(in: view.bounds, to: rep)
    return rep.representation(using: .png, properties: [:])
}

// Petal gone: its end of this closes, and there's nobody to draw for.
FileHandle.standardInput.readabilityHandler = { handle in if handle.availableData.isEmpty { exit(0) } }
let apps = Array(CommandLine.arguments.dropFirst())
let tiles = apps.compactMap { path in tile(for: path).map { (path: path, tile: $0.0, plugin: $0.1) } }
guard !tiles.isEmpty else { exit(1) }
var last: [String: Data] = [:]

func draw() {
    for (path, tile, _) in tiles {
        guard let data = picture(tile), data != last[path] else { continue }
        last[path] = data
        guard (try? FileHandle.standardOutput.write(contentsOf: Data("\(path)\t\(data.base64EncodedString())\n".utf8))) != nil else { exit(0) }
    }
}

// (A plug-in puts its picture together over the first moments.)
RunLoop.main.run(until: Date().addingTimeInterval(1.2))
draw()
guard tiles.contains(where: { $0.path.hasSuffix("/Clock.app") }) else { exit(0) }
while true {
    let next = Calendar.current.nextDate(after: Date(), matching: DateComponents(second: 0), matchingPolicy: .nextTime) ?? Date().addingTimeInterval(60)
    RunLoop.main.run(until: next.addingTimeInterval(0.2))
    draw()
}
