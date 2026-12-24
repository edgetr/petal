import Foundation

/// How macOS's Dock is given back to someone whose Petal was a dock (`DockReturn`), kept apart from it so
/// checks/run.sh can try the rules without touching the Dock. Until 3.0 Petal hid the Dock with auto-hide and a
/// 1000-second wait; nobody waits that long on purpose, so a wait that long is Petal's, never the person's own setting.
enum SystemDockRules {
    /// How it hid, its size and its edge, saved in macos-dock.json.
    static let keys = ["autohide", "autohide-delay", "autohide-time-modifier", "tilesize", "orientation", "no-bouncing"]
    /// What it held and how it looked, saved in macos-dock.plist.
    static let held = ["persistent-apps", "persistent-others", "magnification", "largesize", "minimize-to-application",
                       "show-recents", "mineffect", "launchanim", "show-process-indicators", "static-only"]

    /// A wait at least this long (seconds) is Petal's hiding.
    static let hiddenDelay = 100.0

    static func isHidden(delay: Any?) -> Bool {
        guard let delay = delay as? Double else { return false }
        return delay >= hiddenDelay
    }

    /// The person's own settings, from what was saved. Settings saved while the Dock was already hidden (Petal's
    /// file lost while it was the dock, then saved again) are Petal's, not theirs: putting those back would leave
    /// the Dock hidden for good. So a saved wait that long goes back to macOS's default (no wait, no auto-hide), and
    /// the no-bouncing saved with it, which Petal set too.
    static func own(_ saved: [String: Any]) -> [String: Any] {
        guard isHidden(delay: saved["autohide-delay"]) else { return saved }
        var own = saved
        own["autohide-delay"] = NSNull()
        own["autohide"] = false
        if (own["autohide-time-modifier"] as? Double) == 0 { own["autohide-time-modifier"] = NSNull() }
        if own["no-bouncing"] as? Bool == true { own["no-bouncing"] = NSNull() }
        return own
    }

    /// With nothing saved, what clears Petal's hiding still on the Dock (nil when it isn't hidden): the wait goes, how
    /// long it takes to come out goes, its icons bounce again, and auto-hide goes off. (All four are what Petal set to
    /// hide it.) Other settings, which may be the person's own, are left alone.
    static func leftover(delay: Any?) -> [String: Any]? {
        isHidden(delay: delay) ? ["autohide": false, "autohide-delay": NSNull(), "autohide-time-modifier": NSNull(), "no-bouncing": NSNull()] : nil
    }

    /// What to write to give the Dock back (NSNull: the setting goes). `saved`: macos-dock.json, nil with no such file;
    /// `tiles`: macos-dock.plist, nil with none; `delay`: the Dock's wait now. Whatever was saved, or couldn't be read,
    /// the Dock is never left hidden the way Petal hid it.
    static func giveBack(saved: [String: Any]?, tiles: [String: Any]?, delay: Any?) -> [String: Any] {
        guard let saved else { return leftover(delay: delay) ?? [:] }
        var back: [String: Any] = saved["autohide-delay"] == nil ? leftover(delay: delay) ?? [:] : [:]
        for (key, value) in own(saved) where keys.contains(key) { back[key] = value }
        if let tiles { for key in held { back[key] = tiles[key] ?? NSNull() } }
        return back
    }
}
