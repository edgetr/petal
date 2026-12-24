import AppKit
import SwiftUI

/// `Petal --bench`: times the work behind Petal's slow moments (listing apps, the window list, reading windows
/// through Accessibility) without showing or changing anything, so a change can
/// be measured before and after. Read-only.
@MainActor
enum Bench {
    static func run() -> Never {
        func time(_ name: String, runs: Int = 10, _ work: () -> Void) {
            var samples: [Double] = []
            for _ in 0..<runs {
                let start = DispatchTime.now().uptimeNanoseconds
                work()
                samples.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
            }
            samples.sort()
            let median = samples[samples.count / 2]
            print(String(format: "%-34@ median %8.2f ms   worst %8.2f ms   (%d runs)", name as NSString, median, samples.last ?? 0, runs))
        }
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }
        print("Petal bench: \(running.count) apps running, Accessibility \(Windows.trusted ? "on" : "off")")

        time("installed apps (first scan)", runs: 1) { _ = Apps.installed() }
        time("installed apps (cached)") { _ = Apps.installed() }
        time("window list (CGWindowList)") { _ = Windows.onScreen() }
        time("minimized windows, every app (AX)", runs: 3) {
            for app in running { _ = Windows.windows(of: app.processIdentifier).filter(\.minimized) }
        }
        if Windows.trusted {
            // Watching every app's windows: the observers are added on their own thread; the main thread only asks.
            let start = DispatchTime.now().uptimeNanoseconds
            AXWatcher.shared.start()
            var counts = AXWatcher.shared.counts()   // waits for the observers to be added
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            print(String(format: "%-34@ %8.2f ms   (%d apps, %d windows, off the main thread)", "watching every app (AX observers)" as NSString,
                         ms, counts.apps, counts.windows))
            AXWatcher.shared.stop()
            counts = AXWatcher.shared.counts()
            print("stopped watching: \(counts.apps) apps, \(counts.windows) windows")
        }
        time("windows of every app (AX)", runs: 3) {
            for app in running { _ = Windows.windows(of: app.processIdentifier) }
        }
        var slowest: (String, Double) = ("", 0)
        for app in running {
            let start = DispatchTime.now().uptimeNanoseconds
            _ = Windows.windows(of: app.processIdentifier)
            let ms = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            if ms > slowest.1 { slowest = (app.localizedName ?? app.bundleIdentifier ?? "?", ms) }
        }
        print(String(format: "%-34@ %8.2f ms", "slowest app to read (AX)" as NSString, slowest.1), slowest.0)
        time("AXIsProcessTrusted") { _ = AXIsProcessTrusted() }
        time("Desktop of the main screen") { _ = Spaces.desktop(on: Screens.main ?? Screens.all[0]) }
        time("app names, every running app") { for app in running { _ = Apps.name(app.bundleIdentifier ?? "") } }
        time("settings file read") {
            _ = Config.parse(Config.folder.appending(path: "settings.json"))
        }
        exit(0)
    }
}
