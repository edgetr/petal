import AppKit
import ApplicationServices

/// A sticky note's acts in its own window, in the background (Background.swift decides which way): Accessibility
/// actions and values, focus inside that app only, and keys posted to that app's process alone, only while it isn't
/// the app in front. No pointer, nothing raised or activated. What can't be done this way comes back as
/// `Outcome.needs`, with nothing done. All of it off the main thread, on ComputerUse's act queue.
extension Acting {
    /// Seconds since the person last pressed a key, clicked or scrolled: the hardware's own times, so Petal's own
    /// posted keys never count.
    nonisolated static func idle() -> TimeInterval {
        let kinds: [CGEventType] = [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        return kinds.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? .infinity
    }

    /// A note's situation, read now (off the main thread): its app in front (`front`, else asked through
    /// Accessibility), its window that app's focused one, and how long the person has been idle. Nil when a read
    /// failed or timed out: never taken for the person being elsewhere.
    nonisolated static func situation(_ map: ComputerUse.Map, front: Bool? = nil) -> Background.Situation? {
        let appFront = front.map { $0 ? Background.Known.yes : .no } ?? frontState(map.pid)
        let window = appFront == .yes ? windowState(map) : .no
        return Background.situation(appFront: appFront, windowFocused: window, idle: idle(), hidden: map.hidden)
    }

    /// A menu item that opens something (Background.menuOpens): its own title and shortcut, else the title asked for.
    static func menuOpens(_ item: AXUIElement?, title: String?) -> Bool {
        if Background.menuOpens(title: title) { return true }
        guard let item else { return false }
        let found = Reader.values(item, [kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute, kAXTitleAttribute])
        return Background.menuOpens(title: found[kAXTitleAttribute] as? String, character: found[kAXMenuItemCmdCharAttribute] as? String,
                                    modifiers: (found[kAXMenuItemCmdModifiersAttribute] as? NSNumber)?.intValue ?? 0)
    }

    /// The app in front, read through Accessibility (off the main thread, and at once, where NSWorkspace hears of it
    /// only through the main thread).
    nonisolated static func frontApp() -> pid_t? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.5)
        if let app: AXUIElement = Windows.value(system, kAXFocusedApplicationAttribute) {
            var pid: pid_t = 0
            if AXUIElementGetPid(app, &pid) == .success { return pid }
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier
    }

    static func quietly(_ action: String, entry: ComputerUse.Entry?, map: ComputerUse.Map, prepared: Prepared, options: Options,
                        cancel: Cancel, baseline: Background.Baseline) -> Outcome {
        var outcome = Outcome()
        let pid = map.pid
        let element = entry?.element
        let fresh = element.map(Reader.node)
        let name = entry.map { UIMap.name($0.node) }.flatMap { $0.isEmpty ? nil : "“\($0)”" } ?? "That control"
        func say(_ note: String) { outcome.note = outcome.note.map { $0 + " " + note } ?? note }
        // Whether the person is in its app: unknown (a read failed) is never taken for behind.
        let frontSeen = frontState(pid)
        guard frontSeen != .unknown else {
            outcome.error = Background.unsure(map.appName, changed: false)
            return outcome
        }
        let front = frontSeen == .yes
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.5)
        // The window the person has in front in that app, when it's the app they're using: put back if a press raises
        // the note's window over it.
        let theirs: AXUIElement? = front ? Windows.value(app, kAXFocusedWindowAttribute) : nil
        let windowSeen = windowState(map)
        let windowMain = windowSeen == .yes
        let nodes = [fresh, entry?.node].compactMap { $0 }
        let clipboard: Bool
        // A menu item or key that hands what's selected to another app (a Service, Share, Look Up): what would go is
        // checked right before it, as a copy's is.
        var sends = false
        switch action {
        // A Copy or Cut button (or one whose words say it copies) changes the person's clipboard.
        case "press": clipboard = Background.pressUsesClipboard(nodes)
        case "menu", "key":
            let clipping = clip(key: options.key, item: prepared.menuItem, title: prepared.menuTitle, appMenu: prepared.menuApp)
            clipboard = clipping == .copy || clipping == .paste
            sends = clipping == .send
        default: clipboard = false
        }
        let text = nodes.contains { UIMap.isText($0) || UIMap.takesNumber($0) }
        let web = entry?.node.web ?? false
        // A menu item or key that opens something (File › Open, Open With, Show in Finder, ⌘O, ⌘↓ in Finder) could
        // bring another app or window forward: it needs the window in front. So does a menu item that hands the
        // selection on (Share › Mail, a Service), chosen or by its key; a ⌘ key none of the menus has is only checked.
        let opens = ["menu", "key"].contains(action)
            && ((sends && prepared.menuItem != nil)
                || options.key.map { Background.keyOpens($0, finder: map.bundle == "com.apple.finder") } == true
                || menuOpens(prepared.menuItem, title: prepared.menuTitle))
        let step = Background.plan(Background.Target(action: action, text: text, web: web, clipboard: clipboard,
                                                      menuItem: prepared.menuItem != nil, opens: opens, element: element != nil,
                                                      appFront: front, windowMain: windowMain))

        /// Right before each change: the person may have come back to the note's window (or its app) during the reads
        /// since it decided. Before the first change it's decided again (the foreground rules, with their pause);
        /// after one, it stops there. Never a change in the window the person is now using. Every change goes through
        /// `gate`, which runs this and then the change at once, with nothing read in between (Background.Gate): the
        /// shared helpers (focus, insert, typing, scrolling) do their reads first and take the gate for their changes.
        var changed = false
        func clear() -> Background.Verdict {
            if let pin = map.pin, !pin.showing(in: map.windowID) {
                outcome.error = OpenedTab.switched
                return .no
            }
            // The situation read first; a Stop, steering, a new turn or the app made private (which stops `cancel`)
            // during that read is heard after it, right before the change (Background.check).
            guard let behind = Background.check(stopped: { cancel.stopped }, read: { situation(map) },
                                                plannedFront: front, changed: changed) else { return .no }
            switch behind {
            case .go:
                changed = true
                return .go
            case .again:
                outcome.again = true
            case .stop:
                outcome.error = "The person came back to \(map.appName)'s window while Petal worked there in the background, so it stopped part way. Call petal_ui to see what was done."
            case .unsure:
                outcome.error = Background.unsure(map.appName, changed: changed)
            }
            return .no
        }
        let gate = Background.Gate(clear)

        /// Its app read as behind right now. In front, nothing goes (`reason`); unknown, nothing goes either, and it
        /// says Petal couldn't tell.
        func stillBehind(_ reason: Background.Reason) -> Bool {
            switch frontState(pid) {
            case .no: return true
            case .yes: outcome.needs = reason
            case .unknown: outcome.error = Background.unsure(map.appName, changed: changed)
            }
            return false
        }
        /// The note's window is its app's front one right now: another, `reason`; unknown, Petal couldn't tell.
        func windowOurs(_ reason: Background.Reason) -> Bool {
            switch windowState(map) {
            case .yes: return true
            case .no: outcome.needs = reason
            case .unknown: outcome.error = Background.unsure(map.appName, changed: changed)
            }
            return false
        }

        /// Typed but not as asked, in the background: never counted as done, never sent.
        let uncertain = "Petal couldn't confirm \(name) took that in the background (it doesn't read as asked now), so it isn't done and Return wasn't pressed. Call petal_ui to see what \(name) holds; then ask the person to click that window and type it there."

        /// Gives `element` its app's keyboard (the gate right before the focus is set). False when nothing more
        /// should happen (the gate's refusal has set the outcome already).
        func focused(_ element: AXUIElement) -> Bool {
            guard let error = focus(element, pid: pid, name: name, cancel: cancel, gate: gate) else { return true }
            if !cancel.stopped, !gate.refused { outcome.error = error }
            return false
        }

        /// The text as keys to its app alone, once `element` has that app's keyboard; stops if the app comes to the
        /// front meanwhile (keys would then be the person's). False when nothing more should happen.
        func keys(into element: AXUIElement) -> Bool {
            guard stillBehind(.keys) else { return false }
            if let error = focus(element, pid: pid, name: name, cancel: cancel, gate: gate) {
                guard !cancel.stopped, !gate.refused else { return false }
                // An app with no window of its own in use gives no field its keyboard (a page's, above all): the field
                // takes the text as its value instead, which counts only when it reads back.
                let app = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(app, 0.5)
                guard entry?.node.web == true, !isSecure(element), !focusedIsSecure(app) else { outcome.error = error; return false }
                switch insert(options.text, into: element, replace: options.replace, cancel: cancel, gate: gate) {
                case .done: return true
                case .unsure: outcome.error = uncertain
                case .no: outcome.error = error
                case .stopped: break
                }
                return false
            }
            let before = Reader.text(Windows.value(element, kAXValueAttribute) as CFTypeRef?, whole: true)
            let caret = options.replace ? nil : selectedRange(element)
            if options.replace, let all = UIMap.parseKey("cmd-a") {
                guard keysGoTo(element, pid: pid), isBehind(pid) else { outcome.error = "The cursor left \(name); nothing was typed."; return false }
                guard gate.mutate({ post(all, to: pid, cancel: cancel) }) == true else { return false }
            }
            guard type(options.text, to: pid, cancel: cancel, still: { keysGoTo(element, pid: pid) && isBehind(pid) }, gate: gate) else {
                if !cancel.stopped, !gate.refused {
                    outcome.error = "\(map.appName) came to the front, or the cursor left \(name), while Petal typed, so it stopped there. Call petal_ui to see what was typed."
                }
                return false
            }
            usleep(150_000)
            let after = Reader.text(Windows.value(element, kAXValueAttribute) as CFTypeRef?, whole: true)
            // Done only when the field says just what was asked: nothing changed means the app ignored keys in the
            // background; anything else isn't counted as done.
            switch Background.typed(before: before, after: after, text: options.text, replace: options.replace,
                                    at: caret.map(\.location), replaced: caret.map(\.length) ?? 0) {
            case .done: return true
            case .ignored: outcome.needs = .ignored
            case .uncertain: outcome.error = uncertain
            }
            return false
        }

        /// The act itself. Every way out of it (done, refused, stopped part way) goes on to the same putting back below.
        func act() {
            switch step {
            case .needs(let reason):
                // The note's window couldn't be read: that, not "needs the window", is what's said.
                if windowSeen == .unknown, reason == .menu || reason == .keys {
                    outcome.error = Background.unsure(map.appName, changed: false)
                } else {
                    outcome.needs = reason
                    outcome.untouched = true
                }
                return
            case .press:
                guard let element else { break }
                // Whatever might paste: never a secret off the clipboard, nor into a password field.
                if nodes.contains(where: UIMap.mightPaste), let why = pasteRefusal() ?? secretFieldRefusal(map, nil, pasting: true) {
                    outcome.error = why
                    break
                }
                // An item of an open menu that hands the selection on: checked as in the menu bar.
                if fresh?.role == "AXMenuItem", UIMap.sends(menu: fresh?.title), let why = sendRefusal(map, element) { outcome.error = why; break }
                // A link or a file opens in another app, which would come to the front: that needs the window in front.
                let address = (Windows.value(element, kAXURLAttribute) as URL?)?.absoluteString ?? Windows.value(element, kAXURLAttribute)
                let role = fresh?.role ?? entry?.node.role ?? ""
                if Background.pressOpens(role: role, url: address, browser: VaultReader.known.contains(map.bundle)) {
                    outcome.needs = .opens
                    return
                }
                let actions = Reader.actions(element)
                if let done = Background.pressAction(actions) {
                    guard let pressed = gate.mutate({ AXUIElementPerformAction(element, done as CFString) }) else { return }
                    if pressed == .success { break }
                    // No answer in time isn't a no: the app may be busy with that very press.
                    if pressed == .cannotComplete { say(unanswered); break }
                } else if actions.contains("AXOpen") {
                    outcome.needs = .opens
                    return
                }
                if ["AXRow", "AXCell", "AXTab", "AXRadioButton"].contains(entry?.node.role ?? "") {
                    guard let picked = gate.mutate({ AXUIElementSetAttributeValue(element, kAXSelectedAttribute as CFString, kCFBooleanTrue) }) else { return }
                    if picked == .success { break }
                }
                outcome.error = "\(name) can't be pressed through Accessibility, and in the background Petal never clicks for real: try a menu item or a key, or ask the person to click it."
            case .choose:
                guard let element else { break }
                choose(options.text, in: element, name: name, map: map, cancel: cancel, gate: gate, quiet: true,
                       secret: entry.map { UIMap.looksSecret($0.node) } == true, outcome: &outcome)
            case .scroll:
                guard let element else { break }
                if options.direction.isEmpty {
                    guard let scrolled = gate.mutate({ AXUIElementPerformAction(element, "AXScrollToVisible" as CFString) }) else { return }
                    if scrolled != .success {
                        outcome.error = "\(name) can't be scrolled into view through Accessibility; give a direction instead."
                    }
                } else if let error = scroll(element, options.direction, cancel: cancel, gate: gate) {
                    outcome.error = error
                }
            case .focus:
                guard let element else { break }
                if isSecure(element) { outcome.error = password; break }
                guard let set = gate.mutate({ AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue) }) else { return }
                if set != .success {
                    guard let selected = gate.mutate({ AXUIElementSetAttributeValue(element, kAXSelectedAttribute as CFString, kCFBooleanTrue) }) else { return }
                    if selected != .success {
                        outcome.error = "\(name) can't take the focus through Accessibility."
                    }
                }
            case .setValue, .keys:
                guard let element, let node = entry?.node else { break }
                switch Assist.vaultCheck(options.text) {
                case .secret: outcome.error = "That's one of the vault's secrets: petal_vault fills it (action: fill)."
                case .tooLong: outcome.error = tooMuch("type")
                case .unreadable: outcome.error = vaultUnreadable("type")
                case .clean: break
                }
                if outcome.error != nil { break }
                if isSecure(element) { outcome.error = password; break }
                if UIMap.takesNumber(node) { setNumber(options.text, in: element, name: name, gate: gate, outcome: &outcome); break }
                // A pinned field must take a direct write. Keys can reach a different tab.
                let method: Background.Step = map.pin == nil ? step : .setValue(keysAfter: false)
                if case .setValue(let keysAfter) = method {
                    // insert reads the field first, then the gate and the value together.
                    switch insert(options.text, into: element, replace: options.replace, cancel: cancel, gate: gate, pinned: map.pin != nil) {
                    case .done: break
                    case .unsure:
                        // Never counted as done, and never sent.
                        outcome.error = uncertain
                        return
                    case .stopped: return
                    case .no:
                        guard keysAfter else { outcome.needs = .didntStick; return }
                        guard keys(into: element) else { return }
                    }
                } else {
                    guard keys(into: element) else { return }
                }
                // Return goes only to a background app, and only once the keyboard is in this field: the focus (its
                // own gate), then where the keyboard is read, then the gate and Return together.
                if options.submit {
                    if Background.returnGoes(appFront: !isBehind(pid)), let enter = UIMap.parseKey("return") {
                        let unfocused = focus(element, pid: pid, name: name, cancel: cancel, gate: gate)
                        if unfocused != nil, cancel.stopped || gate.refused { return }
                        if unfocused == nil, keysGoTo(element, pid: pid), isBehind(pid) {
                            guard gate.mutate({ post(enter, to: pid, cancel: cancel) }) == true else { return }
                        } else {
                            say("It was typed, not sent: Return couldn't reach \(name). Press its send button with petal_act instead.")
                        }
                    } else {
                        say("It was typed, not sent: Return would reach the window the person is using in \(map.appName). Press its send button with petal_act instead.")
                    }
                }
                usleep(120_000)
                let now = Reader.text(Windows.value(element, kAXValueAttribute) as CFTypeRef?, whole: true)
                if !now.isEmpty, !options.submit {
                    outcome.value = UIMap.typedValue(now, node: node, filled: Sensitive.isFilled(element, pid: pid), secret: Assist.isVaultSecret)
                }
            case .menu:
                guard let item = prepared.menuItem else { break }
                // A key its menus have, for a control: that control takes its app's keyboard first (its app is behind).
                if let element, action == "key" {
                    guard focused(element) else { return }
                }
                // Right before it: still the note's window its app acts on, and still not the app in front (read), then
                // the gate and the item together.
                guard windowOurs(.menu), stillBehind(.menu) else { return }
                if sends, let why = sendRefusal(map, element) { outcome.error = why; break }
                guard let chosen = gate.mutate({ AXUIElementPerformAction(item, kAXPressAction as CFString) }) else { return }
                if chosen != .success {
                    outcome.error = "Couldn't choose \(prepared.menuShown ?? "that item"); its app didn't answer."
                }
                outcome.chose = prepared.menuShown
            case .key:
                guard let key = options.key else { break }
                if let element {
                    guard focused(element) else { return }
                }
                // Right before the key: its app still behind, and the keyboard still in that control (or that window, with
                // no password field), or it isn't sent; then the gate and the key together.
                guard stillBehind(.keys) else { return }
                if let element {
                    guard keysGoTo(element, pid: pid) else { outcome.error = "The cursor left \(name); the key wasn't sent."; break }
                } else {
                    guard windowOurs(.keys) else { return }
                    if let why = secretFieldRefusal(map, nil, pasting: false) { outcome.error = why; break }
                }
                if sends, let why = sendRefusal(map, element) { outcome.error = why; break }
                guard gate.mutate({ post(key, to: pid, cancel: cancel) }) == true else { return }
            }
        }
        act()

        // Nothing comes forward. Only once a change of this act went through (else whatever moved isn't its doing),
        // and only if the person did nothing since the baseline (taken with the app in front, before anything was
        // prepared), read again right before: otherwise it's theirs to decide. Any app that came to the front after it
        // (the note's own, or another it opened, such as a browser for a link) gives the person back the app they
        // were using; in the app they use, any other window that came over theirs (the note's, or a new one it opened,
        // such as Mail's New Message) gives them their window back. Every change gets a moment (half a second) for
        // what it opens to come forward.
        /// The note's app's focused window now, when the person was using that app and it's another than theirs:
        /// what came forward over it. Nil: still theirs, none, or unknown.
        func jumpedWindow() -> AXUIElement? {
            guard front, let theirs, case .window(let focused) = focusedWindow(app), !CFEqual(focused, theirs) else { return nil }
            return focused
        }
        var now = frontApp()
        if changed, now == baseline.front {
            for _ in 0..<5 {
                if now == pid, jumpedWindow() != nil { break }
                usleep(100_000)
                now = frontApp()
                if now != baseline.front { break }
            }
        }
        if now == getpid() { now = nil }   // Petal's own windows are never put away here
        // Every read and lookup first, to decide; then each change that puts something back goes through its own
        // gate (stillJumped), read again right before it, with nothing read in between.
        let jumped = changed && now == pid ? jumpedWindow() : nil
        let lastInput = ProcessInfo.processInfo.systemUptime - idle()
        let opened = Background.opened(baseline, note: pid, frontNow: now, lastInput: lastInput, changed: changed)
        let other = now.flatMap { NSRunningApplication(processIdentifier: $0)?.localizedName } ?? "another app"
        /// What's said when nothing is put back (or the putting back stopped before it changed anything).
        func leftAsItIs() {
            guard changed else { return }
            if opened { say("That opened something in \(other), which is in front now.") }
            else if now == pid, baseline.front != pid { say("\(map.appName) came to the front after that.") }
            else if jumped != nil { say("That brought a window forward in \(map.appName).") }
        }
        /// The restoration gate, right before each change that puts something back, with every lookup done before it:
        /// the app that jumped forward still in front with the expected window (`window`, read through Accessibility),
        /// then the person's last input, then a Stop sampled last (Background.putBackGoes). The person picking another
        /// app or window, a key or click of theirs, or a Stop meanwhile ends the putting back there.
        func stillJumped(window: () -> Bool = { true }) -> Bool {
            guard let jumped = now else { return false }
            return Background.putBackGoes(baseline: baseline, jumped: jumped, stopped: { cancel.stopped },
                                          read: {
                                              let front = frontApp()
                                              return (front, front == jumped && window())
                                          },
                                          lastInput: { ProcessInfo.processInfo.systemUptime - idle() })
        }
        switch Background.restore(baseline, note: pid, frontNow: now, lastInput: lastInput, changed: changed, windowMoved: jumped != nil) {
        case .app(let person):
            if let theirApp = NSRunningApplication(processIdentifier: person), stillJumped() {
                theirApp.activate()
                say(opened
                    ? "That opened something in \(other), which came to the front; Petal put back the app the person was using. What it opened is in \(other), which this note can't see."
                    : "\(map.appName) came to the front by itself after that; Petal put back the app the person was using.")
            } else {
                leftAsItIs()
            }
        case .window:
            if let theirs, let jumped {
                /// The app's focused window is `window`, read now (unknown is no).
                func focusedIs(_ window: AXUIElement) -> Bool {
                    guard case .window(let focused) = focusedWindow(app) else { return false }
                    return CFEqual(focused, window)
                }
                if stillJumped(window: { focusedIs(jumped) }) {
                    AXUIElementPerformAction(theirs, kAXRaiseAction as CFString)
                    // Once theirs is raised, it may already be the focused window: either is still what Petal expects.
                    if stillJumped(window: { focusedIs(jumped) || focusedIs(theirs) }) {
                        AXUIElementSetAttributeValue(theirs, kAXMainAttribute as CFString, kCFBooleanTrue)
                    }
                    say("That brought a window forward in \(map.appName); Petal put the person's window back in front.")
                } else {
                    leftAsItIs()
                }
            } else {
                leftAsItIs()
            }
        case .none:
            leftAsItIs()
        }
        // Its own change (text, caret, focus, scroll) becomes what's expected next, as in the foreground.
        if outcome.error == nil, outcome.needs == nil, !outcome.again, !cancel.stopped, ["type", "choose", "focus", "scroll", "key"].contains(action) {
            outcome.fingerprint = Reader.fingerprint(app: app, window: map.window, lists: map.lists)
            outcome.contents = typedRow(entry, action: action)
        }
        return outcome
    }
}

/// Electron apps (T3 Code, Slack, VS Code) build their Accessibility tree only once something asks for it, through
/// `AXManualAccessibility` on the app; Chromium and Gecko browsers (Chrome, Ardia, Arc, Brave, Edge, Helium, Firefox…)
/// expose web page content (`AXWebArea` children) only once `AXEnhancedUserInterface` is set. Asked once per process,
/// before Petal reads one of its windows; apps that don't know an attribute ignore it.
enum AccessibilityTree {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var asked: Set<pid_t> = []
    nonisolated(unsafe) private static var enhancedAsked: Set<pid_t> = []
    /// The windows (pid/window) whose big empty box a read has waited for.
    nonisolated(unsafe) private static var blanks: Set<String> = []

    /// Known Chromium and Gecko browsers need `AXEnhancedUserInterface` to build their web page accessibility trees;
    /// Safari builds its tree natively without it.
    nonisolated static func needsEnhanced(_ bundle: String?) -> Bool {
        guard let bundle, !bundle.isEmpty else { return false }
        return VaultReader.known.contains(bundle) && !Browsers.safari.contains(bundle)
    }

    /// True when manual or enhanced accessibility was just turned on: the tree takes a moment to fill.
    nonisolated static func wake(_ pid: pid_t, bundle: String? = nil) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var woke = false
        if lock.withLock({ asked.insert(pid).inserted }) {
            if AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success {
                woke = true
            }
        }
        let id = bundle ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
        if needsEnhanced(id), wakeEnhanced(pid) { woke = true }
        return woke
    }

    /// True the first time a window's big empty box is seen, so a read waits for it only once.
    nonisolated static func firstBlank(_ pid: pid_t, window: UInt32?) -> Bool {
        lock.withLock { blanks.insert("\(pid)/\(window ?? 0)").inserted }
    }

    /// Turns on `AXEnhancedUserInterface` once per process (for browsers, or any app that exposes an empty
    /// `AXWebArea`). True when it was just turned on.
    nonisolated static func wakeEnhanced(_ pid: pid_t) -> Bool {
        guard lock.withLock({ enhancedAsked.insert(pid).inserted }) else { return false }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        return AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) == .success
    }
}
