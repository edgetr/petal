import Foundation

// Checks SignalRules.swift: which player's song the dock shows. Run
// with macos/checks/run.sh.
@main
struct SignalRulesCheck {
    nonisolated(unsafe) static var failures = 0
    nonisolated(unsafe) static var passed = 0

    static func expect(_ ok: Bool, _ what: String, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1 } else { failures += 1; print("FAIL \(what) \(detail())") }
    }

    static func main() {
        // Which player's song shows.
        expect(SignalRules.shownPlayer(playing: []) == nil, "no player with a song shows none")
        expect(SignalRules.shownPlayer(playing: [false, true]) == 1, "one playing shows before one paused")
        expect(SignalRules.shownPlayer(playing: [true, true]) == 0, "the first of two playing")
        expect(SignalRules.shownPlayer(playing: [false, false]) == 0, "both paused: the first")

        print("signals: \(passed) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }
}
