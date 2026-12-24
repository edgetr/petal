import AppKit
import Combine
import SwiftUI

/// The first launch: the person's dock as Petal will show it, then only what has to be decided now. "Use Petal" takes
/// the Dock's place; "Keep macOS's Dock" leaves it, as closing the window does, and Petal's settings can switch any
/// time. Petal AI and the note pad are offered, off. Everything Petal may be allowed is asked where it's first used;
/// the one permission here is optional, for what only it can give (apps' own menus, minimized windows).
@MainActor
final class Welcome {
    private var window: NSWindow?
    var isOpen: Bool { window?.isVisible ?? false }

    func show() {
        PetalApp.shared.refreshSystemFacts()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: WelcomeView.width, height: WelcomeView.height),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.setGlassContent(WelcomeView { [weak self] in self?.window?.close() }.environment(PetalApp.shared))
        window.letContentGoWhenClosed()
        // Closed with its own button, without choosing: as "Keep macOS's Dock", so the welcome doesn't come back at
        // every launch with no dock meanwhile.
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated {
                let app = PetalApp.shared
                guard !app.config.welcomed else { return }
                app.config.setDock("welcomed", true)
                app.useDock("macos")
            }
        }
        window.center()
        self.window = window
        PetalWindow.bringForward(window)
    }
}

struct WelcomeView: View {
    @Environment(PetalApp.self) private var app
    let done: () -> Void
    @State private var bringDock = true
    @State private var atLogin = true
    @State private var ai = false
    @State private var notes = false
    /// Checked every second; the window draws again only when it changes.
    @State private var trusted = Windows.trusted
    @State private var asked = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    static let width: CGFloat = 640
    static let height: CGFloat = 472

    var body: some View {
        ZStack {
            Backdrop()
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                    Text(local("Set up Petal")).font(.system(size: TextSize.large, weight: .bold))
                }
                WelcomeDock(imported: bringDock, own: (ai ? ["claude"] : []) + (notes ? [DockView.padSlot] : []))
                VStack(spacing: 0) {
                    WelcomeRow(title: "Import macOS’s Dock", hint: "Its apps, folders, size, place and magnification.") {
                        Image(systemName: "dock.rectangle")
                    } trailing: {
                        Toggle("", isOn: $bringDock).toggleStyle(.switch).labelsHidden().controlSize(.small)
                    }
                    WelcomeRow(title: "Open Petal at login") {
                        Image(systemName: "power")
                    } trailing: {
                        Toggle("", isOn: $atLogin).toggleStyle(.switch).labelsHidden().controlSize(.small)
                    }
                    // What macOS still needs from the person, once they've asked for it (macOS 27.3's list).
                    WelcomeRow(title: "Apps’ own menus and minimized windows", help: asked && Windows.overrides && !trusted ? Windows.howToAdd : nil,
                               hint: "macOS asks for this permission. The dock works without it.") {
                        Image(systemName: "macwindow.on.rectangle")
                    } trailing: {
                        if trusted {
                            AllowedMark()
                        } else {
                            Button(local("Allow…")) {
                                asked = true
                                Windows.askForPermission()
                            }
                            .buttonStyle(.glass).controlSize(.small)
                        }
                    }
                    WelcomeRow(title: "Petal AI in the dock", hint: "Ask about what’s on your screen, or have something done.") {
                        PartMark(part: .ai, size: WelcomeLook.mark)
                    } trailing: {
                        Toggle("", isOn: $ai).toggleStyle(.switch).labelsHidden().controlSize(.small)
                    }
                    WelcomeRow(title: "Sticky notes in the dock", hint: "Drag one onto a window, a page or a file.") {
                        PartMark(part: .notes, size: WelcomeLook.mark)
                    } trailing: {
                        Toggle("", isOn: $notes).toggleStyle(.switch).labelsHidden().controlSize(.small)
                    }
                }
                .padding(.top, 14)
                Spacer(minLength: 0)
                HStack(spacing: 12) {
                    Spacer()
                    Button(local("Keep macOS’s Dock")) {
                        app.config.setDock("welcomed", true)
                        app.useDock("macos")
                        done()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    Button(local("Use Petal")) {
                        if bringDock { app.config.importSystemDock() }
                        if notes { app.config.set("notesPad", true) }
                        if ai {
                            // (None on this Mac yet: the chat offers to install it, when it's first opened.)
                            if app.providers.isEmpty { app.config.set("aiProviders", [Provider.claude.rawValue]) }
                            app.config.set("aiButton", true)
                        }
                        app.openAtLogin = atLogin
                        app.config.setDock("welcomed", true)
                        app.useDock("petal")
                        done()
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Part.dock.color)
                    .controlSize(.large)
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(.horizontal, WelcomeLook.margin)
            .padding(.top, 44)
            .padding(.bottom, 24)
        }
        .frame(width: Self.width, height: Self.height)
        .onReceive(timer) { _ in
            let now = Windows.trusted
            if now != trusted { trusted = now }
        }
        .task {
            // Start with the AIs already on this Mac switched on, and none otherwise: it's optional.
            guard !Headless.on else { return }   // a benchmark changes no setting by itself
            for provider in Provider.allCases { await app.lookFor(provider) }
            app.config.set("aiProviders", Provider.allCases.filter { app.paths[$0] != nil }.map(\.rawValue))
            app.aiSetup.refreshAll()
        }
    }
}

/// The dock Petal will show, as chosen so far: with macOS's Dock's apps and folders, or only what a new one has.
struct WelcomeDock: View {
    @Environment(PetalApp.self) private var app
    let imported: Bool
    let own: [String]
    @State private var dock = ScreenDock()
    static let room: CGFloat = 84

    var body: some View {
        let width = WelcomeView.width - 2 * WelcomeLook.margin
        let length = Self.show(imported ? app.systemDockApps : [], folders: imported ? app.systemDockFolders : [], own: own, in: dock, width: width)
        DockPicture(dock: dock)
            .scaleEffect(width / length, anchor: .bottom)
            .frame(width: width, height: Self.room, alignment: .bottom)
            .accessibilityElement()
            .accessibilityLabel(local("Your dock, as Petal will show it"))
    }

    /// Fills the picture; returns the length it's laid out at: `width`, or, for more than fit there at the smallest icons
    /// a dock has, longer, to be drawn smaller.
    private static func show(_ apps: [String], folders: [String], own: [String], in dock: ScreenDock, width: CGFloat) -> CGFloat {
        let ids = apps.filter { $0 != DockController.finder && Apps.shows($0) }
        let open = Set(NSWorkspace.shared.personsApplications.compactMap(\.bundleIdentifier))
        if dock.sizing == nil { dock.sizing = 48 }   // (as macOS's comes; smaller where that many don't fit)
        let slots = CGFloat(ids.count + folders.count + own.count + 4)   // Finder, the Trash and the lines
        let length = max(width, slots * DockMetrics(tile: 20, padding: 0).pitch + DockMetrics.margins)
        dock.picture(ids.map { DockItem(id: $0, pinned: true, running: open.contains($0), windows: 0, here: true, active: false) },
                     kept: folders.map { (path: $0, file: false) }, own: own, position: "bottom", length: length)
        return length
    }
}

/// The welcome's measures, shared by its rows and the AI apps' rows (Settings and the chat).
enum WelcomeLook {
    static let margin: CGFloat = 32
    static let rowHeight: CGFloat = 38
    static let mark: CGFloat = 20
}

/// A part's line mark, the one the site's dock shows for it (notes, Petal AI), drawn in the
/// site's 24-point box and scaled to `size`; it takes the color of the text around it.
struct PartMark: View {
    let part: Part
    var size: CGFloat = 24

    var body: some View {
        let scale = size / 24
        let fit = CGAffineTransform(scaleX: scale, y: scale)
        ZStack {
            Self.lines(part).applying(fit).stroke(style: StrokeStyle(lineWidth: 1.7 * scale, lineCap: .round, lineJoin: .round))
            Self.solid(part).applying(fit).fill()
        }
        .frame(width: size, height: size)
    }

    /// What's drawn as a line.
    static func lines(_ part: Part) -> Path {
        var path = Path()
        switch part {
        case .notes:   // a paper with its corner folded
            path.move(to: CGPoint(x: 6, y: 5))
            path.addLine(to: CGPoint(x: 18, y: 5))
            path.addLine(to: CGPoint(x: 18, y: 14))
            path.addLine(to: CGPoint(x: 13.5, y: 19))
            path.addLine(to: CGPoint(x: 6, y: 19))
            path.closeSubpath()
            path.move(to: CGPoint(x: 18, y: 14))
            path.addLine(to: CGPoint(x: 13.5, y: 14))
            path.addLine(to: CGPoint(x: 13.5, y: 19))
        default: break
        }
        return path
    }

    /// What's drawn filled.
    static func solid(_ part: Part) -> Path {
        var path = Path()
        switch part {
        case .ai:      // Petal's own pointer
            path.move(to: CGPoint(x: 6.5, y: 3.5))
            path.addLine(to: CGPoint(x: 6.5, y: 18.7))
            path.addLine(to: CGPoint(x: 10.6, y: 14.9))
            path.addLine(to: CGPoint(x: 12.8, y: 20.4))
            path.addLine(to: CGPoint(x: 15.6, y: 19.2))
            path.addLine(to: CGPoint(x: 13.4, y: 14))
            path.addLine(to: CGPoint(x: 18.3, y: 14.2))
            path.closeSubpath()
        default: break
        }
        return path
    }
}

/// One line of the welcome: a small mark, what it is, and its one control at the end.
struct WelcomeRow<Mark: View, Trailing: View>: View {
    let title: String
    /// A small line under the title, only for what its button can't say.
    var help: String?
    /// What it is, as the pointer rests on it.
    var hint = ""
    @ViewBuilder var mark: Mark
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            mark.font(.system(size: TextSize.heading)).foregroundStyle(.secondary)
                .frame(width: WelcomeLook.mark, height: WelcomeLook.mark)
            VStack(alignment: .leading, spacing: 1) {
                Text(local(title)).font(.system(size: TextSize.body, weight: .medium))
                if let help { Text(local(help)).font(.system(size: TextSize.small)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 12)
            trailing.accessibilityLabel(local(title))
        }
        .frame(height: WelcomeLook.rowHeight)
        .contentShape(.rect)
        .help(local(hint))
    }
}

/// One AI app: whether Petal uses it, its state, and the one thing to do next (install it, sign in, or nothing).
struct ProviderRow: View {
    @Environment(PetalApp.self) private var app
    let provider: Provider
    @Binding var on: Bool

    var body: some View {
        let setup = app.aiSetup
        let state = setup.state(provider)
        // On an API key, being signed in doesn't matter: the key does (Settings › Petal AI has its field).
        let keyed: Bool? = switch state {
        case .signedOut, .ready: app.usesAPIKey(provider) ? app.apiKeyCheck.savedKey(provider) != nil : nil
        default: nil
        }
        HStack(spacing: 12) {
            ProviderMark(provider: provider).frame(width: WelcomeLook.mark, height: WelcomeLook.mark)
            Text(provider.name)
                .font(.system(size: TextSize.body, weight: .medium))
            Spacer(minLength: 12)
            // Before installing or signing in: whose plan it uses.
            if on, state == .missing || state == .signedOut {
                Text(provider.plan).font(.system(size: TextSize.small)).foregroundStyle(.secondary).lineLimit(1)
            }
            if on { ProviderStatus(provider: provider, state: state, keyed: keyed) }
            Toggle("", isOn: $on).toggleStyle(.switch).labelsHidden().controlSize(.small)
        }
        .frame(height: WelcomeLook.rowHeight)
    }
}

/// Where an AI app that's switched on stands, in a few words at most, and the one thing to do next.
struct ProviderStatus: View {
    @Environment(PetalApp.self) private var app
    let provider: Provider
    let state: AISetup.State
    /// On an API key: whether one is saved (nil: it uses the person's own sign-in).
    let keyed: Bool?

    var body: some View {
        let setup = app.aiSetup
        if let keyed {
            said(keyed ? "\(provider.keyMaker) API key" : "Needs your \(provider.keyMaker) API key")
        } else {
            switch state {
            case .checking:
                ProgressView().controlSize(.small)
            case .installing:
                said("Installing…")
                ProgressView().controlSize(.small)
            case .signingIn:
                said("Finish signing in in your browser")
                ProgressView().controlSize(.small)
            case .missing:
                Button("Install") { setup.install(provider) }.buttonStyle(.glass).controlSize(.small)
            case .signedOut:
                Button("Sign in…") { setup.signIn(provider) }.buttonStyle(.glass).controlSize(.small)
            case .failed(let text):
                said(text)
                Button("Try again") { setup.refresh(provider) }.buttonStyle(.glass).controlSize(.small)
            case .ready(let email):
                said(email.isEmpty ? "Signed in" : email)
            }
        }
    }

    private func said(_ text: String) -> some View {
        Text(text).font(.system(size: TextSize.callout)).foregroundStyle(.secondary)
            .lineLimit(2).multilineTextAlignment(.trailing).truncationMode(.middle)
    }
}

/// The AI apps as switches, saved in aiProviders; none is fine.
struct ProviderList: View {
    @Environment(PetalApp.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Provider.allCases) { provider in
                ProviderRow(provider: provider, on: Binding(
                    get: { app.providers.contains(provider) },
                    set: { on in
                        var chosen = app.providers.filter { $0 != provider }
                        if on { chosen.append(provider) }
                        app.config.set("aiProviders", Provider.allCases.filter(chosen.contains).map(\.rawValue))
                        if on { app.aiSetup.refresh(provider) }
                        app.docks.refresh()
                    }))
            }
        }
    }
}
