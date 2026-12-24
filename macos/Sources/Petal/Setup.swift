import AppKit
import Observation

/// Getting each AI ready without a terminal: Petal installs it with its maker's own installer when it's missing,
/// and runs its sign-in, which finishes in the browser with the person's own account.
@MainActor @Observable
final class AISetup {
    enum State: Equatable {
        case checking, missing, installing, signedOut, signingIn, ready(String), failed(String)
    }
    private(set) var states: [Provider: State] = [:]
    @ObservationIgnored private var polls: [Provider: Timer] = [:]

    var app: PetalApp { PetalApp.shared }

    func state(_ provider: Provider) -> State { states[provider] ?? .checking }

    func refreshAll() { for provider in Provider.allCases { refresh(provider) } }

    /// As the chat opens: not ready when last looked at, it's looked at again (installed or signed in elsewhere since).
    func lookAgain(_ provider: Provider) {
        switch state(provider) {
        case .missing, .signedOut, .failed: refresh(provider)
        case .checking, .ready, .installing, .signingIn: break
        }
    }

    func refresh(_ provider: Provider) {
        guard !Headless.on else { return }   // a benchmark runs nothing
        Task {
            if app.paths[provider] == nil { await app.lookFor(provider) }
            guard let path = app.paths[provider] else {
                // A path setting Petal won't run, and nothing else found: said as it is, not as a missing app.
                let setting = app.config.string(provider.pathSetting)
                let refused = await Task.detached {
                    !setting.isEmpty && !(FileManager.default.isExecutableFile(atPath: setting) && PetalApp.signedByMaker(provider, setting))
                }.value
                states[provider] = refused ? .failed(PetalApp.refusedPath(provider, setting)) : .missing
                return
            }
            let status = await Self.run(path, provider.statusArguments, environment: app.childEnvironment, timeout: 20)
            if let who = provider.signedIn(status: status.status, output: status.output) {
                // Installed or signed in since Petal started (from the welcome, Settings or a terminal): the person's
                // own sessions of it get Petal's tools and skill now, not at Petal's next start.
                let before = states[provider]
                states[provider] = .ready(who)
                polls[provider]?.invalidate()
                if let before, before != .checking, !Self.isReady(before), app.config.bool("otherAgents") {
                    OtherAgents.connect(paths: app.paths)
                }
            } else if states[provider] != .signingIn {
                states[provider] = .signedOut
            }
        }
    }

    func install(_ provider: Provider) {
        states[provider] = .installing
        Task {
            let result = await Self.run("/bin/bash", ["-c", provider.installer], environment: app.childEnvironment)
            await app.lookFor(provider)
            guard result.status == 0, app.paths[provider] != nil else {
                states[provider] = .failed("\(provider.appName) didn't install. Check your connection and try again.")
                return
            }
            signIn(provider)
        }
    }

    func signIn(_ provider: Provider) {
        guard let path = app.paths[provider] else { states[provider] = .missing; return }
        states[provider] = .signingIn
        let environment = app.childEnvironment
        Task {
            let result = await Self.run(path, provider.signInArguments, environment: environment, timeout: 600) { line in
                // If it shows a link instead of opening one, open it.
                if let range = line.range(of: #"https://\S+"#, options: .regularExpression), !line.lowercased().contains("opening"),
                   let url = URL(string: String(line[range])) {
                    DispatchQueue.main.async { NSWorkspace.shared.open(url) }
                }
            }
            if result.status != 0 && states[provider] == .signingIn {
                states[provider] = .failed("Signing in didn't finish. Try again.")
            }
            refresh(provider)
        }
        polls[provider]?.invalidate()
        polls[provider] = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh(provider) }
        }
    }

    private static func isReady(_ state: State) -> Bool { if case .ready = state { true } else { false } }

    struct Result: Sendable { let status: Int32; let output: String }

    /// Runs a command off the main thread, handing each line of its output to `line` as it comes.
    static func run(_ path: String, _ arguments: [String], environment: [String: String], timeout: TimeInterval = 300,
                    line: (@Sendable (String) -> Void)? = nil) async -> Result {
        await Task.detached { runBlocking(path, arguments, environment: environment, timeout: timeout, line: line) }.value
    }

    nonisolated private static func runBlocking(_ path: String, _ arguments: [String], environment: [String: String],
                                            timeout: TimeInterval, line: (@Sendable (String) -> Void)?) -> Result {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        let buffer = LineBuffer()
        let output = TextBox()
        pipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            guard !chunk.isEmpty else { return }
            for text in buffer.lines(adding: chunk) {
                line?(text)
                output.append(text + "\n")
            }
        }
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        guard (try? process.run()) != nil else { return Result(status: -1, output: "") }
        if finished.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            finished.wait()
        }
        pipe.fileHandleForReading.readabilityHandler = nil
        // What's left in the pipe, then a last line with no newline yet: a long answer (Codex's model list is over
        // half a megabyte on one line) can still be on its way when the process ends.
        for text in buffer.lines(adding: pipe.fileHandleForReading.readDataToEndOfFile()) {
            line?(text)
            output.append(text + "\n")
        }
        let rest = buffer.rest()
        if !rest.isEmpty {
            line?(rest)
            output.append(rest)
        }
        return Result(status: process.terminationStatus, output: output.text)
    }
}

/// Text collected from more than one thread.
final class TextBox: @unchecked Sendable {
    private var value = ""
    private let lock = NSLock()
    func append(_ text: String) { lock.lock(); value += text; lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return value }
}

/// Keeps macOS's Dock from staying hidden when Petal can't give it back itself: a small job macOS runs every
/// 30 seconds that, when Petal isn't running (a crash, Force Quit) and the Dock's own settings are still saved,
/// puts them back. If Petal.app has been deleted, it also removes itself.
@MainActor
enum DockGuard {
    static let label = "tech.edgetr.petal.guard"
    static var plist: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/LaunchAgents/\(label).plist") }

    static func install() {
        let app = Bundle.main.bundlePath
        let backup = Config.folder.appending(path: "macos-dock.json").path
        let script = """
        app='\(app)'; backup='\(backup)'; plist='\(plist.path)'; tiles='\(SystemDock.tilesBackup.path)'; login='\(SystemDock.kept.path)'; giving='\(SystemDock.giving.path)'
        \(PetalProcess.shellDockRunning)
        if [ ! -d "$app" ] && [ ! -f "$backup" ]; then launchctl bootout gui/$(id -u)/\(label) 2>/dev/null; rm -f "$plist"; exit 0; fi
        [ -f "$backup" ] || exit 0
        if [ -d "$app" ] && petal_dock; then exit 0; fi
        # Petal left the Dock hidden for the next login (SystemDock.keepThroughLogin): it's on its way, or the person is
        # still logging out. Not here in a while (logging out was cancelled, or the login item is off): opened.
        if [ -d "$app" ] && [ -f "$login" ]; then
          sleep 20
          if [ ! -f "$login" ] || petal_dock; then exit 0; fi
          rm -f "$login"; open "$app"; exit 0
        fi
        # A Petal opening from here on waits until this is done (SystemDock.replace); one that opened just before keeps the files.
        if ! mkdir "$giving" 2>/dev/null; then
          [ -n "$(find "$giving" -maxdepth 0 -mmin +1 2>/dev/null)" ] || exit 0
          touch "$giving"
        fi
        trap 'rmdir "$giving" 2>/dev/null' EXIT
        if [ -d "$app" ] && petal_dock; then exit 0; fi
        delay="$(plutil -extract autohide-delay raw -o - "$backup" 2>/dev/null)"
        # A saved wait that long is Petal's own hiding, saved after the Dock was hidden: macOS's default goes back instead (SystemDockRules.own).
        case "$delay" in ''|*[!0-9.]*) ;; *) if awk -v d="$delay" 'BEGIN { exit !(d + 0 >= \(SystemDockRules.hiddenDelay)) }'; then delay=hidden; fi ;; esac
        if [ "$delay" != hidden ] && [ "$(plutil -extract autohide raw -o - "$backup" 2>/dev/null)" = "true" ]; then
          defaults write com.apple.dock autohide -bool true
        else
          defaults write com.apple.dock autohide -bool false
        fi
        case "$delay" in ''|*[!0-9.]*) defaults delete com.apple.dock autohide-delay 2>/dev/null ;; *) defaults write com.apple.dock autohide-delay -float "$delay" ;; esac
        if grep -q '"autohide-time-modifier"' "$backup"; then
          pace="$(plutil -extract autohide-time-modifier raw -o - "$backup" 2>/dev/null)"
          case "$pace" in ''|*[!0-9.]*) defaults delete com.apple.dock autohide-time-modifier 2>/dev/null ;; *) defaults write com.apple.dock autohide-time-modifier -float "$pace" ;; esac
        fi
        if grep -q '"orientation"' "$backup"; then
          side="$(plutil -extract orientation raw -o - "$backup" 2>/dev/null)"
          case "$side" in left|right|bottom) defaults write com.apple.dock orientation -string "$side" ;; *) defaults delete com.apple.dock orientation 2>/dev/null ;; esac
        fi
        if grep -q '"tilesize"' "$backup"; then
          size="$(plutil -extract tilesize raw -o - "$backup" 2>/dev/null)"
          case "$size" in ''|*[!0-9.]*) defaults delete com.apple.dock tilesize 2>/dev/null ;; *) defaults write com.apple.dock tilesize -float "$size" ;; esac
        fi
        if grep -q '"no-bouncing"' "$backup"; then
          if [ "$delay" != hidden ] && [ "$(plutil -extract no-bouncing raw -o - "$backup" 2>/dev/null)" = "true" ]; then defaults write com.apple.dock no-bouncing -bool true; else defaults delete com.apple.dock no-bouncing 2>/dev/null; fi
        fi
        # What it held and how it looked (SystemDock.mirrored). Importing only adds and replaces: what wasn't set goes first.
        if [ -f "$tiles" ]; then
          for key in \(SystemDock.mirrored.joined(separator: " ")); do
            /usr/libexec/PlistBuddy -c "Print :$key" "$tiles" >/dev/null 2>&1 || defaults delete com.apple.dock "$key" 2>/dev/null
          done
          defaults import com.apple.dock "$tiles"
        fi
        rm -f "$backup" "$tiles" "$login"
        killall Dock
        """
        let contents: [String: Any] = ["Label": label, "ProgramArguments": ["/bin/sh", "-c", script],
                                       "StartInterval": 30, "RunAtLoad": true, "ProcessType": "Background"]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: contents, format: .xml, options: 0) else { return }
        if (try? Data(contentsOf: plist)) == data { return }   // already in place, for this copy of Petal
        try? FileManager.default.createDirectory(at: plist.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: plist, options: .atomic)
        let uid = String(getuid())
        run("/bin/launchctl", ["bootout", "gui/\(uid)/\(label)"])
        run("/bin/launchctl", ["bootstrap", "gui/\(uid)", plist.path])
    }

    private static func run(_ path: String, _ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }
}

/// Stays by the dock while it runs, as a process of its own (`Petal --watch-dock <pid>`): should Petal ever end without
/// quitting (a crash, Force Quit), it's opened again at once, as macOS does with its own Dock; the third time within two
/// minutes, macOS's Dock is given back instead. DockGuard, every 30 seconds, is for when this is gone too.
enum DockWatch {
    @MainActor static func start() {
        guard !Headless.on, let program = Bundle.main.executableURL else { return }
        let process = Process()
        process.executableURL = program
        process.arguments = ["--watch-dock", String(getpid())]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard watching == nil, (try? process.run()) != nil else { return }
        watching = process
    }
    @MainActor private static var watching: Process?

    private static let crashes = Config.folder.appending(path: "macos-dock.crashes")

    @MainActor static func run(_ pid: pid_t) -> Never {
        setsid()
        let queue = kqueue()
        var wanted = kevent(ident: UInt(pid), filter: Int16(EVFILT_PROC), flags: UInt16(EV_ADD | EV_ONESHOT), fflags: UInt32(NOTE_EXIT), data: 0, udata: nil)
        if kevent(queue, &wanted, 1, nil, 0, nil) == 0 {
            var happened = kevent()
            while kevent(queue, nil, 0, &happened, 1, nil) < 0 && errno == EINTR {}
        }
        // Quit as it should: macOS's Dock is back, or stays away on purpose until the next login.
        let there = { (url: URL) in FileManager.default.fileExists(atPath: url.path) }
        guard SystemDock.isReplaced, !there(SystemDock.kept) else { exit(0) }
        let now = Date().timeIntervalSince1970
        let lately = ((try? String(contentsOf: crashes, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { Double($0) }.filter { now - $0 < 120 && $0 <= now }
        guard lately.count < 2, there(Bundle.main.bundleURL) else {
            try? FileManager.default.removeItem(at: crashes)
            SystemDock.restore(leftover: true)
            exit(0)
        }
        try? Data((lately + [now]).map { "\($0)\n" }.joined().utf8).write(to: crashes, options: .atomic)
        usleep(300_000)   // Launch Services hears a moment later that it's gone
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = [Bundle.main.bundlePath]
        try? open.run()
        open.waitUntilExit()
        exit(0)
    }
}
