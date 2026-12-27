import AppKit

/// Which processes are a run's own, not the person's: the browsers Petal started for runs (RunBrowser.swift). A run's
/// browser is the same app as the person's own, as a second process, so everything that names the person's running
/// apps (window lists, the tools, routines) asks here, never macOS's whole list.
/// AppKit only, in a file of its own: the pure checks compile sources that look an app up.
enum RunApps {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pids: [pid_t: String] = [:]

    /// `pid` is a process Petal started for a run: never one of the person's apps.
    static func isRun(_ pid: pid_t) -> Bool { lock.withLock { pids[pid] != nil } }

    /// A run's copy of this app is going now (the person's own needs opening as a new one).
    static func running(bundle: String) -> Bool { lock.withLock { pids.values.contains(bundle) } }

    /// macOS can report the child to an observer before posix_spawn returns its pid.
    /// Keep tab lookups and app events out until that pid belongs to the run.
    static func spawn(bundle: String?, _ start: (inout pid_t) -> Int32) -> pid_t? {
        lock.withLock {
            var pid: pid_t = 0
            guard start(&pid) == 0, pid > 0 else { return nil }
            if let bundle { pids[pid] = bundle }
            return pid
        }
    }

    static func forget(_ pid: pid_t) { lock.withLock { pids[pid] = nil } }
}

extension NSWorkspace {
    /// The person's running apps: every one but a process Petal started for a run.
    var personsApplications: [NSRunningApplication] {
        runningApplications.filter { !RunApps.isRun($0.processIdentifier) }
    }

    /// The ones they see in the Dock, Petal itself left out: what Petal AI lists, hides, closes and quits.
    var personsDockApplications: [NSRunningApplication] {
        personsApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != getpid() }
    }
}

extension NSRunningApplication {
    /// The person's running copies of an app, by how Petal knows it (`AppKey`): never one Petal started for a run (the
    /// same app, as a second process).
    static func persons(withBundleIdentifier id: String) -> [NSRunningApplication] {
        guard AppKey.isPath(id) else { return runningApplications(withBundleIdentifier: id).filter { !RunApps.isRun($0.processIdentifier) && AppKey.of($0) == id } }
        return NSWorkspace.shared.personsApplications.filter { $0.bundleURL?.path == id }
    }
}

/// How Petal knows an app: by its bundle identifier, or by where it is when it has none. Any thread.
enum AppKey {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var known: [String: String] = [:]

    static func isPath(_ id: String) -> Bool { id.hasPrefix("/") }

    static func of(_ app: NSRunningApplication) -> String? {
        app.bundleIdentifier ?? app.bundleURL?.path
    }

    static func of(path: String) -> String {
        if let id = lock.withLock({ known[path] }) { return id }
        // (Read from the file itself: a Bundle kept by path would answer for an app since replaced.)
        guard let info = NSDictionary(contentsOfFile: path + "/Contents/Info.plist"), let id = info["CFBundleIdentifier"] as? String, !id.isEmpty else { return path }
        lock.withLock { known[path] = id }
        return id
    }
}
