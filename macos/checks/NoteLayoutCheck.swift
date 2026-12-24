import CoreGraphics
import Foundation

// Checks NoteLayout.swift: telling browser tabs apart, note targets, and where a paper of Petal Notes the person moved
// sits on its window. Run with macos/checks/run.sh.
@main
struct NoteLayoutCheck {
    nonisolated(unsafe) static var failures = 0
    nonisolated(unsafe) static var passed = 0

    static func expect(_ ok: Bool, _ what: String, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1 } else { failures += 1; print("FAIL \(what) \(detail())") }
    }

    static func place(_ scope: NoteScope?, pid: Int32 = 10, app: String = "com.apple.Safari", window: UInt32? = 5, tab: NoteTab? = nil) -> NotePlace {
        NotePlace(pid: pid, app: app, appName: "Safari", window: window, title: "", desktop: 1, scope: scope, tab: tab)
    }

    static func main() {
        // MARK: Targets

        let finder = "com.apple.finder"
        let onDesktop = place(.window, app: finder, window: nil)
        let onWindow = place(.window, app: finder, window: 5)
        expect(onDesktop.target == .nothing, "a window's note asked with no window targets nothing")
        expect(onWindow.target == .window(5), "a window's note targets its window")
        expect(place(.app, app: finder, window: nil).target == .focused && place(.app, app: finder, window: 5).target == .focused,
               "only an app's note follows its app's focused window")
        expect(place(.tab, window: nil, tab: NoteTab(id: "1", url: "a", title: "")).target == .focused,
               "a tab's note whose window isn't known: whichever window shows its tab (checked before and after)")
        expect(place(.tab, window: nil).target == .nothing, "a tab's note that knows no tab and no window: nothing")

        // MARK: Browser tabs (ids, buttons, addresses)

        let a = NoteTab(id: "41", index: 2, count: 3, shared: 1, url: "https://github.com/edgetr/petal", title: "Petal")
        expect(NoteRules.sameTab(a, pid: 10, a, pid: 10), "its tab by id")
        expect(!NoteRules.sameTab(a, pid: 10, NoteTab(id: "42", index: 3, count: 3, shared: 2, url: a.url, title: "Petal"), pid: 10),
               "another tab on the same page has its own id")
        expect(NoteRules.sameTab(a, pid: 10, NoteTab(id: "41", index: 2, count: 3, url: "https://github.com/edgetr/petal/pulls", title: "Pulls"), pid: 10),
               "the tab went to another page: still its tab")
        expect(!NoteRules.sameTab(a, pid: 10, NoteTab(index: 2, count: 3, shared: 1, url: a.url, title: ""), pid: 10),
               "a tab read with no id isn't its tab by the address while the browser runs")

        // The tab read before a selection still shows after it.
        let button = NoteTab(element: 7, index: 1, count: 2, url: a.url, title: ""), lone = NoteTab(index: 1, count: 1, url: a.url, title: "")
        expect(NoteRules.stillShows(a, a) && NoteRules.stillShows(button, button), "the same id or button on the same page")
        expect(!NoteRules.stillShows(button, NoteTab(element: 8, index: 2, count: 2, url: a.url, title: "")), "another button on the same page isn't it")
        expect(!NoteRules.stillShows(button, NoteTab(element: 7, index: 1, count: 2, url: "https://x.com", title: "")), "the same button on another page isn't it")
        expect(NoteRules.stillShows(lone, lone), "Safari's only tab, with no strip, is still its window's only tab")
        expect(!NoteRules.stillShows(NoteTab(index: 1, count: 2, url: a.url, title: ""), NoteTab(index: 1, count: 2, url: a.url, title: "")),
               "one of several tabs with no button can't be told apart")
        expect(!NoteRules.stillShows(lone, button), "a second tab opened: not sure any more")

        // After the browser restarted: only an address no other tab of the browser has.
        let restartedOnly = NoteTab(id: "3", index: 1, count: 1, shared: 1, url: a.url + "/", title: "")
        expect(NoteRules.sameTab(a, pid: 10, restartedOnly, pid: 77), "the only tab of the whole browser on its address finds it")
        expect(!NoteRules.sameTab(a, pid: 10, NoteTab(id: "4", index: 2, count: 3, shared: 2, url: a.url, title: ""), pid: 77),
               "two tabs on its address anywhere in the browser: neither, whatever their places")
        expect(!NoteRules.sameTab(a, pid: 10, NoteTab(id: "4", index: 1, count: 1, url: a.url, title: ""), pid: 77),
               "nor when how many have it isn't known")
        expect(!NoteRules.sameTab(a, pid: 10, NoteTab(id: "41", index: 2, count: 3, shared: 1, url: "https://x.com", title: ""), pid: 77),
               "a reused id after a restart doesn't count")
        expect(!NoteRules.byAddress(NoteTab(id: "41", index: 1, count: 2, shared: 2, url: a.url, title: ""), restartedOnly),
               "one tab left of two alike is no more certain after a restart")
        expect(!NoteRules.byAddress(NoteTab(id: "41", url: a.url, title: ""), restartedOnly),
               "a note that never knew how many tabs had its address isn't found by it")
        expect(!NoteRules.byAddress(NoteTab(id: "41", index: 1, count: 1, shared: 1, url: a.url, title: ""),
                                    NoteTab(element: 3, index: 1, count: 1, shared: 1, url: a.url, title: "")),
               "only onto a tab with an id of its own")

        // Safari, Firefox and Zen tabs (their button in the tab strip).
        let s1 = NoteTab(element: 1, index: 2, count: 4, shared: 1, url: "https://apple.com/mac", title: "Mac")
        expect(NoteRules.sameTab(s1, pid: 10, s1, pid: 10), "its tab by button")
        expect(!NoteRules.sameTab(s1, pid: 10, NoteTab(element: 2, index: 3, count: 4, url: "https://apple.com/iphone", title: ""), pid: 10), "another tab")
        expect(NoteRules.sameTab(s1, pid: 10, NoteTab(element: 1, index: 4, count: 6, url: "https://apple.com/mac/compare", title: "Compare"), pid: 10),
               "moved in its strip and navigated: still its tab")
        expect(!NoteRules.sameTab(s1, pid: 10, NoteTab(index: 2, count: 4, shared: 1, url: s1.url, title: ""), pid: 10),
               "a tab whose button couldn't be read isn't its tab by address")
        expect(!NoteRules.sameTab(s1, pid: 10, NoteTab(element: 1, index: 1, count: 1, shared: 1, url: s1.url, title: ""), pid: 99),
               "nor by a button number from another run of the browser")

        let followed = NoteRules.follow(s1, to: NoteTab(element: 1, index: 3, count: 5, shared: 2, url: "https://apple.com/mac/compare", title: "Compare"), keepWords: true)
        expect(followed.url == "https://apple.com/mac/compare" && followed.title == "Compare" && followed.index == 3 && followed.shared == 2,
               "the note follows its tab's address, place and how many share it")
        let quiet = NoteRules.follow(NoteTab(element: 1, index: 2, count: 4, url: "", title: ""), to: s1, keepWords: false)
        expect(quiet.url.isEmpty && quiet.title.isEmpty && quiet.index == 2 && quiet.element == 1, "a private app's address and title are never kept")
        expect(NoteRules.sameURL("https://a.com/x/", "https://a.com/x"), "a trailing slash doesn't count")
        expect(NoteRules.sameURL("https://a.com/x/#top", "https://a.com/x#top"), "nor before a fragment")
        expect(!NoteRules.sameURL("https://a.com/#/inbox", "https://a.com/#/sent"), "a fragment counts")
        expect(NoteRules.sameURL("https://a.com/x#", "https://a.com/x"), "an empty fragment doesn't")
        expect(NoteRules.samePage("https://a.com/x#top", "https://a.com/x/"), "the same page, whatever its fragment")
        expect(!NoteRules.sameURL("", ""), "no address is never the same address")

        // How many tabs share an address: counted with the rule matching uses.
        let listed = ["https://a.com/app", "https://a.com/app/", "https://a.com/app#x", "https://b.com", ""]
        expect(NoteRules.shared("https://a.com/app", among: listed) == 2, "/app and /app/ are one address, counted twice",
               "\(String(describing: NoteRules.shared("https://a.com/app", among: listed)))")
        expect(NoteRules.shared("https://a.com/app/", among: listed) == 2, "from either side")
        expect(NoteRules.shared("https://a.com/app#x", among: listed) == 1, "a fragment is another address")
        expect(NoteRules.shared("https://c.com", among: listed) == nil, "not in the listing: unknown, never none")
        expect(NoteRules.shared("", among: listed) == nil && NoteRules.shared("https://a.com/app", among: [""]) == nil,
               "no address, or no listing: unknown")

        // A read that didn't count (a note's AI reading its tab) keeps the count made for the same address.
        let counted = NoteTab(id: "41", index: 1, count: 2, shared: 1, url: "https://a.com/app", title: "")
        expect(NoteRules.follow(counted, to: NoteTab(id: "41", index: 2, count: 3, url: "https://a.com/app/", title: ""), keepWords: true).shared == 1,
               "an uncounted read of the same address keeps its count")
        expect(NoteRules.follow(counted, to: NoteTab(id: "41", index: 2, count: 3, url: "https://a.com/other", title: ""), keepWords: true).shared == nil,
               "a new address drops it")
        expect(NoteRules.follow(counted, to: NoteTab(id: "41", index: 2, count: 3, shared: 2, url: "https://a.com/app", title: ""), keepWords: true).shared == 2,
               "a counted read replaces it")

        // Never saved: a tab's button means nothing once Petal quits.
        let saved = try! JSONEncoder().encode(s1)
        let back = try! JSONDecoder().decode(NoteTab.self, from: saved)
        expect(back.element == nil && back.index == 2 && back.url == s1.url, "a tab's button is never saved",
               String(data: saved, encoding: .utf8) ?? "")
        expect(!back.known && s1.known && a.known, "a tab read back from a save is known only by its address")
        let chromeBack = try! JSONDecoder().decode(NoteTab.self, from: try! JSONEncoder().encode(a))
        expect(chromeBack.id == "41" && NoteRules.sameTab(chromeBack, pid: 10, NoteTab(id: "41", url: "https://x.com", title: ""), pid: 10),
               "a Chromium tab's id is saved and finds its tab while the browser runs")

        // MARK: Private apps

        var said = place(.tab, tab: NoteTab(element: 4, index: 2, count: 4, shared: 1, url: s1.url, title: "Mac"))
        said.title = "Mac - Apple"
        let clean = said.scrubbed
        expect(clean.title.isEmpty && clean.tab?.url == "" && clean.tab?.title == "", "a private app's titles and address go")
        expect(clean.tab?.element == 4 && clean.tab?.index == 2 && clean.scope == .tab && clean.window == 5, "its tab's button and place stay")
        expect(NoteRules.sameFrame(CGRect(x: 0, y: 0, width: 800, height: 600), CGRect(x: 1, y: -2, width: 801, height: 598)) &&
               !NoteRules.sameFrame(CGRect(x: 0, y: 0, width: 800, height: 600), CGRect(x: 0, y: 0, width: 700, height: 600)),
               "frames alike within 2 points")

        // MARK: Which scripted window is the note's (Chromium's script ids aren't the window server's numbers)

        do {
        let full = CGRect(x: 0, y: 30, width: 1920, height: 992)
        let playing = ScriptedWindow(id: "1", name: "(12) Stop Picking The Wrong Model - YouTube 🔊", frame: CGRect(x: 0, y: 30, width: 1920, height: 992),
                                     tabTitle: "(12) Stop Picking The Wrong Model - YouTube")
        let axPlaying = "(12) Stop Picking The Wrong Model - YouTube - Aside"
        expect(NoteRules.scriptedWindow(title: axPlaying, frame: full, rows: [playing]) == 0,
               "a window playing sound (its scripted name ends in 🔊) is still found: the only one at its frame")
        let other = ScriptedWindow(id: "2", name: "Docs - Notes", frame: CGRect(x: 1, y: 31, width: 1919, height: 991), tabTitle: "Docs - Notes")
        expect(NoteRules.scriptedWindow(title: axPlaying, frame: full, rows: [other, playing]) == 1,
               "two maximized windows: the one whose tab's title the window's starts with")
        expect(NoteRules.scriptedWindow(title: "Docs - Notes - Aside", frame: full, rows: [other, playing]) == 0,
               "and the other by its own name")
        expect(NoteRules.scriptedWindow(title: "Mail - Aside", frame: full, rows: [other, playing]) == nil,
               "two at its frame and neither named like it: none")
        let twin = ScriptedWindow(id: "3", name: "Docs - Notes", frame: full, tabTitle: "Docs - Notes")
        expect(NoteRules.scriptedWindow(title: "Docs - Notes - Aside", frame: full, rows: [other, twin]) == nil,
               "two alike: none rather than a guess")
        let small = ScriptedWindow(id: "4", name: "Mail", frame: CGRect(x: 100, y: 100, width: 800, height: 600), tabTitle: "Mail")
        expect(NoteRules.scriptedWindow(title: "Mail - Aside", frame: full, rows: [small]) == nil, "a window elsewhere is never it")
        expect(NoteRules.scriptedWindow(title: "", frame: full, rows: [other, ScriptedWindow(id: "5", name: "", frame: full, tabTitle: "")]) == nil,
               "no title to go by among several: none")
        // A browser whose AppleScript windows report no bounds (Ardia): matched uniquely by title, never guessed.
        let ardiaA = ScriptedWindow(id: "a1", name: "RevenueCat", frame: .zero, tabTitle: "RevenueCat")
        let ardiaB = ScriptedWindow(id: "a2", name: "Clerk", frame: .zero, tabTitle: "Clerk")
        expect(NoteRules.scriptedWindow(title: "RevenueCat - Ardia", frame: full, rows: [ardiaA, ardiaB]) == 0,
               "bounds-less browser matched uniquely by title")
        expect(NoteRules.scriptedWindow(title: "RevenueCat - Ardia", frame: full, rows: [ardiaA, ardiaA]) == nil,
               "bounds-less duplicate titles: none rather than a guess")

        // MARK: Its own tab, another, or can't tell

        func safariFront(_ tab: NoteTab, pid: Int32 = 10, window: UInt32? = 5) -> FrontPlace {
            FrontPlace(pid: pid, app: "com.apple.Safari", window: window, tab: tab)
        }
        let chromeNote = place(.tab, app: "at.studio.AsideBrowser", tab: NoteTab(id: "77", url: "https://example.com/v", title: "Video"))
        func chromeFront(_ tab: NoteTab?) -> FrontPlace { FrontPlace(pid: 10, app: "at.studio.AsideBrowser", window: 5, tab: tab) }
        expect(NoteRules.tabCheck(chromeNote, chromeFront(NoteTab(id: "77", url: "https://example.com/v2", title: ""))) == .same,
               "its own tab by its id, whatever page it shows")
        expect(NoteRules.tabCheck(chromeNote, chromeFront(NoteTab(id: "78", url: "https://example.com/v", title: "Video"))) == .another,
               "another tab, even on the same address")
        expect(NoteRules.tabCheck(chromeNote, chromeFront(nil)) == .unknown, "no tab told: can't tell")
        expect(NoteRules.tabCheck(chromeNote, chromeFront(NoteTab(url: "https://example.com/v", title: "Video"))) == .unknown,
               "a tab with no id: can't tell, never matched by its address")
        let safariNote = place(.tab, tab: NoteTab(element: 3, index: 1, url: "https://example.com", title: ""))
        expect(NoteRules.tabCheck(safariNote, safariFront(NoteTab(element: 3, url: "", title: ""))) == .same, "Safari's by its button")
        expect(NoteRules.tabCheck(safariNote, safariFront(NoteTab(element: 4, url: "", title: ""))) == .another, "another button: another tab")
        expect(NoteRules.tabCheck(safariNote, safariFront(NoteTab(index: 1, url: "https://example.com", title: ""))) == .unknown,
               "no strip to tell by: can't tell")
        expect(NoteRules.tabCheck(chromeNote, FrontPlace(pid: 11, app: "at.studio.AsideBrowser", window: 5, tab: NoteTab(id: "78", url: "", title: ""))) == .unknown,
               "another run of the browser: can't tell")
        expect(TabShown.shown(tab: NoteTab(id: "77", url: "", title: ""), window: 5).showing?.window == 5 && TabShown.another.showing == nil
               && TabShown.unsure(.unknown).showing == nil, "only its own tab counts as showing")
        }

        // MARK: Where it sits

        let window = CGRect(x: 100, y: 100, width: 800, height: 600)   // y up: top at 700
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 544, height: 300)
        let topRight = NoteSpot.stick(panel: CGRect(x: 340, y: 380, width: 544, height: 300), window: window)
        expect(topRight.corner == .topRight, "nearest corner", "\(topRight)")
        expect(topRight.frame(size: size, window: window, screen: screen) == CGRect(x: 340, y: 380, width: 544, height: 300),
               "stuck where it was left", "\(topRight.frame(size: size, window: window, screen: screen))")
        let moved = window.offsetBy(dx: 200, dy: -50)
        expect(topRight.frame(size: size, window: moved, screen: screen).origin == CGPoint(x: 540, y: 330), "moves with its window")
        let wider = CGRect(x: 100, y: 100, width: 900, height: 500)   // grown right, shrunk from the top
        expect(topRight.frame(size: size, window: wider, screen: screen).origin == CGPoint(x: 440, y: 280),
               "keeps its spot from its corner when the window resizes")
        let taller = CGSize(width: 544, height: 400)
        expect(topRight.frame(size: taller, window: window, screen: screen).maxY == 680, "stuck by a top corner, it grows down")
        let bottomLeft = NoteSpot.stick(panel: CGRect(x: 120, y: 110, width: 544, height: 200), window: window)
        expect(bottomLeft.corner == .bottomLeft && bottomLeft.dx == 20 && bottomLeft.dy == 10, "bottom left", "\(bottomLeft)")
        expect(bottomLeft.frame(size: CGSize(width: 544, height: 260), window: window, screen: screen).minY == 110, "stuck by a bottom corner, it grows up")
        let off = window.offsetBy(dx: 1000, dy: 400)
        let kept = topRight.frame(size: size, window: off, screen: screen)
        expect(screen.contains(kept), "kept whole on the window's screen", "\(kept)")
        let huge = topRight.frame(size: CGSize(width: 544, height: 1200), window: window, screen: screen)
        expect(huge.maxY == screen.maxY, "taller than the screen: its top stays on it", "\(huge)")
        let outside = NoteSpot.stick(panel: CGRect(x: 950, y: 500, width: 300, height: 200), window: window)
        expect(outside.corner == .topRight && outside.dx > 0, "left beside its window, it stays beside it", "\(outside)")

        // A note left anywhere stays exactly there: over its window, beside it, or on another screen than its window's.
        let second = CGRect(x: 1440, y: 0, width: 1920, height: 1080)
        let folded = CGSize(width: 170, height: 170)
        for rect in [CGRect(x: 400, y: 300, width: 170, height: 170),      // over the middle of its window
                     CGRect(x: 1000, y: 650, width: 170, height: 170),     // beside it, on its screen
                     CGRect(x: 20, y: 20, width: 170, height: 170),        // the screen's far corner
                     CGRect(x: 2200, y: 500, width: 170, height: 170)] {   // on the second screen
            let spot = NoteSpot.stick(panel: rect, window: window)
            expect(spot.frame(size: folded, window: window, screen: screen, screens: [screen, second]) == rect, "left there, it's there", "\(rect)")
        }
        let far = NoteSpot.stick(panel: CGRect(x: 2200, y: 500, width: 170, height: 170), window: window)
        expect(far.frame(size: folded, window: window, screen: screen) != CGRect(x: 2200, y: 500, width: 170, height: 170),
               "(kept to the window's own screen, it would be pulled back)")
        // It keeps that spot as it opens and folds: its stuck corner stays put, and folded again it's back exactly.
        let overWindow = CGRect(x: 400, y: 300, width: 170, height: 170)
        let stuck = NoteSpot.stick(panel: overWindow, window: window)
        let opened = stuck.frame(size: CGSize(width: 360, height: 420), window: window, screen: screen, screens: [screen, second])
        expect(NoteSpot.point(stuck.corner, of: opened) == NoteSpot.point(stuck.corner, of: overWindow), "opened, its stuck corner hasn't moved", "\(opened)")
        expect(stuck.frame(size: folded, window: window, screen: screen, screens: [screen, second]) == overWindow, "folded again: exactly where it was")
        // And as its window moves or resizes, by the same corner.
        expect(stuck.frame(size: folded, window: moved, screen: screen, screens: [screen, second]) == overWindow.offsetBy(dx: 200, dy: -50), "it moves with its window")
        expect(far.frame(size: folded, window: moved, screen: screen, screens: [screen, second]) == CGRect(x: 2400, y: 450, width: 170, height: 170),
               "on the second screen too")
        // Kept whole on the screen it's on: one pushed past an edge moves in from it, on that screen.
        let edge = far.frame(size: folded, window: window.offsetBy(dx: 1100, dy: 0), screen: screen, screens: [screen, second])
        expect(second.contains(edge) && edge.maxX == second.maxX, "past the second screen's edge: whole on it", "\(edge)")
        // On no screen at all (its screen unplugged): whole on its window's.
        let gone = far.frame(size: folded, window: window, screen: screen, screens: [screen])
        expect(screen.contains(gone), "its screen gone: on the window's screen", "\(gone)")

        // MARK: Coordinates and screens

        expect(NoteRules.appKitFrame(CGRect(x: 10, y: 25, width: 100, height: 50), primaryHeight: 900) == CGRect(x: 10, y: 825, width: 100, height: 50),
               "Accessibility's frame in AppKit's coordinates")
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        expect(NoteRules.screen(for: CGRect(x: -500, y: 100, width: 800, height: 600), in: [screen, left]) == left, "the screen it covers most")
        expect(NoteRules.screen(for: CGRect(x: 5000, y: 5000, width: 10, height: 10), in: [screen, left]) == screen, "on none: the first")

        print(failures == 0 ? "ok: \(passed) checks" : "\(failures) of \(passed + failures) checks failed")
        exit(failures == 0 ? 0 : 1)
    }
}
