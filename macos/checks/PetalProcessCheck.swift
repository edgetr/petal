import Foundation

/// Which Petal processes count as the app (PetalProcess): the launch check and doctor must never take a benchmark, a
/// snapshot, the AI's tools or a command for a second Petal. Never looks at a real Petal.
@main
struct PetalProcessCheck {
    static var failed = 0

    static func expect(_ condition: Bool, _ what: String) {
        if !condition { failed += 1; print("FAIL: \(what)") }
    }

    static func main() {
        let petal = "/Applications/Petal.app/Contents/MacOS/Petal"
        let apps: [[String]] = [
            [petal], [petal, "-psn_0_12345"], [petal, "-NSDocumentRevisionsDebugMode", "YES"],
            ["/Users/me/petal/macos/build/Petal.app/Contents/MacOS/Petal"],
        ]
        for argv in apps { expect(PetalProcess.isApp(arguments: argv), "the app: \(argv)") }
        let others: [[String]] = [
            [petal, "--mcp"], [petal, "--bench"], [petal, "--bench-dock"], [petal, "--bench-settings"],
            [petal, "--bench-windows", "--runs", "20", "--only", "Chat, 60 messages", "--json", "/tmp/a.json"],
            [petal, "--bench-windows-child", "settings"], [petal, "--bench-windows-idle", "Chat, 60 messages"],
            [petal, "--snapshot", "/tmp/snap"], [petal, "--routines-check", "--ai"], [petal, "--restore-dock"], [petal, "--watch-dock", "412"], [petal, "--dock-check"],
            [petal, "--display-check", "/tmp/shots"], [petal, "--display-check"],
            [petal, "--browser-check"], [petal, "--browser-check", "--live", "/tmp/shots"], [petal, "--browser-check", "--live"],
            [petal, "--look-check", "com.apple.Safari"], [petal, "--look-check"],
            [petal, "--helpers-check"], [petal, "--helpers-check", "--ai"], [petal, "--notes-desk-check"], [petal, "--viewer-check", "/tmp/a.pdf"], [petal, "--viewer-check"],
            [petal, "--bench-notes"], [petal, "--bench-notes", "--json", "/tmp/n.json"],
            [petal, "set", "notes", "on"], [petal, "doctor"], [petal, "report"], [petal, "run", "--key", "x", "--", "env"],
            [petal, "no-such-command"], [petal, "-psn_0_1", "--mcp"],
            // A flag this Petal has never heard of (a newer Petal's check, run beside this one): never the app.
            [petal, "--something-check"], [petal, "--future-check", "--live", "/tmp/x"], [petal, "--flag", "value"],
            [petal, "-psn_0_1", "--something-check"], [petal, "--live", "/tmp/x"], [petal, "--ai"], [petal, "--"],
        ]
        for argv in others { expect(!PetalProcess.isApp(arguments: argv), "not the app: \(argv)") }
        // The real launches still are: nothing, and macOS's own arguments (one dash, with their values).
        let real: [[String]] = [
            [petal], [petal, "-psn_0_98765"], [petal, "-NSDocumentRevisionsDebugMode", "YES"], [petal, "-AppleLanguages", "(tr)"],
            [petal, "-ApplePersistenceIgnoreState", "YES"], [petal, "-psn_0_1", "-NSDocumentRevisionsDebugMode", "YES"],
        ]
        for argv in real { expect(PetalProcess.isApp(arguments: argv), "a real launch: \(argv)") }
        // An older Petal's Dock guard may still start `--watch-dock` or `--restore-dock`: a flag this one doesn't know.
        for argv in [[petal, "--something-check"], [petal, "--flag", "value"], [petal, "--watch-dock", "412"], [petal, "--restore-dock"]] {
            guard case .usage(let message) = PetalProcess.parse(argv) else { expect(false, "\(argv) says it doesn't know the flag: \(PetalProcess.parse(argv))"); continue }
            expect(message.contains(argv[1]), "an unknown flag is named: \(message)")
        }

        // What main.swift starts each as: the same parser, so a process is the app exactly when it starts as it.
        typealias L = PetalProcess.Launch
        let launches: [([String], L)] = [
            ([petal], .app), ([petal, "-psn_0_1"], .app), ([petal, "-NSDocumentRevisionsDebugMode", "YES"], .app),
            ([petal, "--mcp"], .mcp), ([petal, "-psn_0_1", "--mcp"], .mcp),
            ([petal, "run", "--key", "x", "--", "x", "--mcp"], .command(["run", "--key", "x", "--", "x", "--mcp"])),
            ([petal, "set", "notes", "on"], .command(["set", "notes", "on"])), ([petal, "no-such-command"], .command(["no-such-command"])),
            ([petal, "-h"], .help), ([petal, "--help"], .help),
            ([petal, "--snapshot", "/tmp/snap"], .snapshot("/tmp/snap")),
            ([petal, "--display-check", "/tmp/shots"], .displayCheck("/tmp/shots")),
            ([petal, "--browser-check"], .browserCheck(live: nil)), ([petal, "--browser-check", "--live", "/tmp/shots"], .browserCheck(live: "/tmp/shots")),
            ([petal, "--look-check", "com.apple.Safari", "--find", "word"], .lookCheck("com.apple.Safari")),
            ([petal, "--bench-windows-idle", "Settings: AI"], .benchWindowsIdle("Settings: AI")),
            ([petal, "--bench-windows-child", "settings"], .benchWindowsChild(settingsOnly: true)),
            ([petal, "--bench-windows-child"], .benchWindowsChild(settingsOnly: false)),
            ([petal, "--bench-windows", "--runs", "20", "--only", "Chat, 60 messages", "--json", "/tmp/a.json"], .benchWindows(settingsOnly: false)),
            ([petal, "--bench-settings"], .benchWindows(settingsOnly: true)),
            ([petal, "--bench-notes", "--json", "/tmp/n.json"], .benchNotes),
            ([petal, "--bench"], .bench),
            ([petal, "--routines-check", "--ai"], .routinesCheck(ai: true)), ([petal, "--routines-check"], .routinesCheck(ai: false)),
            ([petal, "--helpers-check", "--ai"], .helpersCheck(ai: true)), ([petal, "--helpers-check"], .helpersCheck(ai: false)),
            ([petal, "--notes-desk-check"], .notesDeskCheck),
        ]
        for (argv, launch) in launches {
            let parsed = PetalProcess.parse(argv)
            expect(parsed == launch, "\(argv) starts as \(launch), parsed \(parsed)")
        }
        // Written wrong: its usage and a non-zero exit before the app starts, so never the app.
        let malformed: [[String]] = [
            [petal, "--snapshot"], [petal, "--snapshot", "--ai"], [petal, "--bench-windows-idle"], [petal, "--bench-dock"],
            [petal, "--bench-windows-idle", "--runs"], [petal, "--bench-nope"], [petal, "--benchmark"], [petal, "-psn_0_1", "--bench-x"],
            [petal, "--bench-windows", "--runs"], [petal, "--bench-windows", "--runs", "many"], [petal, "--bench-settings", "--json"],
            [petal, "--bench-windows", "--only"], [petal, "--bench-notes", "--json"], [petal, "--browser-check", "--live"],
            [petal, "--look-check"],
        ]
        for argv in malformed {
            guard case .usage(let message) = PetalProcess.parse(argv) else { expect(false, "\(argv) is written wrong: \(PetalProcess.parse(argv))"); continue }
            expect(message.contains("usage: Petal --"), "\(argv) says how it's written: \(message)")
            expect(!PetalProcess.isApp(arguments: argv), "written wrong, not the app: \(argv)")
        }

        // This process's own arguments, as sysctl gives them.
        let mine = PetalProcess.arguments(of: getpid())
        expect(mine == CommandLine.arguments, "own arguments read back: \(String(describing: mine)) vs \(CommandLine.arguments)")
        expect(PetalProcess.arguments(of: 999_999) == nil, "a process that doesn't exist has no arguments")
        expect(PetalProcess.isApp(pid: 999_999), "unreadable arguments count as the app")


        if failed > 0 { print("petal process: \(failed) failed"); exit(1) }
        print("petal process: all checks passed")
    }
}
