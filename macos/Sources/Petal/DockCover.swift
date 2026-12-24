import AppKit

/// Keeps macOS's own Dock out of sight while one of its menus is open. Its menu needs the Dock out for as long as it's
/// open (nothing sends it back without closing the menu), and it comes out over Petal's, with other dots, no buttons of
/// Petal's and none of the person's dimming: the dock would change under the menu. So Petal's dock goes above it, and
/// between the two a picture of what was behind the dock just before, which Petal's glass then shows as it did.
///
/// The picture is of the dock's own strip of the screen, held in memory while the menu is open and shown nowhere else.
/// Without Screen Recording (or if it takes too long) there's none, and Petal's dock steps aside for macOS's instead
/// (`DockController.menuOpen`).
@MainActor
final class DockCover {
    static let shared = DockCover()

    /// How long the menu waits for the picture, which takes about 10 ms (the first since Petal opened, more: `warm`).
    private static let patience = 0.12
    private static let queue = DispatchQueue(label: "petal.dockcover", qos: .userInteractive)
    private var cover: NSPanel?
    private weak var raised: DockPanel?
    /// Counts menus: a cover is taken away by the last one it was put up for.
    private var turn = 0
    private var warmed = false

    /// What's on the screen below a window, in `area` (top-left origin). ScreenCaptureKit takes 60 ms and more for the
    /// same, too long to hold a menu for. Looked up by name: gone from a later macOS, there's no picture.
    nonisolated private static func picture(below window: CGWindowID, in area: CGRect, sharp: Bool) -> CGImage? {
        typealias Take = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard CGPreflightScreenCaptureAccess(), let found = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        let options: CGWindowImageOption = sharp ? .bestResolution : .nominalResolution
        return unsafeBitCast(found, to: Take.self)(area, CGWindowListOption.optionOnScreenBelowWindow.rawValue, window, options.rawValue)?.takeRetainedValue()
    }

    /// The pointer came to the dock: the first picture takes longest, so one is taken and dropped.
    func warm(_ panel: DockPanel) {
        guard !warmed, !Headless.on else { return }
        warmed = true
        let number = CGWindowID(panel.windowNumber), area = CGRect(origin: .zero, size: CGSize(width: 8, height: 8))
        Self.queue.async { _ = Self.picture(below: number, in: area, sharp: false) }
    }

    /// Puts the cover up behind `panel`, before macOS's Dock comes out. `done` says whether it's there.
    func put(behind panel: DockPanel, _ done: @escaping @MainActor (Bool) -> Void) {
        turn += 1
        if raised === panel { return done(true) }   // still up from the menu before
        guard let screen = panel.screenRef, let top = Screens.all.first?.frame.maxY else { return done(false) }
        // Past the glass a little, for what macOS's Dock draws around its own.
        let area = panel.glassFrame.insetBy(dx: -12, dy: -12).intersection(screen.frame).integral, scale = screen.backingScaleFactor
        let flipped = CGRect(x: area.minX, y: top - area.maxY, width: area.width, height: area.height), number = CGWindowID(panel.windowNumber)
        var answered = false
        let answer: @MainActor (CGImage?) -> Void = { image in
            guard !answered else { return }
            answered = true
            guard let image else { return done(false) }
            self.show(image, at: area, scale: scale, behind: panel)
            // On the screen before the Dock is: AppKit sends both windows' changes as this turn of the run loop ends.
            CATransaction.flush()
            DispatchQueue.main.async { MainActor.assumeIsolated { done(true) } }
        }
        Self.queue.async {
            let image = Self.picture(below: number, in: flipped, sharp: scale > 1)
            DispatchQueue.main.async { MainActor.assumeIsolated { answer(image) } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.patience) { MainActor.assumeIsolated { answer(nil) } }
    }

    private func show(_ image: CGImage, at area: CGRect, scale: CGFloat, behind panel: DockPanel) {
        let cover = self.cover ?? {
            let made = NSPanel(contentRect: area, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            made.isReleasedWhenClosed = false
            made.hasShadow = false
            made.isOpaque = false
            made.backgroundColor = .clear
            made.ignoresMouseEvents = true
            made.animationBehavior = .none
            made.hidesOnDeactivate = false
            made.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            made.contentView = NSView()
            made.contentView?.wantsLayer = true
            made.setAccessibilityElement(false)
            self.cover = made
            return made
        }()
        let dock = DockPanel.resting.rawValue
        cover.level = NSWindow.Level(rawValue: dock + 1)
        cover.setFrame(area, display: false)
        cover.contentView?.layer?.contentsScale = scale
        cover.contentView?.layer?.contents = image
        cover.orderFrontRegardless()
        panel.level = NSWindow.Level(rawValue: dock + 2)
        raised = panel
    }

    /// Which menu it's up for now: `take(_:)` with an earlier one leaves it.
    var current: Int { turn }

    /// macOS's Dock is back out of sight: the cover goes.
    func take(_ turn: Int) {
        guard turn == self.turn else { return }
        raised?.level = DockPanel.resting
        raised = nil
        cover?.orderOut(nil)
        cover?.contentView?.layer?.contents = nil
    }
}
