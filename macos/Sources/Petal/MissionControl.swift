import AppKit

/// Whether Mission Control (or App Exposé) is open, for what steps aside for it: Petal Notes. macOS itself takes the
/// notes' panels out of Mission Control (they're `.transient`), whatever the version; on a macOS whose Dock still says
/// so (its `AXExpose…` notifications, gone in macOS 27), Petal hears it too and hides the papers' own state with them.
/// While it's open, a check that the Dock still has a window of Mission Control's up ends it should the closing never be
/// said.
@MainActor
final class MissionControlWatch {
    static let shared = MissionControlWatch()

    private(set) var open = false
    private var listening = false
    private var subscribers: [String: @MainActor (Bool) -> Void] = [:]
    private var check: Timer?
    nonisolated private static let queue = DispatchQueue(label: "petal.missioncontrol", qos: .utility)

    /// `who` is told every change (and, subscribing while it's open, at once).
    func subscribe(_ who: String, _ handler: @escaping @MainActor (Bool) -> Void) {
        subscribers[who] = handler
        if open { handler(true) }
    }

    /// Listens while the notes are on; off, Mission Control is taken as closed.
    func listen(_ on: Bool) {
        guard on != listening else { return }
        listening = on
        if on {
            WindowEvents.shared.listen("missioncontrol") { [weak self] event in
                switch event.kind {
                case .missionControl: self?.set(true)
                case .missionControlEnded: self?.set(false)
                default: break
                }
            }
        } else {
            WindowEvents.shared.stopListening("missioncontrol")
            set(false)
        }
    }

    private func set(_ on: Bool) {
        guard on != open else { return }
        open = on
        check?.invalidate()
        check = nil
        if on {
            check = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
                Self.queue.async {
                    guard !NoteShelf.missionControlOpen(dockWindows: Self.dockWindows()) else { return }
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.set(false) } }
                }
            }
            check?.tolerance = 0.3
        }
        for handler in subscribers.values { handler(on) }
    }

    /// macOS's Dock's windows (their names, and whether they're on the screen): its bar is "Dock"; Mission Control's
    /// own are the others. Asks the window server: off the main thread.
    nonisolated private static func dockWindows() -> [(name: String, onScreen: Bool)] {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first,
              let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return windows.filter { $0[kCGWindowOwnerPID as String] as? pid_t == dock.processIdentifier }
            .map { ($0[kCGWindowName as String] as? String ?? "", true) }
    }
}
