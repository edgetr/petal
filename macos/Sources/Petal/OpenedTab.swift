import AppKit

/// Only the result of the browser's create command can confer ownership. Never infer it
/// from a URL, title, a changed tab count or whichever tab happens to be selected.
struct OpenedTab {
    let handle = UUID().uuidString
    let owner: String
    let client: Int32?
    let started: UInt64?
    let browser: NSRunningApplication
    let bundle: String
    let number: Int
    let created = Date()

    static let missing = "Petal can't verify that tab for this session. Use a tabId from your own open_tab."
    static let switched = "That tab isn't showing or Petal can't verify it. Ask the person to show it, then read it again."

    var current: Bool {
        !browser.isTerminated && (client.map { AgentCallers.startedAt($0) == started } ?? true) && !RunApps.isRun(browser.processIdentifier)
    }

    var place: NotePlace {
        NotePlace(pid: browser.processIdentifier, app: bundle, appName: browser.localizedName ?? bundle,
                  window: nil, title: "", scope: .tab, tab: NoteTab(id: String(number), url: "", title: ""))
    }

    enum Result { case unsupported, uncertain, opened(OpenedTab) }

    private static func script(_ bundle: String, _ body: String) -> String? {
        guard Browsers.chromium[bundle] != nil else { return nil }
        var error: NSDictionary?
        let result = NSAppleScript(source: """
            with timeout of 3 seconds
                tell application id "\(bundle)"
                    \(body)
                end tell
            end timeout
            """)?.executeAndReturnError(&error)
        return error == nil ? result?.stringValue : nil
    }

    static func open(_ url: URL, bundle: String, owner: String, live: () -> Bool) -> Result {
        let apps = NSRunningApplication.persons(withBundleIdentifier: bundle)
        let address = url.absoluteString
        guard Browsers.chromium[bundle] != nil, apps.count == 1,
              address.utf8.allSatisfy({ (33...126).contains($0) && $0 != 34 && $0 != 92 }),
              Browsers.access(bundle) == .allowed,
              script(bundle, "return (count of windows) as text").flatMap(Int.init) ?? 0 > 0 else { return .unsupported }
        let client = owner.hasPrefix("mcp-") ? Int32(owner.dropFirst(4)) : nil
        let started = client.flatMap(AgentCallers.startedAt)
        if owner.hasPrefix("mcp-"), started == nil { return .unsupported }
        // A command that timed out might have succeeded. Never retry it through Launch Services.
        guard live(), !apps[0].isTerminated, !RunApps.running(bundle: bundle),
              let raw = script(bundle, """
                set made to make new tab at end of tabs of front window with properties {URL:"\(address)"}
                return (id of made) as text
                """), let id = Int(raw), id > 0 else { return .uncertain }
        return .opened(OpenedTab(owner: owner, client: client, started: started, browser: apps[0], bundle: bundle, number: id))
    }

    /// Ask only about this id. A missing Automation grant or a busy browser isn't evidence of closure.
    func exists() -> Bool? {
        guard current, Browsers.access(bundle) == .allowed,
              NSRunningApplication.persons(withBundleIdentifier: bundle).count == 1 else { return nil }
        let answer = Self.script(bundle, """
            repeat with w in windows
                repeat with tabID in (get id of tabs of w)
                    if (tabID as text) is "\(number)" then return "open"
                end repeat
            end repeat
            return "closed"
            """)
        return answer == "open" ? true : answer == "closed" ? false : nil
    }

    func showing(in window: CGWindowID?) -> Bool {
        guard current, let window, let seen = ClaudePanel.tabState(place).showing else { return false }
        return seen.window == window && seen.tab.id == String(number) && current
    }

    /// Only close by id, never by position. The person must see the tab they agree to close.
    func close(live: () -> Bool) -> Bool {
        guard current, Browsers.access(bundle) == .allowed, browser.isActive,
              NSRunningApplication.persons(withBundleIdentifier: bundle).count == 1,
              current, live() else { return false }
        return Self.script(bundle, """
            set w to front window
            set tabID to id of active tab of w
            if (tabID as text) is not "\(number)" then return "changed"
            close tab id tabID of w
            return "requested"
            """) == "requested"
    }
}
