import AppKit
import ScreenCaptureKit

/// A folder in the dock: what's in it, in the order its menu says ("Sort by").
enum Stacks {
    struct Entry: Identifiable, Hashable {
        let url: URL
        var folder = false
        var id: URL { url }
        var name: String { FileManager.default.displayName(atPath: url.path) }
    }

    static func url(_ folder: String) -> URL { URL(fileURLWithPath: (folder as NSString).expandingTildeInPath) }

    static func name(_ folder: String) -> String { FileManager.default.displayName(atPath: url(folder).path) }

    /// `sort` as DockMirror.FolderView has it: 1 name, 2 date added, 3 date modified, 4 date created, 5 kind. Reads the
    /// disk: never on the dock's thread.
    static func entries(_ folder: String, sort: Int = 2, limit: Int = 40) -> [Entry] {
        let date: URLResourceKey = switch sort { case 3: .contentModificationDateKey; case 4: .creationDateKey; default: .addedToDirectoryDateKey }
        let keys: Set<URLResourceKey> = [date, .contentModificationDateKey, .isDirectoryKey, .isPackageKey, .localizedNameKey, .localizedTypeDescriptionKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: url(folder), includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])) ?? []
        let read = urls.map { url -> (entry: Entry, name: String, kind: String, date: Date) in
            let values = try? url.resourceValues(forKeys: keys)
            let when = (values?.allValues[date] as? Date) ?? values?.contentModificationDate ?? .distantPast
            return (Entry(url: url, folder: values?.isDirectory == true && values?.isPackage != true), values?.localizedName ?? url.lastPathComponent,
                    values?.localizedTypeDescription ?? "", when)
        }
        let sorted = read.sorted { a, b in
            switch sort {
            case 1: break
            case 5: if a.kind != b.kind { return a.kind.localizedStandardCompare(b.kind) == .orderedAscending }
            default: if a.date != b.date { return a.date > b.date }
            }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
        return sorted.prefix(limit).map(\.entry)
    }

    /// The folder `stackFolders` starts with. On a Mac without it, it stands for where macOS saves screenshots.
    static let screenshots = "~/Pictures/Screenshots"

    /// Where macOS saves screenshots: its own setting, else the Desktop.
    static var screenshotsFolder: String {
        let custom = (CFPreferencesCopyAppValue("location" as CFString, "com.apple.screencapture" as CFString) as? String)
            .map { ($0 as NSString).expandingTildeInPath }
        let path = custom ?? (NSHomeDirectory() + "/Desktop")
        return path.hasPrefix(NSHomeDirectory()) ? "~" + path.dropFirst(NSHomeDirectory().count) : path
    }

    /// The folders and files that exist.
    static func resolve(_ folders: [String]) -> [String] {
        folders.map { $0 == screenshots && !FileManager.default.fileExists(atPath: url($0).path) ? screenshotsFolder : $0 }
            .filter { FileManager.default.fileExists(atPath: url($0).path) }
    }

    static var trash: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash") }

    /// Finder answers Apple events in its own time, so they're sent off the main thread.
    private static let finder = DispatchQueue(label: "petal.finder")

    /// Opens the Trash in Finder, as macOS's Dock does: Launch Services hands Finder the Trash folder, and Finder
    /// comes forward with that window, nothing else moving. (Telling Finder to `activate` through AppleScript could
    /// bring it forward before its Trash window was open, with only the desktop in front, which macOS takes for a
    /// click on the wallpaper when "Click wallpaper to reveal desktop" is on: every window slid away.)
    static func openTrash() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.addsToRecentItems = false
        NSWorkspace.shared.open(trash, configuration: configuration)
    }

    static func emptyTrash() {
        finder.async {
            var error: NSDictionary?
            NSAppleScript(source: "tell application \"Finder\" to empty trash")?.executeAndReturnError(&error)
            // Not allowed to use Finder (the person once said Don't Allow): said, with the way to allow it.
            let refused = [-1743, -1744].contains(error?[NSAppleScript.errorNumber] as? Int ?? 0)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    PetalApp.shared.signals.lookAtTrash()
                    if refused { askForFinder() }
                }
            }
        }
    }

    @MainActor private static func askForFinder() {
        let alert = NSAlert()
        alert.messageText = local("Petal needs Finder to empty the Trash")
        alert.informativeText = local("Allow Petal to use Finder in System Settings.")
        alert.addButton(withTitle: local("Open Settings"))
        alert.addButton(withTitle: local("Cancel"))
        NSApp.activate()
        Task {
            guard await alert.asked() == .alertFirstButtonReturn,
                  let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") else { return }
            NSWorkspace.shared.open(url)
        }
    }
}

/// Watches folders through the kernel (a vnode source on each), and reads them on its own queue, never on the
/// dock's thread. `changed` runs on that queue, once at the start and shortly after each change, with whether the
/// kernel is watching the folder (when it can't, the caller looks now and then instead).
final class FolderWatcher: @unchecked Sendable {
    let queue: DispatchQueue
    private var sources: [String: DispatchSourceFileSystemObject] = [:]
    private var pending: [String: DispatchWorkItem] = [:]
    private let changed: (String, Bool) -> Void

    init(_ label: String, changed: @escaping (String, Bool) -> Void) {
        queue = DispatchQueue(label: label, qos: .utility)
        self.changed = changed
    }

    /// Watches exactly these folders (paths with ~), each read once now.
    func watch(_ folders: [String]) {
        queue.async { [self] in
            for (folder, source) in sources where !folders.contains(folder) {
                source.cancel()
                sources[folder] = nil
            }
            for folder in folders where sources[folder] == nil {
                let fd = open(Stacks.url(folder).path, O_EVTONLY)
                if fd >= 0 {
                    let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .link, .rename, .delete],
                                                                           queue: queue)
                    source.setEventHandler { [weak self] in self?.soon(folder) }
                    source.setCancelHandler { close(fd) }
                    source.resume()
                    sources[folder] = source
                }
                changed(folder, sources[folder] != nil)
            }
        }
    }

    /// Reads a folder again now.
    func look(_ folder: String) {
        queue.async { [self] in changed(folder, sources[folder] != nil) }
    }

    /// A download or a copy changes a folder many times a second: it's read once things settle.
    private func soon(_ folder: String) {
        pending[folder]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.changed(folder, self.sources[folder] != nil)
        }
        pending[folder] = work
        queue.asyncAfter(deadline: .now() + 0.4, execute: work)
    }
}

/// What an open stack shows, read off the main thread: the panel opens once it's known, and follows the folder. A folder
/// inside it opens in the same panel, with a way back.
@MainActor @Observable
final class StackContents {
    let folder: String
    private(set) var entries: [Stacks.Entry] = []
    /// The folders opened inside it, the one showing last.
    private(set) var inside: [URL] = []
    @ObservationIgnored private var asked = 0
    private static let queue = DispatchQueue(label: "petal.stack", qos: .userInitiated)
    /// More than anyone looks through in a dock; the rest is in Finder.
    nonisolated static let limit = 200

    init(folder: String, entries: [Stacks.Entry] = []) {
        self.folder = folder
        self.entries = entries
    }

    var place: URL { inside.last ?? Stacks.url(folder) }

    func load(_ done: @escaping () -> Void = {}) {
        asked += 1
        let ask = asked, place = place.path, sort = PetalApp.shared.config.folderViews[folder]?.sort ?? 2
        Self.queue.async {
            let found = Stacks.entries(place, sort: sort, limit: Self.limit)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard ask == self.asked else { return }
                    if found != self.entries { self.entries = found }
                    done()
                }
            }
        }
    }

    func enter(_ folder: URL, _ done: @escaping () -> Void) {
        inside.append(folder)
        load(done)
    }

    func back(_ done: @escaping () -> Void) {
        guard !inside.isEmpty else { return }
        inside.removeLast()
        load(done)
    }
}

/// Stills of windows for previews, taken with ScreenCaptureKit. macOS asks the person once (Screen Recording); until then the
/// preview shows the windows' titles only.
enum Capture {
    static var allowed: Bool { CGPreflightScreenCaptureAccess() }

    private static let askedLock = NSLock()
    nonisolated(unsafe) private static var askedOnce = false

    /// Asked already while Petal runs. macOS often counts a permission given then only once Petal opens again.
    static var asked: Bool { askedLock.withLock { askedOnce } }

    /// macOS's own prompt the first time; asked again (macOS prompts only once), the Screen Recording list in System
    /// Settings.
    static func askForPermission() {
        let again = askedLock.withLock { () -> Bool in
            defer { askedOnce = true }
            return askedOnce
        }
        if again, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        } else {
            CGRequestScreenCaptureAccess()
        }
    }

    /// One picture per window, matched to Accessibility's windows by their window server id, else by app and frame.
    static func capture(_ windows: [(window: AppWindow, number: CGWindowID?)], height: CGFloat = 150) async -> [String: NSImage] {
        guard allowed, let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        else { return [:] }
        var result: [String: NSImage] = [:]
        // Other apps' windows only: never one of Petal's own (a note's paper, its fan, the Petal Notes window).
        let me = ProcessInfo.processInfo.processIdentifier
        let others = content.windows.filter { $0.owningApplication?.processID != me }
        for (window, number) in windows {
            let byNumber = number.flatMap { number in others.first { $0.windowID == number } }
            guard let match = byNumber ?? others.first(where: {
                $0.owningApplication?.processID == window.pid && $0.windowLayer == 0
                    && abs($0.frame.minX - window.frame.minX) < 4 && abs($0.frame.minY - window.frame.minY) < 4
                    && abs($0.frame.width - window.frame.width) < 4
            }) else { continue }
            let configuration = SCStreamConfiguration()
            let scale = height * 2 / max(1, match.frame.height)
            configuration.width = Int(match.frame.width * scale)
            configuration.height = Int(match.frame.height * scale)
            configuration.showsCursor = false
            configuration.ignoreShadowsSingleWindow = true
            let filter = SCContentFilter(desktopIndependentWindow: match)
            if let image = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) {
                result[window.id] = NSImage(cgImage: image, size: NSSize(width: image.width / 2, height: image.height / 2))
            }
        }
        return result
    }
}
