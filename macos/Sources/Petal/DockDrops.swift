import AppKit

/// Things dragged onto the dock (DockDrag.swift says where each would go): an app, a folder, a file or a web address is
/// kept in it; documents held over an app open with it; files held over a folder go into it, over the Trash into that; a
/// disk held over the Trash is ejected. An app is never opened "with" another app.
///
/// The dock's main thread never waits on the disk: while something is dragged over the dock it's weighed from what
/// its URLs say (a folder's URL ends in "/", an app's in ".app", a disk is /Volumes/<name>); what doesn't say it is
/// looked at once, off the main thread, and the answer used from the next moment of the drag on. What needs the files
/// themselves is read off the main thread once it's dropped.
@MainActor
enum DockDrops {
    /// What the dock's drop targets take.
    static let types: [NSPasteboard.PasteboardType] = [.fileURL, .URL]

    /// What a drag holds, as the dock weighs it, from its URLs alone.
    static func items(_ urls: [URL]) -> [DockRules.Dropped] {
        urls.compactMap { url in
            guard url.isFileURL else {
                return Sites.address(url.absoluteString).flatMap { DockRules.dropped(path: nil, web: $0, isDirectory: false) }
            }
            let path = url.path
            let folder = url.hasDirectoryPath || (folders[path] ?? false)
            if !url.hasDirectoryPath, !path.lowercased().hasSuffix(".app"), folders[path] == nil { lookAt(path) }
            return DockRules.dropped(path: path, web: nil, isDirectory: folder)
        }
    }

    /// The URLs of the drag under way, read from its pasteboard once per drag.
    static func urls(_ sender: NSDraggingInfo) -> [URL] {
        if let held, held.drag == sender.draggingSequenceNumber { return held.urls }
        let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self]) as? [URL] ?? []
        held = (sender.draggingSequenceNumber, urls)
        opens = [:]
        return urls
    }
    private static var held: (drag: Int, urls: [URL])?

    // MARK: What isn't known from the URLs

    /// Whether a dragged path is a folder, as read off the main thread (absent: not read yet).
    private static var folders: [String: Bool] = [:]
    private static var looking: Set<String> = []
    nonisolated private static let disk = DispatchQueue(label: "petal.dock.drops", qos: .userInitiated)

    private static func lookAt(_ path: String) {
        guard !looking.contains(path) else { return }
        looking.insert(path)
        if folders.count > 200 { folders = [:] }   // a few drags' worth
        disk.async {
            let folder = isFolder(path)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    looking.remove(path)
                    folders[path] = folder
                }
            }
        }
    }

    nonisolated private static func isFolder(_ path: String) -> Bool {
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && folder.boolValue && !NSWorkspace.shared.isFilePackage(atPath: path)
    }

    /// Whether each app opens what's dragged now, as Launch Services says (absent: being asked).
    private static var opens: [String: Bool] = [:]

    static func accepts(_ id: String, _ urls: [URL]) -> Bool {
        if let known = opens[id] { return known }
        guard let app = Apps.url(id) else { return false }
        opens[id] = false
        let drag = held?.drag
        disk.async {
            let takes = urls.contains { url in
                guard !url.path.lowercased().hasSuffix(".app") else { return false }
                var accepts: DarwinBoolean = false
                return LSCanURLAcceptURL(url as CFURL, app as CFURL, .all, .acceptDefault, &accepts) == noErr && accepts.boolValue
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { if held?.drag == drag { opens[id] = takes } } }
        }
        return false
    }

    /// Whole disks (/Volumes/<name>): the Trash ejects them.
    static func areDisks(_ urls: [URL]) -> Bool {
        !urls.isEmpty && urls.allSatisfy { $0.isFileURL && $0.path.hasPrefix("/Volumes/") && $0.pathComponents.count == 3 }
    }

    /// Onto another disk files are copied, on the same one they move, as in Finder.
    static func copies(_ urls: [URL], into folder: URL) -> Bool {
        func disk(_ url: URL) -> String { url.path.hasPrefix("/Volumes/") && url.pathComponents.count > 2 ? url.pathComponents[2] : "/" }
        return urls.contains { disk($0) != disk(folder) }
    }

    // MARK: Kept in the dock

    /// Reads what each thing dropped is, off the main thread; what isn't there or can't be kept is left out.
    static func look(_ items: [DockRules.Dropped], _ done: @escaping @MainActor ([DockSlot]) -> Void) {
        disk.async {
            let found = items.compactMap { item -> DockSlot? in
                func app(_ id: String) -> DockSlot { .app(DockItem(id: id, pinned: true, running: false, windows: 0, here: false, active: false)) }
                switch item {
                case .app(let path):
                    let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                    guard FileManager.default.fileExists(atPath: real) else { return nil }
                    guard let id = Bundle(path: real)?.bundleIdentifier else { return app(real) }
                    // One copy of two: that very one, by where it is.
                    let first = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.resolvingSymlinksInPath().path
                    return app(first == nil || first == real || real.hasPrefix("/System/") ? id : real)
                case .site(let address): return app(address)
                case .folder(let path), .document(let path):
                    guard FileManager.default.fileExists(atPath: path) else { return nil }
                    let short = SystemDock.short(path)
                    return isFolder(path) ? .folder(short) : .file(short)
                }
            }
            DispatchQueue.main.async { MainActor.assumeIsolated { done(found) } }
        }
    }

    /// Adds what's dropped at the end of its part of the dock (dropped on "+").
    static func add(_ items: [DockRules.Dropped]) {
        look(items) { found in
            let config = PetalApp.shared.config
            for slot in found { if slot.path == nil { config.addApp(slot.id) } }
            let kept = config.strings("stackFolders")
            let more = found.compactMap(\.path).filter { !kept.contains($0) }
            guard !more.isEmpty else { return }
            config.set("stackFolders", kept + more)
            showKept()
        }
    }

    /// A folder dropped on the dock is meant to show.
    static func showKept() {
        let config = PetalApp.shared.config
        if !config.bool("stacks") { config.set("stacks", true) }
    }

    // MARK: Into a folder

    /// Moves or copies files into a folder, asking about one that's there already and saying what couldn't be done.
    static func put(_ urls: [URL], into folder: URL, copying: Bool) {
        Task {
            var forAll: Conflict?
            for url in urls {
                var target = folder.appending(path: url.lastPathComponent)
                guard url.standardizedFileURL != target.standardizedFileURL else { continue }   // there already
                if FileManager.default.fileExists(atPath: target.path) {
                    let choice = forAll ?? conflict(url.lastPathComponent, in: folder, more: urls.count > 1) { forAll = $0 }
                    switch choice {
                    case .stop: return
                    case .replace: break
                    case .both: target = free(target)
                    }
                    let old = target
                    if choice == .replace, let error = await run({ try FileManager.default.trashItem(at: old, resultingItemURL: nil) }) { return fail(url, folder, error) }
                }
                let to = target
                let error = await run { if copying { try FileManager.default.copyItem(at: url, to: to) } else { try FileManager.default.moveItem(at: url, to: to) } }
                if let error { return fail(url, folder, error) }
            }
        }
    }

    private static func run(_ work: @escaping @Sendable () throws -> Void) async -> (any Error)? {
        await withCheckedContinuation { done in
            // (Not on `disk`: a large copy must not hold up the next drag.)
            DispatchQueue.global(qos: .userInitiated).async {
                do { try work(); done.resume(returning: nil) } catch { done.resume(returning: error) }
            }
        }
    }

    enum Conflict { case both, replace, stop }

    private static func conflict(_ name: String, in folder: URL, more: Bool, _ keep: (Conflict) -> Void) -> Conflict {
        let alert = NSAlert()
        alert.messageText = DockWords.own("“%@” is already in “%@”", name, FileManager.default.displayName(atPath: folder.path))
        alert.addButton(withTitle: DockWords.own("Keep Both"))
        alert.addButton(withTitle: DockWords.own("Stop"))
        alert.addButton(withTitle: DockWords.own("Replace")).hasDestructiveAction = true
        alert.showsSuppressionButton = more
        alert.suppressionButton?.title = DockWords.own("Apply to All")
        NSApp.activate()
        let choice: Conflict = switch alert.runModal() { case .alertFirstButtonReturn: .both; case .alertThirdButtonReturn: .replace; default: .stop }
        if more, alert.suppressionButton?.state == .on { keep(choice) }
        return choice
    }

    /// "Plan.pdf" taken: "Plan 2.pdf", as Finder names the second.
    static func free(_ url: URL) -> URL {
        let folder = url.deletingLastPathComponent(), kind = url.pathExtension
        let name = kind.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        var number = 2
        while true {
            let next = folder.appending(path: "\(name) \(number)" + (kind.isEmpty ? "" : ".\(kind)"))
            if !FileManager.default.fileExists(atPath: next.path) { return next }
            number += 1
        }
    }

    private static func fail(_ url: URL, _ folder: URL, _ error: any Error) {
        say(DockWords.own("“%@” couldn’t be put in “%@”", url.lastPathComponent, FileManager.default.displayName(atPath: folder.path)), error.localizedDescription)
    }

    // MARK: Into the Trash

    /// Files dropped on the Trash go there; a disk is ejected.
    static func discard(_ urls: [URL]) {
        guard areDisks(urls) else {
            NSWorkspace.shared.recycle(urls) { _, error in
                let message = error?.localizedDescription
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        PetalApp.shared.signals.lookAtTrash()
                        guard let message else { return }
                        say(urls.count == 1 ? DockWords.own("“%@” couldn’t be moved to the Trash", urls[0].lastPathComponent) : DockWords.own("Some items couldn’t be moved to the Trash"), message)
                    }
                }
            }
            return
        }
        for url in urls {
            Task {
                guard let error = await run({ try NSWorkspace.shared.unmountAndEjectDevice(at: url) }) else { return }
                say(DockWords.own("“%@” couldn’t be ejected", FileManager.default.displayName(atPath: url.path)), error.localizedDescription)
            }
        }
    }

    static func say(_ title: String, _ detail: String) {
        guard !Headless.on else { return }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = detail
        NSApp.activate()
        alert.runModal()
    }
}
