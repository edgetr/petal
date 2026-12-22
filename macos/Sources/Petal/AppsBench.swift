import AppKit
import ApplicationServices

/// `Petal --bench-apps <folder> <pid>`: the tools an AI uses apps with (`petal_ui`, `petal_act`), answered for
/// `macos/bench/apps.py`, which gives a model fixed tasks in a made-up app and counts what each took.
///
/// Headless, on the throwaway folder it's given (settings, state and its socket), with an empty made-up vault: never
/// the person's settings, Keychain or running Petal. The window of `pid` (the bench's own app, off every screen) stands
/// on a made-up hidden display, so every act goes the background way: no pointer, nothing brought forward. No real
/// display is made. The bench says yes to each app's card itself; nothing else is ever allowed here.
@MainActor
enum AppsBench {
    private static let server = IPC()

    static func run(folder: String, pid: pid_t) -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        func fail(_ why: String) -> Never { print("FAIL \(why)"); exit(1) }
        // Its own folders, before anything reads a setting or a file of Petal's.
        for (name, part) in [("PETAL_CONFIG_DIR", "config"), ("PETAL_SUPPORT_DIR", "support"), ("PETAL_NOTES", "notes")] {
            let path = folder + "/" + part
            try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
            setenv(name, path, 1)
        }
        guard Config.folder.path == folder + "/config" else { fail("Petal's folders were read before the bench could point them at its own") }
        let settings: [String: Any] = ["aiProviders": [String](), "ai": false, "notes": false, "otherAgents": false, "computerUse": true,
                                       "runDisplays": true, "runDisplaysLimit": 4]
        try? JSONSerialization.data(withJSONObject: settings).write(to: Config.folder.appending(path: "settings.json"))
        Headless.on = true
        Headless.reads = true
        VaultStore.standIn([])
        guard Windows.trusted else { fail("this program isn't allowed Accessibility: run it from a terminal that is") }
        guard let bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier, bundle == "tech.edgetr.petal.benchdesk" else {
            fail("\(pid) isn't the bench's own app")
        }
        guard let window = Windows.windows(of: pid, everywhere: true).first, let number = Windows.id(of: window.element) else {
            fail("the bench's app shows no window")
        }
        let app = PetalApp()
        var next: CGDirectDisplayID = 9500
        app.displays.useMadeUp({ _, _, _ in
            next += 1
            return RunDisplays.Made(id: next, hiDPI: true, remove: {})
        }, placed: { _, size in
            RunDisplays.Placing(frame: CGRect(origin: CGPoint(x: window.frame.minX - 20, y: window.frame.minY - 20), size: size), tried: [])
        })
        var known: String?
        server.onFrom("assist") { args, who, request, reply in
            let caller = "mcp-\(who.pid)"
            let tool = args.first ?? ""
            guard ["petal_ui", "petal_act"].contains(tool) else { return reply("{\"error\":\"The bench has only petal_ui and petal_act.\"}") }
            // Its own window on its display, never what's in front or another app.
            let asked = (args.dropFirst().first?.data(using: .utf8)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
            let named = (asked?["app"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let desk = named.caseInsensitiveCompare("BenchDesk") == .orderedSame
            guard asked?["front"] as? Bool != true, desk || (named.isEmpty && (tool == "petal_act" || asked?["display"] as? Bool == true)) else {
                return reply("{\"error\":\"The bench has only BenchDesk: petal_ui with display: true.\"}")
            }
            request.waiting = { app.assist.pending?.owner == caller }
            request.onHangUp { app.assist.hungUp(caller) }
            let go = {
                app.assist.handle(tool, args.dropFirst().first ?? "{}", note: caller, who: who, request: request, reply: reply)
                // The app's own card, and no other.
                if let card = app.assist.pending, card.owner == caller, card.kind == "computer:\(bundle)" { app.assist.choose(.once, for: card.id) }
            }
            guard known != caller else { return go() }
            // One session a run (each task starts the bench again): the window stands on its display.
            guard known == nil else { return reply("{\"error\":\"The bench answers one session.\"}") }
            known = caller
            app.displays.need(caller) { result in
                guard case .success = result else { return reply("{\"error\":\"The bench couldn't stand in a display.\"}") }
                app.displays.track([(number, pid, window.element)], for: caller, bare: false)
                go()
            }
        }
        server.start()
        print("ready \(IPC.path)")
        NSApplication.shared.run()
        exit(0)
    }
}
