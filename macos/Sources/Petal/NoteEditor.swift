import AppKit
import ImageIO
import Observation
import SwiftUI

/// A link's card: its page's title and site, and the site's icon (Sites.swift). A card only shows what's cached;
/// a page is fetched only for an address the person pasted or typed themselves (`requested`, NoteShelf.linkFetch),
/// never for one merely shown in a note (opened from sync, say). The fetch streams: anything that isn't an HTML page
/// is refused from its content type before any of it is read, and reading stops at a fixed size or time. Off the
/// main thread; nothing is fetched while snapshotting.
@MainActor @Observable
final class LinkPreviews {
    static let shared = LinkPreviews()
    private(set) var titles: [String: String] = [:]
    @ObservationIgnored private var asked: Set<String> = []

    /// What's cached for an address; never a fetch.
    func title(_ url: String) -> String? { titles[url] }

    /// The person pasted or typed this address: its page's title is fetched, once.
    func requested(_ address: String) {
        guard !Headless.on, NoteShelf.linkFetch(address, own: true, cached: titles[address] != nil || asked.contains(address)),
              let url = URL(string: address) else { return }
        asked.insert(address)
        // Its site's icon with it (the same rule: a link the person added).
        Sites.shared.requestIcon(address)
        Task.detached(priority: .utility) {
            let title = await Self.fetchTitle(url)
            await MainActor.run { if let title { LinkPreviews.shared.titles[address] = title } }
        }
    }

    /// The page's title, read as a stream: a 200 HTML page only (its content type checked first), its first
    /// `NoteShelf.linkLimit` bytes at most (less once its head is in), within 10 seconds.
    nonisolated static func fetchTitle(_ url: URL) async -> String? {
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.setValue("Petal", forHTTPHeaderField: "User-Agent")
        let deadline = Date().addingTimeInterval(10)
        guard let (bytes, response) = try? await URLSession.shared.bytes(for: request) else { return nil }
        let http = response as? HTTPURLResponse
        guard NoteShelf.linkResponse(status: http?.statusCode ?? 0, contentType: http?.value(forHTTPHeaderField: "Content-Type")) else {
            bytes.task.cancel()
            return nil
        }
        var data = Data()
        data.reserveCapacity(32_768)
        let headEnd = Data("</head>".utf8)
        do {
            for try await byte in bytes {
                data.append(byte)
                if data.count >= NoteShelf.linkLimit || Date() > deadline { break }
                if data.count % 4096 == 0, data.range(of: headEnd, options: [], in: max(0, data.count - 4103)..<data.count) != nil { break }
            }
        } catch {}
        bytes.task.cancel()
        guard let html = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return nil }
        return title(in: html)
    }

    /// A page's title: its og:title, else its <title>.
    nonisolated static func title(in html: String) -> String? {
        func first(_ pattern: String, in text: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[range])
        }
        func tidy(_ found: String?) -> String? {
            guard let found else { return nil }
            let title = found.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#39;", with: "'")
                .replacingOccurrences(of: "&quot;", with: "\"").trimmingCharacters(in: .whitespacesAndNewlines)
            return title.isEmpty ? nil : String(title.prefix(120))
        }
        // One tag at a time, each no longer than a tag is: a page written to make this slow costs no more than any
        // other (the page is anyone's: an address the person pasted).
        var og: String?
        if let meta = try? NSRegularExpression(pattern: #"<meta\b[^>]{0,2000}>"#, options: .caseInsensitive) {
            for match in meta.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
                guard let range = Range(match.range, in: html) else { continue }
                let tag = String(html[range])
                guard first(#"property=["'](og:title)["']"#, in: tag) != nil, let content = tidy(first(#"content=["']([^"']+)["']"#, in: tag)) else { continue }
                og = content
                break
            }
        }
        return og ?? tidy(first(#"<title\b[^>]{0,500}>([^<]{1,2000})</title>"#, in: html))
    }

    func preview(_ url: String, title: String) { titles[url] = title }
}

/// Notes' pictures, read off the main thread and kept while Petal runs, by where their link leads
/// (NoteShelf.pictureTarget). A link that leads out of the notes' root, through a symbolic link or to nothing that
/// reads as a picture is broken: a placeholder shows, never another file. Every arrival (a picture, or that it's
/// broken) is said with `arrived`, so the editors showing it lay it out and draw it again. A missing picture is read
/// again when the notes' folder watcher says a file it leads to appeared or changed, and on a 10-second timer that
/// runs only while a missing picture is on screen (NoteShelf.pictureRetry); drawing never asks again by itself.
/// Images are decoded off the main thread at the size they're shown (the paper's width at the screen's scale), and
/// live in a cache with a cost limit (`costLimit`); one evicted is read again when it's drawn, and since its size is
/// known that only draws its cell again (`redraw`: no layout, no arrival). Raw bytes follow one rule
/// (NoteShelf.keepBytes), weighed at every event: held while the picture's write is pending, or an open editor
/// contains it; a read checks it before keeping its bytes.
@MainActor @Observable
final class NotePictures {
    static let shared = NotePictures()
    static let arrived = Notification.Name("petal.notePictureArrived")
    /// A picture read again after its image was evicted: its cell is drawn again, nothing laid out.
    static let redraw = Notification.Name("petal.notePictureRedraw")
    /// About 200 MB of decoded pixels.
    static let costLimit = 200 * 1024 * 1024
    @ObservationIgnored private let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = NotePictures.costLimit
        return cache
    }()
    /// Bumped whenever a picture comes in or turns broken, so views drawing pictures are drawn again.
    private(set) var version = 0
    /// Every picture put in the cache (it may have been evicted since), and its size: what the folder watcher reads
    /// again, and how big its cell is while its image is evicted.
    @ObservationIgnored private var sizes: [String: CGSize] = [:]
    var cacheLimit: Int { cache.totalCostLimit }

    func cached(_ key: String) -> NSImage? {
        _ = version
        return cache.object(forKey: key as NSString)
    }

    /// A picture's size as last decoded (its cell keeps it while the image is evicted).
    func size(_ key: String) -> CGSize? { sizes[key] }

    /// For checks: the cache let go of one image, as under memory pressure.
    func evict(_ key: String) { cache.removeObject(forKey: key as NSString) }

    private func put(_ image: NSImage, _ key: String) {
        let pixels = image.representations.map { CGSize(width: $0.pixelsWide, height: $0.pixelsHigh) }.max { $0.width * $0.height < $1.width * $1.height }
            ?? image.size
        cache.setObject(image, forKey: key as NSString, cost: NoteShelf.imageCost(width: Int(pixels.width), height: Int(pixels.height)))
        sizes[key] = image.size
    }

    /// The pixels a picture is decoded at: the paper's width at the screen's scale.
    nonisolated static var shownPixels: Int { NoteShelf.shownPixels(width: 360, scale: 2) }

    /// A picture decoded at most `maxPixels` on its longer side (never its full size in memory), off the main thread.
    nonisolated static func downsample(_ data: Data, maxPixels: Int) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    /// Broken, and when it was last tried.
    private(set) var broken: [String: Date] = [:]
    @ObservationIgnored private var asked: Set<String> = []
    /// What each picture was asked for with (its link and the note's folder), to ask again.
    @ObservationIgnored private var sources: [String: (link: String, folder: URL)] = [:]
    /// The one visibility signal: the pictures of papers revealed and open now (the desk's, NoteShelf.picturesOnScreen).
    @ObservationIgnored var visible: () -> Set<String> = { [] }
    @ObservationIgnored private var retryTimer: Timer?
    /// Whether missing pictures are being retried (the timer runs, except headless).
    @ObservationIgnored private(set) var retrying = false
    @ObservationIgnored private var reconsidering = false
    @ObservationIgnored private var watching: NSObjectProtocol?
    @ObservationIgnored private var writes: NSObjectProtocol?
    @ObservationIgnored private var retired: NSObjectProtocol?

    init() {
        watching = NotificationCenter.default.addObserver(forName: NoteStore.filesChanged, object: nil, queue: .main) { [weak self] note in
            guard let paths = note.userInfo?["paths"] as? [String] else { return }
            MainActor.assumeIsolated { self?.filesChanged(paths) }
        }
        writes = NotificationCenter.default.addObserver(forName: NoteStore.picturesWritten, object: nil, queue: .main) { [weak self] note in
            guard let paths = note.userInfo?["paths"] as? [String] else { return }
            MainActor.assumeIsolated { self?.written(paths) }
        }
        retired = NotificationCenter.default.addObserver(forName: NoteStore.picturesRetired, object: nil, queue: .main) { [weak self] note in
            guard let paths = note.userInfo?["paths"] as? [String] else { return }
            MainActor.assumeIsolated { self?.written(paths) }
        }
    }

    /// Where a link leads from a note's folder, by the words alone: nil never reads anything.
    nonisolated static func target(_ link: String, in folder: URL) -> String? { NoteShelf.pictureTarget(link, noteFolder: folder.path) }

    func image(_ link: String, in folder: URL) -> NSImage? {
        guard let key = Self.target(link, in: folder) else { return nil }
        // Recorded first, even for a picture already in memory (a paste's): the watcher reads it again from it.
        sources[key] = (link, folder)
        if let image = cached(key) {
            // Shown by an open editor whose bytes aren't held yet (its image came from the cache): read once, off the
            // main thread, so a copy has them; its size is known, so that only draws its cell again.
            if held[key] == nil, holds(key) { read(key) }
            return image
        }
        // Broken: asked again only by the watcher or the retry timer, never by drawing (which would loop).
        guard broken[key] == nil else { return nil }
        read(key)
        return nil
    }

    func isBroken(_ link: String, in folder: URL) -> Bool { Self.target(link, in: folder).map { broken[$0] != nil } ?? true }

    /// A picture shown from an image already made (the sketch's, checks).
    func preview(_ file: URL, _ image: NSImage, data: Data? = nil) { previewBatch([(file, image, data)]) }

    // MARK: Raw bytes: one holding rule

    /// A picture's bytes while they're held, by where its link leads: what a copy carries without the disk.
    func bytes(_ key: String) -> Data? { held[key] }
    @ObservationIgnored private var held: [String: Data] = [:]
    /// Pictures whose files aren't written yet (accepted bytes): held until their write lands or is retired.
    @ObservationIgnored private var pendingWrites: Set<String> = []
    /// Open editors (weak); the pictures they contain, worked out again only after they change.
    @ObservationIgnored private let editors = NSHashTable<NSView>.weakObjects()
    @ObservationIgnored private var shownCache: Set<String>?

    private var shown: Set<String> {
        if let shownCache { return shownCache }
        var keys: Set<String> = []
        for case let editor as NoteTextView in editors.allObjects { keys.formUnion(editor.pictureKeys) }
        shownCache = keys
        return keys
    }

    /// The holding rule (NoteShelf.keepBytes): its write pending, or an open editor contains it.
    func holds(_ key: String) -> Bool { NoteShelf.keepBytes(key, pending: pendingWrites, shown: shown) }

    /// Every held byte weighed again by the rule.
    func release() { held = held.filter { holds($0.key) } }

    /// An editor opened.
    func register(_ editor: NSView) {
        editors.add(editor)
        editorChanged()
    }

    /// An editor closed: the bytes nothing needs any more go.
    func unregister(_ editor: NSView) {
        editors.remove(editor)
        editorChanged()
    }

    /// An open editor's text changed (pictures may have come or gone).
    func editorChanged() {
        shownCache = nil
        release()
    }

    /// Files written, or pictures removed for good (their write retired): the bytes held for them go unless an open
    /// editor contains them.
    func written(_ paths: [String]) {
        pendingWrites.subtract(paths)
        release()
    }

    /// Bytes accepted for pictures whose files aren't written yet (a paste, an import): held until their write
    /// lands; their images decoded from these bytes off the main thread when they're drawn.
    func accepted(_ items: [(file: URL, data: Data)]) {
        for item in items {
            held[item.file.path] = item.data
            pendingWrites.insert(item.file.path)
            broken[item.file.path] = nil
        }
    }

    var heldCount: Int { held.count }

    /// Read (again) what `key` was asked for with, decoded at the size it's shown: from its bytes when they're held,
    /// else from its file through the one link rule. An image already shown stays until the new one is in.
    /// `fromDisk`: a change the folder watcher reported, or a missing picture tried again: always the file (its
    /// held bytes and cached image both replaced). Only a re-read after eviction may use the held bytes.
    private func read(_ key: String, fromDisk: Bool = false) {
        guard let source = sources[key], !asked.contains(key) else { return }
        asked.insert(key)
        let inMemory = fromDisk ? nil : held[key], pixels = Self.shownPixels
        NoteStore.io.async {
            let file = inMemory == nil ? NoteStore.pictureFile(source.link, noteFolder: source.folder) : nil
            let data = inMemory ?? file.flatMap { NoteStore.coordinatedData($0) }
            let image = data.flatMap { Self.downsample($0, maxPixels: pixels) }
            // What a failed read means: gone (no file, refused, or not a picture) or unreadable for now.
            let outcome = NoteShelf.readOutcome(exists: file.map { FileManager.default.fileExists(atPath: $0.path) } ?? (inMemory != nil),
                                                read: data != nil, picture: image != nil)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.asked.remove(key)
                    if outcome == .gone, fromDisk, self.cached(key) != nil {
                        // Confirmed gone (or not a picture) on a refresh: its image and bytes dropped, the broken mark
                        // shown (and retried as usual).
                        self.evict(key)
                        self.held[key] = nil
                        self.broken[key] = Date()
                        self.version += 1
                        self.announce([key])
                        self.reconsider()
                    } else if outcome == .transient, self.cached(key) != nil {
                        // Unreadable for now: the old image kept, and the retry path asks again.
                        self.broken[key] = Date()
                        self.reconsider()
                    } else if let data, let image {
                        // Its bytes kept only by the rule (an open editor contains it, or its write is pending).
                        if self.holds(key) { self.held[key] = data } else { self.held[key] = nil }
                        let known = self.sizes[key] == image.size
                        self.put(image, key)
                        self.broken[key] = nil
                        self.version += 1
                        // Its size already known (read again after eviction): only its cell drawn again.
                        if known { NotificationCenter.default.post(name: Self.redraw, object: nil, userInfo: ["targets": [key]]) } else { self.announce([key]) }
                    } else if self.cached(key) == nil {
                        // Said once, when it turns broken: a redraw never asks again by itself.
                        let fresh = self.broken[key] == nil
                        self.broken[key] = Date()
                        self.version += 1
                        if fresh { self.announce([key]) }
                        self.reconsider()
                    }
                }
            }
        }
    }

    /// Arrivals said together: every one that comes within a short while (imports finishing one by one, reads)
    /// goes out as one notification, so each editor scans its pictures once for all of them.
    @ObservationIgnored private var announcing: Set<String> = []
    @ObservationIgnored private var announceScheduled = false

    private func announce(_ keys: [String]) {
        announcing.formUnion(keys)
        guard !announceScheduled else { return }
        announceScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            MainActor.assumeIsolated {
                self.announceScheduled = false
                let keys = self.announcing
                self.announcing = []
                NotificationCenter.default.post(name: Self.arrived, object: nil, userInfo: ["targets": Array(keys)])
            }
        }
    }

    /// Images already made (the sketch's, checks), stored together and said with one arrival. Bytes given with them
    /// are accepted bytes (held until written).
    func previewBatch(_ items: [(file: URL, image: NSImage, data: Data?)]) {
        guard !items.isEmpty else { return }
        for item in items {
            if let data = item.data {
                held[item.file.path] = data
                pendingWrites.insert(item.file.path)
            }
            put(item.image, item.file.path)
            broken[item.file.path] = nil
        }
        version += 1
        announce(items.map(\.file.path))
    }

    /// Files that appeared or changed under the notes' folder: every picture they touch is read again.
    func filesChanged(_ paths: [String]) {
        for key in NoteShelf.picturesTouched(events: paths, keys: Array(Set(sizes.keys).union(broken.keys))) where sources[key] != nil { read(key, fromDisk: true) }
    }

    /// A paper was revealed, hidden, opened or folded: the retry timer weighed again on the next turn (once for
    /// however many changes came together).
    func visibilityChanged() {
        guard !reconsidering else { return }
        reconsidering = true
        DispatchQueue.main.async { MainActor.assumeIsolated { self.reconsidering = false; self.reconsider() } }
    }

    /// The retry timer runs while some missing picture is on screen (NoteShelf.pictureRetry), and only then.
    private func reconsider() {
        retrying = NoteShelf.pictureRetry(broken: broken, onScreen: visible(), now: Date()).keepTimer
        if !retrying {
            retryTimer?.invalidate()
            retryTimer = nil
        } else if retryTimer == nil, !Headless.on {
            retryTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { _ = self?.retryTick(now: Date()) }
            }
        }
    }

    /// One tick: the missing pictures on screen asked for again; none on screen, the timer stops. Returns what it
    /// asked for again.
    @discardableResult
    func retryTick(now: Date, onScreen given: Set<String>? = nil) -> [String] {
        let rule = NoteShelf.pictureRetry(broken: broken, onScreen: given ?? visible(), now: now)
        if !rule.keepTimer {
            retrying = false
            retryTimer?.invalidate()
            retryTimer = nil
        }
        for key in rule.retry { read(key, fromDisk: true) }
        return rule.retry
    }
}

extension NoteStore {
    nonisolated static func coordinatedData(_ url: URL) -> Data? {
        var data: Data?
        var error: NSError?
        NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &error) { data = try? Data(contentsOf: $0) }
        return data
    }
}

// MARK: - The paper's text

/// The note's writing as the editor holds it: one paragraph per line of the file. Each paragraph says what it is
/// (`NoteRich.line`): a heading, a checkbox (with its box as the first character), a link's card or a picture (one
/// attachment), Petal's ink, or words. Inline links are link runs. `blocks` turns it back into the same Markdown.
enum NoteRich {
    static let line = NSAttributedString.Key("petal.noteLine")

    struct Style {
        var ink: NSColor          // the words
        var dim: NSColor          // the site under a card
        var petal: NSColor        // Petal's ink
        var accent: NSColor       // the notebook's color

        static let body = NSFont.systemFont(ofSize: TextSize.body)
        /// A heading's size: the first two levels are larger than the words, the third is the words' own size, heavier.
        static func headingSize(_ level: Int) -> CGFloat { level == 1 ? TextSize.subtitle : level == 2 ? TextSize.heading : TextSize.body }
        static func heading(_ level: Int) -> NSFont { NSFont.systemFont(ofSize: headingSize(level), weight: .semibold) }
    }

    static func paragraph(_ level: Int = 0, ink: Bool = false) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        // The sketch's 1.45 line height for the words (a line every 18 points), tighter for headings.
        style.lineHeightMultiple = level > 0 ? 1.05 : 1.16
        style.paragraphSpacing = level > 0 ? 4 : 1
        if ink { style.firstLineHeadIndent = 11; style.headIndent = 11; style.paragraphSpacingBefore = 4; style.paragraphSpacing = 4 }
        return style
    }

    static func attributes(_ kind: String, _ style: Style) -> [NSAttributedString.Key: Any] {
        switch kind {
        case "h1", "h2", "h3":
            let level = Int(kind.dropFirst()) ?? 1
            return [.font: Style.heading(level), .foregroundColor: style.ink, .paragraphStyle: paragraph(level), .kern: -0.17, line: kind]
        case "ink":
            return [.font: Style.body, .foregroundColor: style.petal, .paragraphStyle: paragraph(ink: true), line: kind]
        default:
            return [.font: Style.body, .foregroundColor: style.ink, .paragraphStyle: paragraph(), line: kind]
        }
    }

    /// The ranges of the pictures in `text` whose link leads to one of `targets`: what an arrival lays out again,
    /// found in one pass however many arrived.
    static func pictureRanges(in text: NSAttributedString, targets: Set<String>) -> [NSRange] {
        var ranges: [NSRange] = []
        text.enumerateAttribute(.attachment, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let cell = (value as? NSTextAttachment)?.attachmentCell as? PictureCell, let to = cell.leadsTo, targets.contains(to) { ranges.append(range) }
        }
        return ranges
    }

    static func pictureRanges(in text: NSAttributedString, target: String) -> [NSRange] { pictureRanges(in: text, targets: [target]) }

    /// The editor's text for a note's body. `base`: the note's folder, for its pictures.
    @MainActor static func attributed(_ blocks: [NoteBlock], base: URL, style: Style) -> NSAttributedString {
        attributed(blocks, folder: NoteFolder(base), style: style)
    }

    /// The same, its pictures reading their links through `folder` (the editor's own: a move rebinds them all).
    @MainActor static func attributed(_ blocks: [NoteBlock], folder: NoteFolder, style: Style, literalChecks: Bool = false) -> NSAttributedString {
        let result = NSMutableAttributedString()
        for (index, block) in blocks.enumerated() {
            if index > 0 { result.append(NSAttributedString(string: "\n", attributes: attributes(kind(of: blocks[index - 1]), style))) }
            switch block {
            case .heading(let level, let text):
                result.append(inline(text, attributes(["h1", "h2", "h3"][min(2, max(0, level - 1))], style)))
            case .check(let done, let text):
                let attrs = attributes(done ? "check1" : "check0", style)
                let literal = literalChecks ? text : NoteText.literalTask(text)
                result.append(attachment(CheckCell(done: done, color: style.accent, literal: literal != nil), attrs))
                result.append(NSAttributedString(string: " ", attributes: attrs))
                if let literal { result.append(NSAttributedString(string: literal, attributes: attrs)) }
                else { result.append(inline(text, attrs)) }
            case .link(let url):
                result.append(attachment(LinkCell(url: url), attributes("link", style)))
            case .image(let path, let caption):
                result.append(attachment(PictureCell(path: path, folder: folder, caption: caption), attributes("image", style)))
            case .ink(let text):
                result.append(inline(text, attributes("ink", style)))
            case .bullet(let text):
                result.append(inline("- " + text, attributes("text", style)))
            case .text(let text):
                result.append(inline(text, attributes("text", style)))
            }
        }
        return result
    }

    static func kind(of block: NoteBlock) -> String {
        switch block {
        case .heading(let level, _): "h\(min(3, max(1, level)))"
        case .check(let done, _): done ? "check1" : "check0"
        case .link: "link"
        case .image: "image"
        case .ink: "ink"
        case .bullet, .text: "text"
        }
    }

    private static func attachment(_ cell: NSTextAttachmentCell, _ attrs: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let attachment = NSTextAttachment()
        attachment.attachmentCell = cell
        let string = NSMutableAttributedString(attachment: attachment)
        string.addAttributes(attrs, range: NSRange(location: 0, length: string.length))
        return string
    }

    /// Words with their inline links ([words](address), or a bare address) as link runs.
    static func inline(_ text: String, _ attrs: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        guard let regex = NotePattern.kept(#"\[([^\]]+)\]\(([^)\s]+)\)|(https?://[^\s)]+)"#) else {
            return NSAttributedString(string: text, attributes: attrs)
        }
        let ns = text as NSString
        var at = 0
        for match in regex.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if match.range.location > at { result.append(NSAttributedString(string: ns.substring(with: NSRange(location: at, length: match.range.location - at)), attributes: attrs)) }
            let words = match.range(at: 1).location != NSNotFound ? ns.substring(with: match.range(at: 1)) : ns.substring(with: match.range(at: 3))
            let address = match.range(at: 2).location != NSNotFound ? ns.substring(with: match.range(at: 2)) : words
            var linked = attrs
            if let url = URL(string: address) { linked[.link] = url }
            result.append(NSAttributedString(string: words, attributes: linked))
            at = match.range.location + match.range.length
        }
        if at < ns.length { result.append(NSAttributedString(string: ns.substring(from: at), attributes: attrs)) }
        return result
    }

    /// Sayzen marks the first element of an ordinary Copy. Only the plain representation on that same
    /// item supplies words. Don't render the HTML or search its contents for a marker.
    static func followUps(_ item: NSPasteboardItem) -> [NoteBlock]? {
        let allowed: Set<NSPasteboard.PasteboardType> = [.string, .html, .rtf,
            .init("public.utf16-plain-text"), .init("public.utf16-external-plain-text"),
            .init("com.apple.WebKit.custom-pasteboard-data")]
        guard item.types.contains(.string), item.types.contains(.html), item.types.allSatisfy(allowed.contains),
              let text = item.string(forType: .string), text.utf8.count <= 32_768 + 4 * 99,
              let html = item.data(forType: .html), let count = followUpCount(html) else { return nil }
        let body = text.replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
        guard body.utf8.count <= 32_768 else { return nil }
        // Tiptap puts four line breaks between sibling task labels. Any other break invalidates the list.
        // Split bytes so a leading combining mark cannot change the separator in an NSString.
        let labels = body.utf8.split(separator: "\n\n\n\n".utf8, maxSplits: count, omittingEmptySubsequences: false)
            .map { String(decoding: $0, as: UTF8.self) }
        guard labels.count == count else { return nil }
        for label in labels {
            guard label.unicodeScalars.contains(where: { !$0.properties.isWhitespace && $0 != "\u{feff}" }),
                  !label.unicodeScalars.contains(where: { $0.value < 32 || (127...159).contains($0.value) || $0 == "\u{2028}" || $0 == "\u{2029}" })
            else { return nil }
        }
        return labels.map { .check(false, $0) }
    }

    private static func followUpCount(_ html: Data) -> Int? {
        // Accept the clipboard envelope, then just the opening tag emitted by the editor. Restrict its
        // attributes so a quoted snippet, child element or second class can't stand in for the marker.
        guard html.count <= 256 * 1024 else { return nil }
        let prefix = String(decoding: html.prefix(2048), as: UTF8.self) as NSString
        // Only HTML's ASCII whitespace can separate tags or attributes. Other spaces are content.
        let gap = #"[ \t\n\f\r]*"#
        let meta = #"(?i:<meta charset=(?:"utf-8"|'utf-8'|utf-8)\#(gap)/?>\#(gap))"#
        let envelope = #"\A\x{FEFF}?\#(gap)(?i:<!doctype html>\#(gap))?(?:<html>\#(gap))?"#
            + #"(?:<head>\#(gap)(?:\#(meta))?</head>\#(gap))?(?:<body>\#(gap))?"#
            + #"(?:<!--StartFragment-->\#(gap))?(?:\#(meta))?"#
        // The platform can reorder attributes and add a style. Never interpret it.
        let root = #"<(ul|p)((?:[ \t\n\f\r]+(?:data-type|data-pm-slice|class|style)="[^"<>]*"){1,4})\#(gap)>"#
        let range = NSRange(location: 0, length: prefix.length)
        guard let match = NotePattern.kept(envelope + root)?.firstMatch(in: prefix as String, range: range) else { return nil }
        let tag = prefix.substring(with: match.range(at: 1))
        var attributes: [String: String] = [:]
        guard let pairs = NotePattern.kept(#"\s+([a-z-]+)="([^"<>]*)""#) else { return nil }
        for pair in pairs.matches(in: prefix as String, range: match.range(at: 2)) {
            let name = prefix.substring(with: pair.range(at: 1))
            guard attributes[name] == nil else { return nil }
            attributes[name] = prefix.substring(with: pair.range(at: 2))
        }
        let marker = "sz-open-tasks-v1-"
        guard let classes = attributes["class"] else { return nil }
        let tokens = classes.split(whereSeparator: { $0.isASCII && $0.isWhitespace }).filter { $0.hasPrefix("sz-open-tasks-") }
        guard tokens.count == 1, let count = Int(tokens[0].dropFirst(marker.count)), (1...100).contains(count),
              tokens[0] == marker + String(count),
              count == 1 ? tag == "p" && attributes["data-type"] == nil : tag == "ul" && attributes["data-type"] == "taskList"
        else { return nil }
        // After the first closing tag, only clipboard wrapping may remain. No second fragment.
        let ending = #"\A\#(gap)(?:<!--EndFragment-->\#(gap))?(?:</body>\#(gap))?(?:</html>\#(gap))?\z"#
        guard let fragment = String(data: html, encoding: .utf8),
              let close = fragment.range(of: "</\(tag)>", options: .literal),
              fragment[close.upperBound...].range(of: ending, options: .regularExpression) != nil else { return nil }
        return count
    }

    /// A note's own pasteboard type: a selection copied or cut from a note, as the note's Markdown (cards as their
    /// link lines, pictures as their picture lines) with the note's folder and id, so a paste into a note rebuilds
    /// them. Other apps get plain text (`plainText`) beside it.
    static let fragmentType = NSPasteboard.PasteboardType("tech.edgetr.petal.note-fragment")

    /// A copied selection: its Markdown, the folder, id and notes root of the note it came from, and every
    /// picture's bytes in the order of its picture lines (pictures travel as bytes, like a pasted screenshot).
    /// Written as a binary property list, only when asked for (FragmentProvider), at most `fragmentLimit` bytes.
    struct Fragment: Codable, Equatable {
        var markdown: String
        var folder: String
        var note: String
        var root: String = ""
        var pictures: [Data] = []
    }

    /// About 100 MB: past it, the copy is refused (a cut deletes nothing). Lowered by checks.
    nonisolated(unsafe) static var fragmentLimit = 100 * 1024 * 1024

    nonisolated static func encode(_ fragment: Fragment) -> Data? {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try? encoder.encode(fragment)
    }

    nonisolated static func decode(_ data: Data) -> Fragment? { try? PropertyListDecoder().decode(Fragment.self, from: data) }

    /// What a picture that can't be pasted becomes: a short line of words, never a link to something else.
    static func unpasted(_ caption: String) -> NoteBlock { .text(NoteText.unpasted(caption)) }

    /// What other apps get for a copied selection: its words, a card as its address, a picture as its caption (or
    /// nothing); never a picture's folder or file name.
    static func plainText(_ blocks: [NoteBlock]) -> String {
        blocks.compactMap { block -> String? in
            switch block {
            case .image(_, let caption): caption.isEmpty ? nil : caption
            case .link(let url): url
            default: block.markdown
            }
        }.joined(separator: "\n")
    }

    @MainActor static func blocks(_ text: NSAttributedString) -> [NoteBlock] {
        let ns = text.string as NSString
        var blocks: [NoteBlock] = []
        var location = 0
        repeat {
            let range = ns.lineRange(for: NSRange(location: location, length: 0))
            var content = range
            if content.length > 0, ns.character(at: content.location + content.length - 1) == 10 { content.length -= 1 }
            blocks.append(contentsOf: split(text, content))
            location = range.location + range.length
        } while location < ns.length
        // A last line ending in a newline: one more, empty line.
        if ns.length > 0, ns.character(at: ns.length - 1) == 10 { blocks.append(.text("")) }
        return blocks
    }

    /// One line of the editor as the note's lines: a card or picture is a line of its own, so words typed before or
    /// after one (or a line joined to it by deleting the newline between) become lines of their own beside it,
    /// never lost.
    @MainActor private static func split(_ text: NSAttributedString, _ range: NSRange) -> [NoteBlock] {
        var cards: [(at: Int, block: NoteBlock)] = []
        text.enumerateAttribute(.attachment, in: range) { value, run, _ in
            guard let attachment = value as? NSTextAttachment else { return }
            for at in run.location..<run.location + run.length {
                if let link = attachment.attachmentCell as? LinkCell { cards.append((at, .link(link.url))) }
                if let picture = attachment.attachmentCell as? PictureCell { cards.append((at, .image(path: picture.path, caption: picture.caption))) }
            }
        }
        guard !cards.isEmpty else { return [block(text, range)] }
        var out: [NoteBlock] = []
        var start = range.location
        func words(upTo end: Int) {
            let piece = NSRange(location: start, length: end - start)
            guard piece.length > 0 else { return }
            let string = (text.string as NSString).substring(with: piece).replacingOccurrences(of: "\u{FFFC}", with: "")
            if !string.trimmingCharacters(in: .whitespaces).isEmpty { out.append(block(text, piece)) }
        }
        for card in cards {
            words(upTo: card.at)
            out.append(card.block)
            start = card.at + 1
        }
        words(upTo: range.location + range.length)
        return out
    }

    @MainActor private static func block(_ text: NSAttributedString, _ range: NSRange) -> NoteBlock {
        // An empty line: its own newline says whether it's Petal's ink; anything else empty is an empty line.
        guard range.length > 0 else {
            let own = range.location < text.length ? text.attribute(line, at: range.location, effectiveRange: nil) as? String : nil
            return own == "ink" ? .ink("") : .text("")
        }
        let kind = text.attribute(line, at: range.location, effectiveRange: nil) as? String ?? "text"
        // The attachment that makes the line what it is.
        var cell: NSTextAttachmentCellProtocol?
        if range.length > 0, let attachment = text.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment {
            cell = attachment.attachmentCell
        }
        if let link = cell as? LinkCell { return .link(link.url) }
        if let picture = cell as? PictureCell { return .image(path: picture.path, caption: picture.caption) }
        var words = range
        if let check = cell as? CheckCell {
            words = NSRange(location: range.location + 1, length: max(0, range.length - 1))
            let ns = text.string as NSString
            if words.length > 0, ns.character(at: words.location) == 32 { words.location += 1; words.length -= 1 }
            if check.literal { return .check(check.done, NoteText.taskMarkdown(ns.substring(with: words))) }
            return .check(check.done, markdown(text, words))
        }
        let written = markdown(text, words)
        switch kind {
        case "h1": return .heading(1, written)
        case "h2": return .heading(2, written)
        case "h3": return .heading(3, written)
        case "ink": return .ink(written)
        default: return NoteBlock.parse(written).isPlainLine ? .text(written) : NoteBlock.parse(written)
        }
    }

    /// A range's words with its link runs as Markdown links (a bare address stays bare). Stray attachments drop out.
    private static func markdown(_ text: NSAttributedString, _ range: NSRange) -> String {
        var out = ""
        text.enumerateAttributes(in: range) { attrs, run, _ in
            var words = (text.string as NSString).substring(with: run).replacingOccurrences(of: "\u{FFFC}", with: "")
            if let url = (attrs[.link] as? URL)?.absoluteString ?? attrs[.link] as? String, !words.isEmpty, words != url {
                words = "[\(words)](\(url))"
            }
            out += words
        }
        return out
    }
}

private extension NoteBlock {
    /// Typed as words, a line that reads as a heading, checkbox or card stays words until the editor makes it one.
    var isPlainLine: Bool {
        switch self {
        case .text, .bullet: true
        default: false
        }
    }
}

// MARK: - Attachments

/// A checkbox at the start of a line; clicking it ticks it.
final class CheckCell: NSTextAttachmentCell {
    var done: Bool
    let color: NSColor
    let literal: Bool

    init(done: Bool, color: NSColor, literal: Bool = false) {
        self.literal = literal
        self.done = done
        self.color = color
        super.init(textCell: "")
    }
    required init(coder: NSCoder) { fatalError() }

    override func cellSize() -> NSSize { NSSize(width: 15, height: 15) }
    override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: -2.5) }

    override func draw(withFrame frame: NSRect, in view: NSView?) {
        let box = NSRect(x: frame.minX + 0.5, y: frame.minY + 1, width: 13, height: 13)
        let path = NSBezierPath(roundedRect: box, xRadius: Radius.chip, yRadius: Radius.chip)
        if done {
            color.setFill()
            path.fill()
            let tick = NSBezierPath()
            let flip: CGFloat = view?.isFlipped == true ? 1 : -1
            tick.move(to: NSPoint(x: box.minX + 3.2, y: box.midY))
            tick.line(to: NSPoint(x: box.minX + 5.6, y: box.midY + 2.6 * flip))
            tick.line(to: NSPoint(x: box.maxX - 3, y: box.midY - 3 * flip))
            tick.lineWidth = 1.7
            tick.lineCapStyle = .round
            tick.lineJoinStyle = .round
            NSColor.white.setStroke()
            tick.stroke()
        } else {
            NSColor(white: 0, alpha: 0.32).setStroke()
            path.lineWidth = 1.2
            path.stroke()
        }
    }

    override func wantsToTrackMouse() -> Bool { true }

    override func trackMouse(with event: NSEvent, in frame: NSRect, of view: NSView?, atCharacterIndex index: Int, untilMouseUp flag: Bool) -> Bool {
        guard event.type == .leftMouseDown, let text = view as? NoteTextView else { return false }
        text.toggleCheck(at: index)
        return true
    }
}

/// A link alone on its line, as a card: the page's title, its site and the site's icon.
final class LinkCell: NSTextAttachmentCell {
    let url: String
    init(url: String) {
        self.url = url
        super.init(textCell: "")
    }
    required init(coder: NSCoder) { fatalError() }

    override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect, glyphPosition position: NSPoint,
                            characterIndex charIndex: Int) -> NSRect {
        NSRect(x: 0, y: -6, width: max(120, textContainer.size.width - textContainer.lineFragmentPadding * 2 - 2), height: 46)
    }
    override func cellBaselineOffset() -> NSPoint { NSPoint(x: 0, y: -6) }

    override func draw(withFrame frame: NSRect, in view: NSView?) {
        let card = frame.insetBy(dx: 0.5, dy: 2)
        let shape = NSBezierPath(roundedRect: card, xRadius: Radius.control, yRadius: Radius.control)
        NSColor(white: 1, alpha: 0.75).setFill()
        shape.fill()
        NSColor(white: 0, alpha: 0.12).setStroke()
        shape.lineWidth = 0.5
        shape.stroke()
        let icon = NSRect(x: card.minX + 9, y: card.midY - 15, width: 30, height: 30)
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: icon, xRadius: Radius.chip, yRadius: Radius.chip).addClip()   // inside the card's corner
        if let image = MainActor.assumeIsolated({ Sites.shared.cachedIcon(url) }) {
            NSColor.white.setFill()
            icon.fill()
            image.draw(in: icon.insetBy(dx: 3, dy: 3), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        } else {
            NSColor(white: 0.85, alpha: 1).setFill()
            icon.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        let title = MainActor.assumeIsolated { LinkPreviews.shared.title(url) } ?? NoteText.shortAddress(url)
        let host = NoteText.host(url)
        let left = icon.maxX + 9
        let words = NSRect(x: left, y: card.minY, width: card.maxX - left - 9, height: card.height)
        let titleAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: TextSize.callout, weight: .medium), .foregroundColor: NSColor(white: 0.13, alpha: 1)]
        let siteAttrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: TextSize.callout), .foregroundColor: NSColor(white: 0.38, alpha: 1)]
        let flipped = view?.isFlipped ?? true
        let top = flipped ? words.midY - 15 : words.midY + 1
        let bottom = flipped ? words.midY + 1 : words.midY - 15
        (title as NSString).draw(with: NSRect(x: left, y: top, width: words.width, height: 15), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin], attributes: titleAttrs)
        (host as NSString).draw(with: NSRect(x: left, y: bottom, width: words.width, height: 15), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin], attributes: siteAttrs)
    }

    override func wantsToTrackMouse() -> Bool { true }
    override func trackMouse(with event: NSEvent, in frame: NSRect, of view: NSView?, atCharacterIndex index: Int, untilMouseUp flag: Bool) -> Bool {
        guard event.type == .leftMouseDown, event.clickCount == 1, NoteTasks.web(url) != nil else { return false }
        MainActor.assumeIsolated { NoteTasks.openWeb(url) }
        return true
    }
}

/// A picture beside the note (pasted or dropped), with its caption.
/// The folder a note's file is in, shared by its editor and every picture in it: when the note moves, the editor
/// changes it once and every picture reads its link from the new folder (nothing is stored per picture).
final class NoteFolder {
    var url: URL
    init(_ url: URL) { self.url = url }
}

final class PictureCell: NSTextAttachmentCell {
    let path: String
    /// The note's folder its link is read from, as it is now (shared with its editor).
    let note: NoteFolder
    let caption: String
    var folder: URL { note.url }
    /// Where its link leads now (nil: out of the notes' root, absolute, or a web address; never read).
    var leadsTo: String? { NotePictures.target(path, in: note.url) }
    init(path: String, folder: NoteFolder, caption: String) {
        self.path = path
        self.note = folder
        self.caption = caption
        super.init(textCell: "")
    }
    required init(coder: NSCoder) { fatalError() }

    private var picture: NSImage? { MainActor.assumeIsolated { NotePictures.shared.image(path, in: folder) } }

    private func size(width: CGFloat) -> NSSize {
        // The image, or its size as last decoded while it's evicted (so a re-read never changes the layout).
        let known = picture?.size ?? leadsTo.flatMap { key in MainActor.assumeIsolated { NotePictures.shared.size(key) } }
        guard let known, known.width > 0 else { return NSSize(width: width, height: 96) }
        return NSSize(width: width, height: min(200, max(60, width * known.height / known.width)))
    }

    override func cellFrame(for textContainer: NSTextContainer, proposedLineFragment lineFrag: NSRect, glyphPosition position: NSPoint,
                            characterIndex charIndex: Int) -> NSRect {
        let size = size(width: max(120, textContainer.size.width - textContainer.lineFragmentPadding * 2 - 2))
        return NSRect(x: 0, y: -6, width: size.width, height: size.height + 12)
    }

    override func draw(withFrame frame: NSRect, in view: NSView?) {
        let rect = frame.insetBy(dx: 0, dy: 6)
        let shape = NSBezierPath(roundedRect: rect, xRadius: Radius.control, yRadius: Radius.control)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        if let image = picture {
            image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
        } else {
            NSColor(white: 0, alpha: 0.06).setFill()
            rect.fill()
            // Broken (it leads out of the notes, or isn't there): a mark, never another file.
            if MainActor.assumeIsolated({ NotePictures.shared.isBroken(path, in: folder) }),
               let mark = NSImage(systemSymbolName: "photo.badge.exclamationmark", accessibilityDescription: "Picture can't be shown") {
                let size = NSSize(width: 22, height: 18)
                mark.draw(in: NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height),
                          from: .zero, operation: .sourceOver, fraction: 0.35, respectFlipped: true, hints: nil)
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        NSColor(white: 0, alpha: 0.15).setStroke()
        shape.lineWidth = 0.5
        shape.stroke()
        guard !caption.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: TextSize.caption), .foregroundColor: NSColor.white]
        let size = (caption as NSString).size(withAttributes: attrs)
        let flipped = view?.isFlipped ?? true
        let chip = NSRect(x: rect.minX + 8, y: flipped ? rect.maxY - 6 - size.height - 2 : rect.minY + 6, width: min(rect.width - 16, size.width + 12), height: size.height + 2)
        NSColor(white: 0, alpha: 0.38).setFill()
        NSBezierPath(roundedRect: chip, xRadius: Radius.chip, yRadius: Radius.chip).fill()
        (caption as NSString).draw(with: chip.insetBy(dx: 6, dy: 1), options: [.truncatesLastVisibleLine, .usesLineFragmentOrigin], attributes: attrs)
    }
}

// MARK: - The editor

/// The note's text view: Markdown made paper. "# " at the start of a line makes a heading, "[] " a checkbox; Return on
/// a checkbox line starts another (on an empty one, it ends the list); an address pasted alone becomes a card;
/// pictures pasted or dropped are saved beside the note. Petal's ink has a line down its left.
final class NoteTextView: NSTextView {
    var style = NoteRich.Style(ink: .black, dim: .gray, petal: .black, accent: .systemBlue)
    var changed: () -> Void = {}
    /// Helpers (NoteHelpers): Return at the end of a line that calls one runs it; the names the @ menu offers and
    /// chips bind to; the notebook's color the mentions are drawn in. The @ menu and the chips' state.
    /// Answers whether the line was sent (it leaves the writing and becomes a bubble): false, Return makes a new line.
    var helperReturn: (String, NoteLine) -> Bool = { _, _ in false }
    /// Which lines may run on Return, by their identity here (`NoteLine.mark`, an attribute on the line's characters),
    /// never by their words: a line the person typed or pasted into gets a new mark that can run; undo, redo and text
    /// from outside take the mark off the lines they touch and never give one; an automatic correction (spelling,
    /// capitals, a text replacement) neither gives nor takes one: it only changes what the person just typed. In
    /// memory only.
    private(set) var runnable: Set<String> = []
    /// The changes about to be made (where, in the text after them, what's inserted, whether the person made it, and
    /// whether it was an automatic correction), read in `didChangeText`.
    private var pendingEdits: [(location: Int, inserted: String, person: Bool, correction: Bool)] = []
    /// A sent line being taken out of the writing (`sendLine`): Petal's own change, which marks nothing.
    private var sending = false
    /// Inside an automatic correction (spelling, quotes, dashes): not the person's typing.
    private var correcting = false
    /// Inside a change made through Accessibility or a literal checklist import:
    /// not the person's typing, so it never makes a line one Return runs.
    private var setFromOutside = 0
    var mentionNames: () -> (notes: [String], notebooks: [String], place: String) = { ([], [], "") }
    var tint = NoteInk.RGB(r: 0, g: 0.48, b: 1)
    let mentions = MentionState()
    /// The note's folder, which its picture links are read from.
    /// Shared with every picture in this editor's text (NoteFolder).
    let folderRef = NoteFolder(URL(fileURLWithPath: "/"))
    var noteFolder: URL {
        get { folderRef.url }
        set {
            guard newValue != folderRef.url else { return }
            folderRef.url = newValue
            // The note moved: its pictures lead somewhere else now; the holding rule weighed again first, then they're
            // laid out and drawn again, the text and the selection untouched.
            MainActor.assumeIsolated { NotePictures.shared.editorChanged() }
            repictured()
        }
    }
    /// This editor's own undo history (never the window's, shared with other papers), cleared whenever its text
    /// comes from outside. The Edit menu's Undo and Redo reach it through the delegate (`undo(for:)`).
    let history = UndoManager()

    /// What a note editor's delegate answers for `undoManager(for:)`: the editor's own history.
    static func undo(for view: NSTextView) -> UndoManager? { (view as? NoteTextView)?.history }

    /// Text that came from outside (a sync, a tool, a reload): it replaces what's here and the undo history goes, so
    /// ⌘Z never applies an old range to new text.
    func replaceFromOutside(_ text: NSAttributedString) {
        textStorage?.setAttributedString(text)
        // Every line came from outside: none can run.
        runnable.removeAll()
        history.removeAllActions()
        MainActor.assumeIsolated { NotePictures.shared.editorChanged() }
    }

    /// What the person changes (typing, pasting, deleting, undoing) is recorded before it's made; text from outside
    /// (`replaceFromOutside`) never comes through here.
    override func shouldChangeText(inRanges affectedRanges: [NSValue], replacementStrings: [String]?) -> Bool {
        let allowed = super.shouldChangeText(inRanges: affectedRanges, replacementStrings: replacementStrings)
        if allowed, let replacementStrings { record(affectedRanges.map(\.rangeValue), replacementStrings) }
        return allowed
    }

    override func shouldChangeText(in affectedCharRange: NSRange, replacementString: String?) -> Bool {
        let before = pendingEdits.count
        let allowed = super.shouldChangeText(in: affectedCharRange, replacementString: replacementString)
        if allowed, pendingEdits.count == before, let replacementString { record([affectedCharRange], [replacementString]) }
        return allowed
    }

    private func record(_ ranges: [NSRange], _ strings: [String]) {
        // The person's own change: not an undo or redo, not an automatic correction, not text set through Accessibility.
        let undoing = history.isUndoing || history.isRedoing
        let person = !undoing && !correcting && setFromOutside == 0 && !sending
        // A correction of what the person just typed (never one made inside an undo, or through Accessibility).
        let correction = correcting && !undoing && setFromOutside == 0
        var delta = 0
        for (range, text) in zip(ranges, strings).sorted(by: { $0.0.location < $1.0.location }) {
            pendingEdits.append((range.location + delta, text, person, correction))
            delta += (text as NSString).length - range.length
        }
    }

    func literalTask(at index: Int) -> Bool {
        guard let storage = textStorage, index >= 0, index < storage.length else { return false }
        let start = (storage.string as NSString).lineRange(for: NSRange(location: index, length: 0)).location
        let attachment = storage.attribute(.attachment, at: start, effectiveRange: nil) as? NSTextAttachment
        return (attachment?.attachmentCell as? CheckCell)?.literal == true
    }

    override func handleTextCheckingResults(_ results: [NSTextCheckingResult], forRange range: NSRange, types checkingTypes: NSTextCheckingTypes,
                                            options: [NSSpellChecker.OptionKey: Any] = [:], orthography: NSOrthography, wordCount: Int) {
        let allowed = results.filter { !literalTask(at: $0.range.location) }
        asCorrection {
            super.handleTextCheckingResults(allowed, forRange: range, types: checkingTypes, options: options, orthography: orthography, wordCount: wordCount)
        }
    }

    /// A change macOS makes by itself as the person types (a word corrected, a text replacement, a capital, an inline
    /// prediction taken away): made as an automatic correction, which keeps a line's mark and never gives one.
    func asCorrection(_ change: () -> Void) {
        correcting = true
        defer { correcting = false }
        change()
    }

    // Text and selections set through Accessibility: each one changes the editor as before, but as text from
    // outside (`setFromOutside`), whichever of AppKit's two ways in it arrives by.
    private func fromOutside(_ change: () -> Void) {
        setFromOutside += 1
        defer { setFromOutside -= 1 }
        change()
    }

    override func setAccessibilityValue(_ value: Any?) { fromOutside { super.setAccessibilityValue(value) } }
    override func setAccessibilitySelectedText(_ text: String?) { fromOutside { super.setAccessibilitySelectedText(text) } }
    override func setAccessibilitySelectedTextRange(_ range: NSRange) { fromOutside { super.setAccessibilitySelectedTextRange(range) } }
    override func setAccessibilitySelectedTextRanges(_ ranges: [NSValue]?) { fromOutside { super.setAccessibilitySelectedTextRanges(ranges) } }
    @available(macOS, deprecated: 10.10)
    override func accessibilitySetValue(_ value: Any?, forAttribute attribute: NSAccessibility.Attribute) {
        fromOutside { super.accessibilitySetValue(value, forAttribute: attribute) }
    }

    /// The lines a change touched lose their mark (they can't run any more); the lines the person's own typing or
    /// pasting put characters on get a new one that can (NoteHelp.editedLines).
    private func remark(_ edits: [(location: Int, inserted: String, person: Bool, correction: Bool)]) {
        guard let storage = textStorage else { return }
        let text = string
        for edit in edits {
            for (line, marks) in NoteHelp.editedLines(after: text, location: edit.location, inserted: edit.inserted, person: edit.person)
            where NSMaxRange(line) <= storage.length {
                if edit.correction {
                    // An automatic correction (a word corrected or capitalized as the person typed it): the line keeps
                    // the mark it had, over all of it again, still runnable if it was; it never gains one.
                    var kept: String?
                    storage.enumerateAttribute(NoteLine.key, in: line) { value, _, stop in
                        if let mark = value as? String, runnable.contains(mark) { kept = mark; stop.pointee = true }
                    }
                    guard let kept, line.length > 0 else { continue }
                    storage.removeAttribute(NoteLine.key, range: line)
                    storage.addAttribute(NoteLine.key, value: kept, range: line)
                    continue
                }
                storage.enumerateAttribute(NoteLine.key, in: line) { value, _, _ in if let old = value as? String { runnable.remove(old) } }
                storage.removeAttribute(NoteLine.key, range: line)
                guard marks, line.length > 0 else { continue }
                let mark = UUID().uuidString
                storage.addAttribute(NoteLine.key, value: mark, range: line)
                runnable.insert(mark)
            }
        }
        typingAttributes[NoteLine.key] = nil
    }

    /// The line `range` (without its break) as one that may run now: its one mark, over all of it, still runnable.
    func runnableLine(_ range: NSRange) -> NoteLine? {
        guard let storage = textStorage, range.length > 0, NSMaxRange(range) <= storage.length else { return nil }
        var whole = NSRange()
        guard let mark = storage.attribute(NoteLine.key, at: range.location, longestEffectiveRange: &whole, in: range) as? String,
              whole == range, runnable.contains(mark) else { return nil }
        return NoteLine(mark: mark, view: self)
    }

    /// A line's run failed, was stopped or refused, or its follow-up never ran: it may run again, if it's still here
    /// as it was (its mark on it).
    func runnableAgain(_ mark: String) {
        guard let storage = textStorage else { return }
        var found = false
        storage.enumerateAttribute(NoteLine.key, in: NSRange(location: 0, length: storage.length)) { value, _, stop in
            if value as? String == mark { found = true; stop.pointee = true }
        }
        if found { runnable.insert(mark) }
    }

    /// Ran: the line as it is now won't run again until the person edits it.
    func ran(_ mark: String) { runnable.remove(mark) }

    /// A line sent (Return on the person's own @Petal line): its request leaves the writing, from its @Petal to the end
    /// of the line (NoteHelp.request). With nothing but blanks before it, the line stays, empty, with the cursor on it;
    /// with something before it (a task's checkbox and its tick, a heading, words, a picture), that stays exactly as
    /// it was and the cursor goes to a fresh line after it. Petal's change, not the person's: it marks nothing, and
    /// it's saved with the request in one write (`NoteHelpers.returned`). It's one undo step of its own, which ⌘Z
    /// takes back together with the typing that wrote the request (`sendUndone`): the request never comes back into
    /// the writing, and every step before it is kept.
    func sendLine(_ mark: String) {
        guard let storage = textStorage else { return }
        var found: NSRange?
        storage.enumerateAttribute(NoteLine.key, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
            if value as? String == mark { found = range; stop.pointee = true }
        }
        guard let found else { return }
        let ns = storage.string as NSString
        let whole = ns.lineRange(for: found)
        var line = whole
        if line.length > 0, ns.character(at: NSMaxRange(line) - 1) == 10 { line.length -= 1 }
        let split = NoteHelp.request(in: ns.substring(with: line))
        runnable.remove(mark)
        sending = true
        defer { sending = false }
        if hasMarkedText() { unmarkText() }
        // What leaves, and what takes its place: the whole line's words; or the request, the line kept before it and
        // a fresh line of words after it (its own break too, so the line after the kept one is plain words).
        let range: NSRange
        let replacement: NSAttributedString
        let cursor: Int
        if split.keepsBefore {
            let terminated = NSMaxRange(whole) > NSMaxRange(line)
            range = NSRange(location: line.location + split.cut, length: NSMaxRange(whole) - line.location - split.cut)
            replacement = NSAttributedString(string: terminated ? "\n\n" : "\n", attributes: NoteRich.attributes("text", style))
            cursor = range.location + 1
        } else {
            range = line
            replacement = NSAttributedString(string: "")
            cursor = line.location
        }
        let request = ns.substring(with: range)
        breakUndoCoalescing()
        guard shouldChangeText(in: range, replacementString: replacement.string) else { return }
        storage.replaceCharacters(in: range, with: replacement)
        didChangeText()
        history.registerUndo(withTarget: self) { view in MainActor.assumeIsolated { view.sendUndone(request, at: range.location, length: replacement.length) } }
        setSelectedRange(NSRange(location: cursor, length: 0))
        typingAttributes = NoteRich.attributes("text", style)
        changed()
    }

    /// ⌘Z on a send: AppKit puts the request's words back (its own step, undone with this one), and right after, the
    /// steps that typed them are undone too, until the words are no longer there: the request never comes back into
    /// the writing. (A step registered for it again on redo, so the next ⌘Z after a redo does the same.)
    func sendUndone(_ request: String, at location: Int, length: Int) {
        history.registerUndo(withTarget: self) { view in MainActor.assumeIsolated { view.sendRedone(request, at: location, length: length) } }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let size = (request as NSString).length
                for _ in 0..<12 {
                    let ns = self.string as NSString
                    guard size > 0, location + size <= ns.length, ns.substring(with: NSRange(location: location, length: size)) == request,
                          self.history.canUndo, !self.history.isUndoing, !self.history.isRedoing, self.history.groupingLevel == 0 else { return }
                    self.history.undo()
                }
            }
        }
    }

    /// ⌘⇧Z on a send: AppKit takes the words out again; the next ⌘Z is a send's again.
    func sendRedone(_ request: String, at location: Int, length: Int) {
        history.registerUndo(withTarget: self) { view in MainActor.assumeIsolated { view.sendUndone(request, at: location, length: length) } }
    }

    /// Edit on a request's bubble: its words back in the writing, as a line of the person's own at the end with the
    /// cursor after them (Return sends it again).
    func putBack(_ words: String) {
        guard let storage = textStorage else { return }
        window?.makeFirstResponder(self)
        let ns = storage.string as NSString
        let end = ns.length
        // A line of its own: the last line when it holds nothing (a blank line, the end after a break), else a new one.
        var last = ns.lineRange(for: NSRange(location: end, length: 0))
        if last.length > 0, ns.character(at: NSMaxRange(last) - 1) == 10 { last.length -= 1 }
        let blank = ns.substring(with: last).trimmingCharacters(in: .whitespaces).isEmpty
        setSelectedRange(blank ? last : NSRange(location: end, length: 0))
        typingAttributes = NoteRich.attributes("text", style)
        if !blank { insertText("\n", replacementRange: selectedRange()) }
        insertText(words, replacementRange: selectedRange())
    }

    /// Typed, pasted, undone: the pictures it contains may have changed (the holding rule weighs them again).
    override func didChangeText() {
        let edits = pendingEdits
        pendingEdits = []
        remark(edits)
        super.didChangeText()
        MainActor.assumeIsolated {
            NotePictures.shared.editorChanged()
            decorateMentions()
            updateMentionMenu()
        }
        // The placeholder comes and goes with the first character.
        if (textStorage?.length ?? 0) <= 1 { needsDisplay = true }
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        MainActor.assumeIsolated { if mentions.menu?.isVisible == true { updateMentionMenu() } }
    }

    /// The @ menu takes the arrows, Tab and Escape while it's open (Return picks, in insertNewline).
    override func doCommand(by selector: Selector) {
        let handled = MainActor.assumeIsolated { mentionCommand(selector) }
        if !handled { super.doCommand(by: selector) }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        MainActor.assumeIsolated {
            drawMentionChips()
            drawPlaceholder()
        }
    }

    /// An empty note says what it's for, faintly, where the words will go.
    static let placeholder = "Write, or type @ to ask Petal AI"

    private func drawPlaceholder() {
        guard string.isEmpty, !hasMarkedText() else { return }
        let words = NSAttributedString(string: Self.placeholder, attributes: [.font: NoteRich.Style.body, .foregroundColor: style.ink.withAlphaComponent(0.8)])
        words.draw(at: NSPoint(x: textContainerOrigin.x + (textContainer?.lineFragmentPadding ?? 0), y: textContainerOrigin.y))
    }

    /// "@Petal " on a line of its own at the end of the note, the cursor after it, as if typed (the corner's @). The
    /// line break is put in as words, never as Return, so a helper line above it never runs.
    func startPetalLine() {
        guard let storage = textStorage else { return }
        window?.makeFirstResponder(self)
        let end = storage.length
        setSelectedRange(NSRange(location: end, length: 0))
        if end > 0, !storage.string.hasSuffix("\n") { insertText("\n", replacementRange: selectedRange()) }
        typingAttributes = NoteRich.attributes("text", style)
        insertText(NoteHelp.mention(NoteHelp.petal) + " ", replacementRange: selectedRange())
        petalPicked()
    }

    /// "@Petal " was put in (picked from the @ menu, or the corner's @): the paper says what to do next.
    var petalPicked: () -> Void = {}

    /// Remove on the paper, while this editor is open: those pictures' attachments deleted here, as an edit saved
    /// like any typing (so nothing typed and not saved yet brings them back): only the attachment, and its line's
    /// break only when nothing else is on that line (NoteShelf.removalRange). One undoable change: its undo puts
    /// them back and calls `restore` (their unsaved bytes accepted again), its redo removes them again and calls
    /// `retire`. Returns how many it removed.
    @discardableResult
    func removePictures(named names: Set<String>, restore: @escaping (String) -> Void = { _ in }, retire: @escaping (String) -> Void = { _ in }) -> Int {
        guard let storage = textStorage else { return 0 }
        var ranges: [NSRange] = []
        let ns = storage.string as NSString
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let cell = (value as? NSTextAttachment)?.attachmentCell as? PictureCell, names.contains((cell.path as NSString).lastPathComponent) else { return }
            let line = ns.lineRange(for: range)
            ranges.append(NoteShelf.removalRange(attachment: range, line: line, lineText: ns.substring(with: line)))
        }
        guard !ranges.isEmpty else { return 0 }
        let undo = undoManager ?? history
        undo.beginUndoGrouping()
        // Registered first, so it runs last on undo (after the text is back): the bytes accepted again.
        Self.registerRestore(undo, target: self, restore: restore, retire: retire)
        // From the end, so earlier ranges stay where they are.
        for range in ranges.reversed() where shouldChangeText(in: range, replacementString: "") {
            storage.replaceCharacters(in: range, with: "")
            didChangeText()
        }
        undo.setActionName("Remove Picture")
        undo.endUndoGrouping()
        changed()
        return ranges.count
    }

    /// Undo of a Remove: `restore` (the pictures' bytes accepted again); its redo: `retire`, and so on. Each is given
    /// the editor's note id as it is when it runs (the note may have moved, or been given its own id, meanwhile),
    /// never a path captured when it was removed.
    private static func registerRestore(_ undo: UndoManager, target: NoteTextView, restore: @escaping (String) -> Void, retire: @escaping (String) -> Void) {
        undo.registerUndo(withTarget: target) { view in
            MainActor.assumeIsolated { restore(view.noteID) }
            let again = view.undoManager ?? view.history
            again.registerUndo(withTarget: view) { view in
                MainActor.assumeIsolated {
                    retire(view.noteID)
                    registerRestore(view.undoManager ?? view.history, target: view, restore: restore, retire: retire)
                }
            }
        }
    }

    /// Every picture laid out and drawn again (its folder changed); the paper measured again.
    func repictured() {
        guard let storage = textStorage, let layoutManager else { return }
        var any = false
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard (value as? NSTextAttachment)?.attachmentCell is PictureCell else { return }
            any = true
            layoutManager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
            layoutManager.invalidateDisplay(forCharacterRange: range)
        }
        if any { needsDisplay = true; remeasure() }
    }
    /// Measures the paper again (a picture that arrived changes its height).
    var remeasure: () -> Void = {}
    private var pictureObserver: NSObjectProtocol?

    /// The keyboard is this editor's once it's in a window (SwiftUI updates a new one before it is).
    var focusWhenIn = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let pictureObserver { NotificationCenter.default.removeObserver(pictureObserver) }
        if let redrawObserver { NotificationCenter.default.removeObserver(redrawObserver) }
        pictureObserver = nil
        redrawObserver = nil
        guard let window else { return }
        // Made for a paper being opened: it takes the keyboard as soon as it's in the paper.
        if focusWhenIn {
            focusWhenIn = false
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { if let self, self.window === window { window.makeFirstResponder(self) } } }
        }
        pictureObserver = NotificationCenter.default.addObserver(forName: NotePictures.arrived, object: nil, queue: .main) { [weak self] note in
            guard let targets = note.userInfo?["targets"] as? [String] else { return }
            MainActor.assumeIsolated { _ = self?.pictureArrived(Set(targets)) }
        }
        redrawObserver = NotificationCenter.default.addObserver(forName: NotePictures.redraw, object: nil, queue: .main) { [weak self] note in
            guard let targets = note.userInfo?["targets"] as? [String] else { return }
            MainActor.assumeIsolated { self?.pictureRedrawn(Set(targets)) }
        }
    }
    private var redrawObserver: NSObjectProtocol?

    /// Pictures read again after eviction: their cells drawn again only (their size is known; nothing laid out).
    func pictureRedrawn(_ targets: Set<String>) {
        guard let storage = textStorage, let layoutManager else { return }
        for range in NoteRich.pictureRanges(in: storage, targets: targets) { layoutManager.invalidateDisplay(forCharacterRange: range) }
    }

    /// A picture this editor shows arrived (or turned out broken): its attachment laid out, measured and drawn again,
    /// and the paper measured again. Returns the ranges it did that for.
    @discardableResult
    func pictureArrived(_ target: String) -> [NSRange] { pictureArrived([target]) }

    /// Where its pictures' links lead now: what keeps their bytes held while it's open.
    var pictureKeys: Set<String> {
        guard let storage = textStorage else { return [] }
        var keys: Set<String> = []
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, _, _ in
            if let key = ((value as? NSTextAttachment)?.attachmentCell as? PictureCell)?.leadsTo { keys.insert(key) }
        }
        return keys
    }

    /// How many times this editor scanned its pictures for arrivals (one scan per batch).
    private(set) var scans = 0

    @discardableResult
    func pictureArrived(_ targets: Set<String>) -> [NSRange] {
        guard let storage = textStorage, let layoutManager else { return [] }
        scans += 1
        let ranges = NoteRich.pictureRanges(in: storage, targets: targets)
        guard !ranges.isEmpty else { return [] }
        for range in ranges {
            layoutManager.invalidateLayout(forCharacterRange: range, actualCharacterRange: nil)
            layoutManager.invalidateDisplay(forCharacterRange: range)
        }
        if let textContainer { layoutManager.ensureLayout(for: textContainer) }
        needsDisplay = true
        remeasure()
        return ranges
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let layoutManager, let textContainer, let storage = textStorage, storage.length > 0 else { return }
        style.accent.withAlphaComponent(0.4).setFill()
        storage.enumerateAttribute(NoteRich.line, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value as? String == "ink" else { return }
            let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let bounds = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
            NSRect(x: textContainerOrigin.x + textContainer.lineFragmentPadding, y: bounds.minY + textContainerOrigin.y + 1, width: 2, height: bounds.height - 2).fill()
        }
    }

    /// A checkbox ticked or unticked: an undoable change (its undo toggles it back and registers the redo), saved and
    /// drawn again whichever way it goes.
    func toggleCheck(at index: Int) {
        guard let storage = textStorage, index < storage.length,
              let attachment = storage.attribute(.attachment, at: index, effectiveRange: nil) as? NSTextAttachment,
              let cell = attachment.attachmentCell as? CheckCell else { return }
        cell.done.toggle()
        let line = (storage.string as NSString).lineRange(for: NSRange(location: index, length: 0))
        storage.addAttribute(NoteRich.line, value: cell.done ? "check1" : "check0", range: line)
        layoutManager?.invalidateDisplay(forCharacterRange: NSRange(location: index, length: 1))
        let undo = undoManager ?? history
        undo.registerUndo(withTarget: self) { view in MainActor.assumeIsolated { view.toggleCheck(at: index) } }
        undo.setActionName(cell.done ? "Tick" : "Untick")
        changed()
    }

    private var lineKind: String {
        guard let storage = textStorage else { return "text" }
        let ns = storage.string as NSString
        let line = ns.lineRange(for: NSRange(location: min(selectedRange().location, ns.length), length: 0))
        if line.location < storage.length { return storage.attribute(NoteRich.line, at: line.location, effectiveRange: nil) as? String ?? "text" }
        return typingAttributes[NoteRich.line] as? String ?? "text"
    }

    private var lineRange: NSRange {
        let ns = (textStorage?.string ?? "") as NSString
        return ns.lineRange(for: NSRange(location: min(selectedRange().location, ns.length), length: 0))
    }

    override func insertNewline(_ sender: Any?) {
        // The @ menu open: Return picks what's selected in it.
        if MainActor.assumeIsolated({ pickMention() }) { return }
        // macOS's inline prediction (its suggestion after the cursor, shown as marked text) isn't the person's: Return
        // there ends it, so the line is what they typed and the cursor is at its end.
        dismissPrediction()
        // Return at the very end of a line of the person's own that calls a helper (only here, their own key): it's
        // sent, and leaves the writing (NoteHelpers.returned takes it out, with the request, in one write). A bare
        // "@Petal" isn't sent: it says what to do, and Return makes a new line.
        if let calling = MainActor.assumeIsolated({ helperLine() }) {
            if !NoteHelp.bare(calling.words), helperReturn(calling.words, calling.line) { return }
            if NoteHelp.bare(calling.words) { _ = helperReturn(calling.words, calling.line) }
        }
        let kind = lineKind
        let line = lineRange
        let words = ((textStorage?.string ?? "") as NSString).substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FFFC}")))
        if kind.hasPrefix("check"), words.isEmpty {
            // Return on an empty checkbox ends the list: the line becomes words.
            replace(line: line, with: NSAttributedString(string: "", attributes: NoteRich.attributes("text", style)), kind: "text")
            return
        }
        super.insertNewline(sender)
        let next = kind.hasPrefix("check") ? "check0" : "text"
        typingAttributes = NoteRich.attributes(next, style)
        if next == "check0" {
            let box = NSTextAttachment()
            box.attachmentCell = CheckCell(done: false, color: style.accent)
            let start = NSMutableAttributedString(attachment: box)
            start.append(NSAttributedString(string: " "))
            start.addAttributes(NoteRich.attributes("check0", style), range: NSRange(location: 0, length: start.length))
            insertText(start, replacementRange: selectedRange())
        } else {
            // The new line is words, whatever the one before was (a heading).
            let here = lineRange
            if here.length == 0 || (textStorage?.string as NSString?)?.substring(with: here) == "\n" {
                textStorage?.addAttributes(NoteRich.attributes("text", style), range: NSRange(location: here.location, length: min(here.length, (textStorage?.length ?? 0) - here.location)))
            }
        }
        changed()
    }

    /// An inline prediction showing at the cursor (marked text that starts where the cursor is): taken away, as an
    /// automatic change (it keeps the line's mark and never gives one). A composition the person is typing (an input
    /// method's, with the cursor inside or after it) is left alone.
    private func dismissPrediction() {
        guard hasMarkedText() else { return }
        let marked = markedRange()
        guard marked.location != NSNotFound, marked.length > 0, selectedRange() == NSRange(location: marked.location, length: 0) else { return }
        asCorrection {
            setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: marked)
            unmarkText()
        }
        inputContext?.discardMarkedText()
        setSelectedRange(NSRange(location: marked.location, length: 0))
    }

    private func replace(line: NSRange, with text: NSAttributedString, kind: String) {
        var range = line
        if range.length > 0, ((textStorage?.string ?? "") as NSString).character(at: range.location + range.length - 1) == 10 { range.length -= 1 }
        guard shouldChangeText(in: range, replacementString: text.string) else { return }
        textStorage?.replaceCharacters(in: range, with: text)
        didChangeText()
        setSelectedRange(NSRange(location: range.location + text.length, length: 0))
        // What's typed next keeps the line's kind, even on a line left empty ("# " typed alone is an empty heading).
        typingAttributes = NoteRich.attributes(kind, style)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        guard (string as? String) == " " else { return }
        // Markdown typed at the start of a line becomes what it says.
        let line = lineRange
        let text = ((textStorage?.string ?? "") as NSString).substring(with: line)
        let bare = text.hasSuffix("\n") ? String(text.dropLast()) : text
        let marks: [(String, String)] = [("- [ ] ", "check0"), ("### ", "h3"), ("[ ] ", "check0"), ("## ", "h2"), ("[] ", "check0"), ("# ", "h1"), ("> ", "ink")]
        guard lineKind == "text",
              let (mark, kind) = marks.first(where: { bare.hasPrefix($0.0) && selectedRange().location == line.location + $0.0.utf16.count })
        else { return }
        let rest = String(bare.dropFirst(mark.count))
        let made = NSMutableAttributedString()
        if kind == "check0" {
            let box = NSTextAttachment()
            box.attachmentCell = CheckCell(done: false, color: style.accent)
            made.append(NSAttributedString(attachment: box))
            made.append(NSAttributedString(string: " "))
        }
        made.append(NSAttributedString(string: rest))
        made.addAttributes(NoteRich.attributes(kind, style), range: NSRange(location: 0, length: made.length))
        replace(line: line, with: made, kind: kind)
        changed()
    }

    // MARK: Pasting and dropping

    /// The note this editor shows (its id): whether a pasted picture is already its own.
    var noteID = ""

    /// What a copy did: written, nothing selected, or refused (its pictures past the size bound: nothing written,
    /// and a cut deletes nothing).
    enum CopyResult: Equatable { case copied, nothing, tooMany, loading }

    /// Said on the paper when a copy is refused.
    static let tooManyPictures = "Too many pictures to copy at once."
    /// Said when a cut is refused because a picture in it hasn't loaded (a copy writes it as a line instead).
    static let stillLoading = "A picture is still loading. Try again in a moment."
    var say: (String) -> Void = { _ in }

    /// The selection, written at once as the note's own fragment and as plain text for other apps, with no disk
    /// access: each picture's bytes as held (an open editor holds those of every picture it contains once loaded);
    /// one not loaded yet is copied as "(A picture couldn't be copied.)". Past the size bound, nothing is written.
    /// The fragment is offered lazily (FragmentProvider), encoded from these bytes only when a note pastes it.
    /// `cutting`: a cut never takes a picture whose bytes aren't in memory yet (it would be lost): refused, nothing
    /// written.
    @discardableResult
    func copySelection(to board: NSPasteboard, cutting: Bool = false) -> CopyResult {
        let range = selectedRange()
        guard range.length > 0, let storage = textStorage, NSMaxRange(range) <= storage.length else { return .nothing }
        let blocks = NoteRich.blocks(storage.attributedSubstring(from: range))
        var bytes: [Int: Data] = [:]
        var pictures = 0
        for (index, block) in blocks.enumerated() {
            guard case .image(let path, _) = block else { continue }
            pictures += 1
            guard let key = NotePictures.target(path, in: noteFolder), let held = MainActor.assumeIsolated({ NotePictures.shared.bytes(key) }) else { continue }
            bytes[index] = held
        }
        if cutting, bytes.count < pictures { return .loading }
        guard let body = NoteShelf.fragmentBody(blocks, bytes: bytes, limit: NoteRich.fragmentLimit) else { return .tooMany }
        let fragment = NoteRich.Fragment(markdown: body.markdown, folder: noteFolder.path, note: noteID,
                                         root: noteFolder.deletingLastPathComponent().path, pictures: body.pictures)
        FragmentProvider.offer(fragment, plain: NoteRich.plainText(blocks), on: board)
        return .copied
    }

    override func copy(_ sender: Any?) {
        switch copySelection(to: .general) {
        case .copied: break
        case .tooMany: say(Self.tooManyPictures)
        case .loading: say(Self.stillLoading)
        case .nothing: super.copy(sender)
        }
    }

    override func cut(_ sender: Any?) {
        // Written, then the selection deleted, in the same step; refused (too much, or a picture still loading),
        // nothing is written or deleted.
        _ = performCut(to: .general)
    }

    /// A cut to `board`: what it did (for checks too).
    @discardableResult
    func performCut(to board: NSPasteboard) -> CopyResult {
        let result = copySelection(to: board, cutting: true)
        switch result {
        case .copied: delete(nil)
        case .tooMany: say(Self.tooManyPictures)
        case .loading: say(Self.stillLoading)
        case .nothing: super.cut(nil)
        }
        return result
    }

    /// How pictures pasted as bytes are taken by this note: the screenshot paste's path (the desk's accept: in
    /// memory and journaled at once, the file written in the background), giving each its line.
    var acceptPictures: ([(ext: String, data: Data, caption: String)]) -> [(path: String, file: URL, caption: String)]? = { _ in nil }
    /// Saves what's here now (and its journal snapshot), not a moment later.
    var flushNow: () -> Void = {}

    /// A note's fragment on the pasteboard, decoded (a binary property list of at most the size bound: its picture
    /// bytes are copied, not decoded) and put in at once over the selection, as one undoable change: its words,
    /// cards and pictures. Into the same note from the same notes folder, a picture line already pointing into this
    /// note's own folder stays as it is (NoteShelf.keepsOwnPicture); every other picture is taken from its bytes by
    /// the screenshot paste's path; their images are decoded off the main thread when drawn. Undo takes it out like
    /// any text; redo puts it back. False when there's no fragment.
    @discardableResult
    func pasteNote(from board: NSPasteboard) -> Bool {
        guard board.types?.contains(NoteRich.fragmentType) == true, let data = board.data(forType: NoteRich.fragmentType),
              let fragment = NoteRich.decode(data) else { return false }
        let range = selectedRange()
        let selected = NSMaxRange(range) <= (string as NSString).length ? (string as NSString).substring(with: range) : ""
        insertFragment(fragment, range: range, selected: selected)
        return true
    }

    private func insertFragment(_ fragment: NoteRich.Fragment, range: NSRange, selected: String) {
        var blocks = NoteBlock.blocks(fragment.markdown)
        var items: [(ext: String, data: Data, caption: String)] = []
        var at: [Int] = []
        var n = 0
        for (index, block) in blocks.enumerated() {
            guard case .image(let path, let caption) = block else { continue }
            let bytes = n < fragment.pictures.count ? fragment.pictures[n] : nil
            n += 1
            if let name = NoteShelf.keepsOwnPicture(path, noteFolder: noteFolder.path, noteID: noteID, fragmentNote: fragment.note, fragmentRoot: fragment.root) {
                blocks[index] = .image(path: NoteShelf.pictureLink(id: noteID, name: name), caption: caption)
            } else if let bytes {
                let ext = (path as NSString).pathExtension.lowercased()
                items.append((ext.isEmpty ? "png" : ext, bytes, caption))
                at.append(index)
            } else {
                blocks[index] = NoteRich.unpasted(caption)
            }
        }
        let accepted = items.isEmpty ? [] : acceptPictures(items).flatMap { $0.count == items.count ? $0 : nil }
        for (k, index) in at.enumerated() {
            guard case .image(_, let caption) = blocks[index] else { continue }
            blocks[index] = accepted.map { .image(path: $0[k].path, caption: caption) } ?? NoteRich.unpasted(caption)
        }
        let target = NoteShelf.pasteRange(at: range.location, length: range.length, selected: selected, text: string)
        insertText(NoteRich.attributed(blocks, folder: folderRef, style: style), replacementRange: target)
        if !items.isEmpty { flushNow() }
    }

    override func paste(_ sender: Any?) {
        if !pasteSpecial(from: .general) { pasteAsPlainText(sender) }
    }

    /// False leaves the paste to AppKit's plain-text path.
    func pasteSpecial(from board: NSPasteboard) -> Bool {
        if pasteNote(from: board) || pastePictures(board) { return true }
        if isEditable, selectedRanges.count == 1, board.types?.contains(.html) == true,
           let items = board.pasteboardItems, items.count == 1, let tasks = NoteRich.followUps(items[0]) {
            insertFollowUps(tasks)
            return true
        }
        guard let address = board.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              NoteText.isAddress(address), !address.contains("\n") else { return false }
        insertCard(address)
        return true
    }

    /// One attributed edit, bounded by line breaks only where a neighbour would otherwise join a task.
    /// Treat it as imported text so it can never authorize a helper on Return.
    private func insertFollowUps(_ tasks: [NoteBlock]) {
        let range = selectedRange()
        let ns = string as NSString
        let content = NSMutableAttributedString()
        let newline = NSAttributedString(string: "\n", attributes: NoteRich.attributes("text", style))
        if range.location > 0, ns.character(at: range.location - 1) != 10 { content.append(newline) }
        content.append(NoteRich.attributed(tasks, folder: folderRef, style: style, literalChecks: true))
        let caret = range.location + content.length
        if NSMaxRange(range) < ns.length, ns.character(at: NSMaxRange(range)) != 10 { content.append(newline) }
        breakUndoCoalescing()
        fromOutside { insertText(content, replacementRange: range) }
        breakUndoCoalescing()
        guard selectedRange().location == range.location + content.length else { return }
        setSelectedRange(NSRange(location: caret, length: 0))
        typingAttributes = NoteRich.attributes("check0", style)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if pastePictures(sender.draggingPasteboard) { return true }
        return super.performDragOperation(sender)
    }

    /// Pictures on the pasteboard (a screenshot, a crop, image files): handed to the desk, which reads and decodes
    /// them off the main thread and puts each on its own line where the cursor was, here or, if this editor is gone
    /// by then, at the end of the note.
    var importPictures: ((NoteImport) -> Void)?

    private func pastePictures(_ board: NSPasteboard) -> Bool {
        let kinds = ["png", "jpg", "jpeg", "gif", "heic", "tiff", "webp"]
        let files = (board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? [])
            .filter { kinds.contains($0.pathExtension.lowercased()) }
        let anyFiles = board.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        let png = files.isEmpty && !anyFiles ? board.data(forType: .png) : nil
        let tiff = files.isEmpty && !anyFiles && png == nil ? board.data(forType: .tiff) : nil
        guard !files.isEmpty || png != nil || tiff != nil, let importPictures else { return false }
        // The whole selection goes with it: replaced by the pictures when they're in, if it's still that text.
        let range = selectedRange()
        importPictures(NoteImport(files: files, png: png, tiff: tiff, at: range.location, length: range.length,
                                  selected: (string as NSString).substring(with: range)))
        return true
    }

    /// A picture saved for the note, on its own line at `at` (the end, past it; -1: at the cursor), replacing the
    /// `length` characters there when they still say `selected` (what was selected when it was pasted; text that
    /// changed meanwhile is never replaced: NoteShelf.pasteRange). False when it can't be.
    func insertPicture(path: String, file: URL, caption: String, at: Int, length: Int = 0, selected: String = "") -> Bool {
        guard let storage = textStorage else { return false }
        if at >= 0 { setSelectedRange(NoteShelf.pasteRange(at: at, length: length, selected: selected, text: storage.string)) }
        insertLine(PictureCell(path: path, folder: folderRef, caption: caption), kind: "image")
        return true
    }

    func insertCard(_ url: String) {
        // Pasted by the person: its page's title may be fetched.
        MainActor.assumeIsolated { LinkPreviews.shared.requested(url) }
        insertLine(LinkCell(url: url), kind: "link")
    }

    /// An attachment on a line of its own, at the cursor.
    private func insertLine(_ cell: NSTextAttachmentCell, kind: String) {
        let attachment = NSTextAttachment()
        attachment.attachmentCell = cell
        let line = NSMutableAttributedString()
        let at = selectedRange().location
        let ns = (textStorage?.string ?? "") as NSString
        if at > 0, ns.character(at: at - 1) != 10 { line.append(NSAttributedString(string: "\n", attributes: NoteRich.attributes("text", style))) }
        let card = NSMutableAttributedString(attachment: attachment)
        card.addAttributes(NoteRich.attributes(kind, style), range: NSRange(location: 0, length: card.length))
        line.append(card)
        line.append(NSAttributedString(string: "\n", attributes: NoteRich.attributes(kind, style)))
        insertText(line, replacementRange: selectedRange())
        typingAttributes = NoteRich.attributes("text", style)
        changed()
    }

    /// Escape where this editor isn't in a paper's own panel (Petal's viewer's margin): what it does there.
    var escape: (() -> Void)?

    /// Escape goes to the paper's window, which handles it once for every face of the note (NotePanel); in Petal's
    /// viewer's margin, which has no such panel, to the margin's own fold (`escape`).
    override func cancelOperation(_ sender: Any?) {
        if MainActor.assumeIsolated({ mentions.menu?.isVisible == true }) { MainActor.assumeIsolated { closeMentionMenu() }; return }
        if let escape { escape() } else { window?.cancelOperation(sender) }
    }
}

/// An open editor, as the desk reaches it: save what's typed now; put a picture in.
@MainActor
final class NoteEditorHandle {
    var flush: () -> Void = {}
    /// Before its notes' folder is switched away from: any input-method composition is ended (its marked text
    /// committed), the text can't be changed any more, and what's typed is saved; nothing can change after.
    var seal: () -> Void = {}
    /// Typed and not saved yet: the note is fenced against a read of the folder only then (NoteShelf.fenceEditor).
    var busy: () -> Bool = { false }
    var insert: (String, URL, String, Int, Int, String) -> Bool = { _, _, _, _, _, _ in false }
    /// Remove on the paper while this editor is open: those pictures deleted here, as typing is; undo calls the
    /// first closure (their bytes accepted again), redo the second (removed again).
    var removePictures: (Set<String>, @escaping (String) -> Void, @escaping (String) -> Void) -> Void = { _, _, _ in }
    /// Its typing not saved yet, taken to be saved with something else in one write (a helper's metadata): the text
    /// and the base it was typed on; nil when nothing waits. Its own save is called off.
    var take: () -> (body: String, base: String?)? = { nil }
    /// That one write was made: its text is what the editor's next save is made on.
    var landed: (String?) -> Void = { _ in }
    /// "@Petal " on a line of its own at the end, the cursor after it (the corner's @).
    var startPetal: () -> Void = {}
    /// A request's words back in the writing (Edit on its bubble), at the end, the cursor after them.
    var putBack: (String) -> Void = { _ in }
}

/// One @ line in an open editor, known by its identity there (a mark on its characters), never by its words: what
/// Return hands a helper. It runs once; a run that fails or is stopped, a refusal, or a follow-up never sent makes it
/// runnable again while its editor is open and the line is as it was. A restart (or a closed editor) leaves nothing
/// runnable: edit the line to run it again.
final class NoteLine: @unchecked Sendable {
    static let key = NSAttributedString.Key("petal.helperLine")
    let mark: String
    weak var view: NoteTextView?
    /// The request it was sent as (`asks:`), once it's sent: what came back is kept on it. Try again sends a request
    /// with no line in an editor (no mark, no view).
    var ask = ""

    init(mark: String, view: NoteTextView?) {
        self.mark = mark
        self.view = view
    }

    /// A request sent again with Try again: the person's press on its bubble, never a line in the writing.
    init(ask: String) {
        mark = ""
        self.ask = ask
    }

    /// Ran: it won't run again until the person edits it.
    @MainActor func take() { view?.ran(mark) }
    /// May run again (if it's still there as it was).
    @MainActor func again() { view?.runnableAgain(mark) }
    /// Sent: its words leave the writing (the editor's own change, saved with the request).
    @MainActor func leaveWriting() { if !mark.isEmpty { view?.sendLine(mark) } }
}

/// The editor in SwiftUI: the note's lines in, the note's lines out (saved a moment after the person stops typing).
struct NoteEditorView: NSViewRepresentable {
    let paper: PaperNote
    let style: NoteRich.Style
    var focus: Bool
    let height: (CGFloat) -> Void
    /// Saves what's typed, made on the given base; returns the next base (nil: refused, so the editor keeps it as
    /// typed and not saved, and tries again).
    let save: (String, String?) -> String?
    /// Hands the desk this editor (nil once it goes): to save what's typed now, and put pictures in.
    let register: (NoteEditorHandle?) -> Void
    /// Pictures pasted or dropped: the desk reads them and puts them in, here or (once this editor is gone) in the note.
    let importPictures: (NoteImport) -> Void
    /// Its typing saved and nothing waits: a newer version deferred while it was dirty is taken now.
    var idle: () -> Void = {}

    /// Whether two note ids are the same note now (an id-less note given its own is followed: NoteShelf.editorKeeps).
    var sameNote: (String, String, String) -> Bool = { a, _, b in a == b }
    /// Said on the paper (a copy refused).
    var say: (String) -> Void = { _ in }
    /// Pictures pasted as bytes (a copy from a note): taken by the screenshot paste's path.
    var acceptPictures: ([(ext: String, data: Data, caption: String)]) -> [(path: String, file: URL, caption: String)]? = { _ in nil }
    /// Escape in Petal's viewer's margin (nil in a paper's own panel, which handles Escape itself).
    var escape: (() -> Void)? = nil
    /// Back at what's saved after a refused save (the person undid it): the journal's snapshot of the refused typing
    /// is settled (`saved`: the note's file as this editor last had it).
    var settled: (String?) -> Void = { _ in }
    /// Return at the end of a line that calls a helper (@Petal): the line. True: it was sent (it leaves the writing).
    var helperReturn: (String, NoteLine) -> Bool = { _, _ in false }
    /// What the @ menu offers and the chips bind to.
    var names: () -> (notes: [String], notebooks: [String], place: String) = { ([], [], "") }
    /// "@Petal " was put in: the paper says what to do next.
    var petalPicked: () -> Void = {}
    var accent: NSColor = .controlAccentColor
    var tint = NoteInk.RGB(r: 0, g: 0.48, b: 1)

    final class Coordinator: NSObject, NSTextViewDelegate {
        /// The Edit menu's Undo and Redo (and typing's undo) use the editor's own history.
        func undoManager(for view: NSTextView) -> UndoManager? { NoteTextView.undo(for: view) }

        var saveLater: DispatchWorkItem?
        var key = ""
        var noteID = ""
        /// The file it was read from (an id-less note's id means something only with it).
        var instance = ""
        var body = ""
        /// The note's file as this editor last had it: what its edits are made on.
        var base: String?
        var parent: NoteEditorView
        /// Typed and not saved yet (NoteShelf.EditorMarker): set as the person types, cleared when the save runs.
        var marker = NoteShelf.EditorMarker()
        /// A refused save's typing is in the journal (NoteStore.journalUnsaved) and hasn't landed or been settled.
        var refusedInJournal = false
        init(_ parent: NoteEditorView) { self.parent = parent }

        @MainActor func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NoteTextView else { return }
            schedule(view)
        }

        @MainActor func schedule(_ view: NoteTextView) {
            measure(view)
            saveLater?.cancel()
            marker.typed()
            let work = DispatchWorkItem { [weak self, weak view] in
                guard let self, let view else { return }
                self.saveLater = nil
                self.saveNow(view)
            }
            saveLater = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
        }

        /// Its folder is being switched away from: the composition under way is committed, the text is no longer
        /// editable, and what's typed is saved now (`flush`), so nothing can change after it.
        @MainActor func seal(_ view: NoteTextView) {
            if view.hasMarkedText() {
                view.unmarkText()
                view.inputContext?.discardMarkedText()
            }
            view.isEditable = false
            // Whatever the composition left in the text counts as typed.
            schedule(view)
            flush(view)
        }

        /// The save runs: landed, no longer dirty, then a version that waited meanwhile is taken (the folder read
        /// again). Refused (nil: the folder switching, a drain, the paper gone), the text stays dirty and isn't taken
        /// as saved (the desk's `write` has put it in the journal under its note's id), and it's tried again shortly.
        @MainActor func saveNow(_ view: NoteTextView) {
            guard let storage = view.textStorage else { return }
            let body = NoteBlock.body(NoteRich.blocks(storage))
            var landed = true
            if body != self.body {
                if let next = parent.save(body, base) {
                    self.body = body
                    base = next
                    refusedInJournal = false
                } else {
                    landed = false
                    refusedInJournal = true
                }
            } else if refusedInJournal {
                // Undone back to what's saved: the refused typing's snapshot goes (or is replaced by the note as it is).
                refusedInJournal = false
                parent.settled(base)
            }
            _ = marker.saved(landed: landed)
            guard landed else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak view] in
                    guard let self, let view, self.marker.dirty, self.saveLater == nil else { return }
                    self.schedule(view)
                }
                return
            }
            parent.idle()
        }

        /// What's typed handed over now (closing, quitting, another version coming): a save waiting runs at once, and
        /// so does one for text still dirty with nothing waiting (a refused save between its tries), so a close or a
        /// quit never leaves typing only in the editor.
        @MainActor func flush(_ view: NoteTextView) {
            if let work = saveLater {
                saveLater = nil
                guard !work.isCancelled else { return }
                work.perform()
                work.cancel()
                return
            }
            if marker.dirty { saveNow(view) }
        }

        @MainActor func measure(_ view: NoteTextView) {
            guard let layout = view.layoutManager, let container = view.textContainer else { return }
            layout.ensureLayout(for: container)
            let used = layout.usedRect(for: container).height + view.textContainerInset.height * 2
            parent.height(ceil(used))
        }

        /// A click on a link in the note's words: only what `NoteTasks.link` lets it do (a web or mail address
        /// opens, a file goes by Open all's rule, anything else does nothing). Always handled here, so AppKit never
        /// opens one itself.
        @MainActor func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            NoteTasks.openLink(link)
            return true
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        let text = NoteTextView(frame: .zero, textContainer: container)
        text.setAccessibilityLabel("Note text")
        text.isRichText = true
        text.importsGraphics = false
        text.allowsUndo = true
        text.drawsBackground = false
        text.isAutomaticLinkDetectionEnabled = true
        text.isAutomaticQuoteSubstitutionEnabled = false
        text.isAutomaticDashSubstitutionEnabled = false
        text.textContainerInset = NSSize(width: 0, height: 2)
        text.isVerticallyResizable = true
        text.isHorizontallyResizable = false
        text.autoresizingMask = [.width]
        text.delegate = context.coordinator
        text.linkTextAttributes = [.foregroundColor: style.accent, .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand]
        text.registerForDraggedTypes([.fileURL, .png, .tiff, .string])
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.documentView = text
        load(text, context.coordinator)
        return scroll
    }

    private func load(_ text: NoteTextView, _ coordinator: Coordinator) {
        coordinator.parent = self
        text.style = style
        text.changed = { [weak coordinator, weak text] in
            guard let coordinator, let text else { return }
            MainActor.assumeIsolated { coordinator.schedule(text) }
        }
        coordinator.key = paper.key
        coordinator.noteID = paper.noteID
        coordinator.instance = paper.instance
        coordinator.body = paper.file.body
        coordinator.base = paper.revision
        text.importPictures = importPictures
        text.acceptPictures = acceptPictures
        text.escape = escape
        text.noteID = paper.noteID
        let handle = NoteEditorHandle()
        handle.flush = { [weak coordinator, weak text] in
            guard let coordinator, let text else { return }
            MainActor.assumeIsolated { coordinator.flush(text) }
        }
        handle.seal = { [weak coordinator, weak text] in
            guard let coordinator, let text else { return }
            MainActor.assumeIsolated { coordinator.seal(text) }
        }
        handle.busy = { [weak coordinator] in MainActor.assumeIsolated { coordinator?.marker.dirty == true } }
        handle.take = { [weak coordinator, weak text] in
            guard let coordinator, let text, let storage = text.textStorage else { return nil }
            return MainActor.assumeIsolated {
                guard coordinator.marker.dirty else { return nil }
                coordinator.saveLater?.cancel()
                coordinator.saveLater = nil
                let body = NoteBlock.body(NoteRich.blocks(storage))
                coordinator.body = body
                return (body, coordinator.base)
            }
        }
        handle.landed = { [weak coordinator] next in
            guard let coordinator else { return }
            MainActor.assumeIsolated {
                if let next { coordinator.base = next }
                _ = coordinator.marker.saved()
                coordinator.parent.idle()
            }
        }
        handle.insert = { [weak text] path, file, caption, at, length, selected in
            guard let text else { return false }
            return MainActor.assumeIsolated { text.insertPicture(path: path, file: file, caption: caption, at: at, length: length, selected: selected) }
        }
        handle.removePictures = { [weak text] names, restore, retire in
            guard let text else { return }
            MainActor.assumeIsolated { _ = text.removePictures(named: names, restore: restore, retire: retire) }
        }
        text.say = say
        text.petalPicked = petalPicked
        handle.startPetal = { [weak text] in MainActor.assumeIsolated { text?.startPetalLine() } }
        handle.putBack = { [weak text] words in MainActor.assumeIsolated { text?.putBack(words) } }
        text.helperReturn = helperReturn
        text.mentionNames = names
        text.tint = tint
        text.flushNow = { [weak coordinator, weak text] in
            guard let coordinator, let text else { return }
            MainActor.assumeIsolated { coordinator.flush(text) }
        }
        register(handle)
        let base = paper.url.deletingLastPathComponent()
        text.noteFolder = base
        text.remeasure = { [weak coordinator, weak text] in
            guard let coordinator, let text else { return }
            MainActor.assumeIsolated { coordinator.measure(text) }
        }
        NotePictures.shared.register(text)
        // From outside (a sync, a tool, a reload, another note): its undo history goes with the old text.
        text.replaceFromOutside(NoteRich.attributed(NoteBlock.blocks(paper.file.body), folder: text.folderRef, style: style))
        text.decorateMentions()
        text.typingAttributes = NoteRich.attributes("text", style)
        text.insertionPointColor = style.ink
        DispatchQueue.main.async { coordinator.measure(text) }
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let text = scroll.documentView as? NoteTextView else { return }
        // The callbacks follow the note (moved, renamed on disk) on every update; the text is left alone.
        text.importPictures = importPictures
        text.acceptPictures = acceptPictures
        text.escape = escape
        text.noteID = paper.noteID
        text.noteFolder = paper.url.deletingLastPathComponent()
        text.petalPicked = petalPicked
        text.helperReturn = helperReturn
        text.mentionNames = names
        text.tint = tint
        let coordinator = context.coordinator
        // Another note in this paper, or the file changed elsewhere while the person isn't typing here: read again.
        // A newer version (another Mac, another editor) taken at once by an idle editor, typing here or not; one with
        // typing not saved yet keeps it (it's saved on the file it was made on, NoteShelf.editorTakesNewer).
        let elsewhere = NoteShelf.editorTakesNewer(bodyChanged: paper.file.body != coordinator.body, dirty: coordinator.marker.dirty)
        // The same note, whatever happened to its identity since (moved, renamed, given its own id): what's typed
        // stays, and is saved through the note as it is now (this view's save), never through a key that's gone.
        let same = sameNote(coordinator.noteID, coordinator.instance, paper.noteID)
        if same {
            coordinator.parent = self
            coordinator.key = paper.key
            coordinator.noteID = paper.noteID
            if !paper.instance.isEmpty { coordinator.instance = paper.instance }
            if elsewhere {
                // The keyboard here: the cursor stays where it was (within the new text).
                let focused = text.window?.firstResponder === text
                let cursor = text.selectedRange()
                load(text, coordinator)
                if focused {
                    let kept = NoteShelf.keptSelection(location: cursor.location, length: cursor.length, newLength: (text.string as NSString).length)
                    text.setSelectedRange(NSRange(location: kept.location, length: kept.length))
                }
            }
        } else {
            // Another note: what's typed and not saved yet is saved first, into the note it was typed in and on the
            // file as it was then (a newer version on disk makes it the conflict copy beside it). Neither is lost.
            coordinator.flush(text)
            coordinator.parent = self
            load(text, coordinator)
        }
        if focus, let window = text.window, window.firstResponder !== text {
            DispatchQueue.main.async { window.makeFirstResponder(text) }
        }
        text.focusWhenIn = focus && text.window == nil
        if !focus, coordinator.marker.dirty { coordinator.flush(text) }
    }

    static func dismantleNSView(_ scroll: NSScrollView, coordinator: Coordinator) {
        if let text = scroll.documentView as? NoteTextView {
            MainActor.assumeIsolated {
                text.closeMentionMenu()
                coordinator.flush(text)
                coordinator.parent.register(nil)
                // Closed: the pictures it showed let their bytes go once nothing else needs them.
                NotePictures.shared.unregister(text)
            }
        }
    }
}


/// A note fragment offered on the pasteboard lazily: plain text at once for other apps, the fragment itself encoded
/// (a binary property list) only when something asks for it, a note pasting it. Kept until the pasteboard is done
/// with it.
final class FragmentProvider: NSObject, NSPasteboardItemDataProvider {
    nonisolated(unsafe) static var current: FragmentProvider?
    let fragment: NoteRich.Fragment
    /// How many times it was encoded (for checks: never before something asks).
    private(set) var encodes = 0

    init(_ fragment: NoteRich.Fragment) { self.fragment = fragment }

    @MainActor static func offer(_ fragment: NoteRich.Fragment, plain: String, on board: NSPasteboard) {
        let provider = FragmentProvider(fragment)
        let item = NSPasteboardItem()
        item.setDataProvider(provider, forTypes: [NoteRich.fragmentType])
        item.setString(plain, forType: .string)
        board.clearContents()
        board.writeObjects([item])
        current = provider
    }

    func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
        guard type == NoteRich.fragmentType, let data = NoteRich.encode(fragment) else { return }
        encodes += 1
        item.setData(data, forType: type)
    }

    func pasteboardFinishedWithDataProvider(_ pasteboard: NSPasteboard) {
        if Self.current === self { Self.current = nil }
    }
}
