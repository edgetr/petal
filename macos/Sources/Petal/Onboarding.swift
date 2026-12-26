import AppKit
import Combine
import SwiftUI

/// The first launch: what a note is, and only what has to be decided now. "Get started" (or closing the window) opens
/// Petal Notes. Everything Petal may be allowed is asked where it's first used; the one permission here is what lets a
/// note stay on a window or a page.
@MainActor
final class Welcome {
    private var window: NSWindow?
    var isOpen: Bool { window?.isVisible ?? false }

    func show() {
        if isOpen, let window { return PetalWindow.bringForward(window) }
        PetalApp.shared.refreshSystemFacts()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: WelcomeView.width, height: WelcomeView.height),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.setGlassContent(WelcomeView { [weak self] in self?.window?.close() }.environment(PetalApp.shared))
        window.letContentGoWhenClosed()
        // Closed with its own button: as "Get started", so the welcome doesn't come back at every launch.
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated {
                let app = PetalApp.shared
                guard !app.config.welcomed else { return }
                app.config.finishWelcome()
                app.notesWindow.show()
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
    @State private var atLogin = true
    @State private var ai = false
    /// Checked every second; the window draws again only when it changes.
    @State private var trusted = Windows.trusted
    @State private var asked = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()
    static let width: CGFloat = 640
    static let height: CGFloat = 508

    var body: some View {
        ZStack {
            Backdrop()
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 48, height: 48)
                    Text("Welcome to Petal").font(.system(size: TextSize.large, weight: .bold))
                }
                WelcomePapers()
                    .padding(.top, 22)
                VStack(spacing: 0) {
                    WelcomeRow(title: "A new note on what’s in front") {
                        PartMark(part: .notes, size: WelcomeLook.mark)
                    } trailing: {
                        KeyCaps(text: "⌃⌥N")
                    }
                    // What macOS still needs from the person, once they've asked for it (macOS 27.3's list).
                    WelcomeRow(title: "Notes stay on their window or page", help: asked && Windows.overrides && !trusted ? Windows.howToAdd : nil,
                               hint: "macOS asks for this permission. Without it, notes stay on the Desktop.") {
                        Image(systemName: "macwindow.on.rectangle")
                    } trailing: {
                        if trusted {
                            AllowedMark()
                        } else {
                            Button("Allow…") {
                                asked = true
                                Windows.askForPermission()
                            }
                            .buttonStyle(.glass).controlSize(.small)
                        }
                    }
                    WelcomeRow(title: "Petal AI", hint: "Write @Petal on a note, and it’s done for you there.") {
                        PartMark(part: .ai, size: WelcomeLook.mark)
                    } trailing: {
                        Toggle("", isOn: $ai).toggleStyle(.switch).labelsHidden().controlSize(.small)
                    }
                    WelcomeRow(title: "Open Petal at login") {
                        Image(systemName: "power")
                    } trailing: {
                        Toggle("", isOn: $atLogin).toggleStyle(.switch).labelsHidden().controlSize(.small)
                    }
                }
                .padding(.top, 18)
                Spacer(minLength: 0)
                HStack {
                    Spacer()
                    Button("Get started") {
                        // (None on this Mac yet: the chat offers to install it, when it's first opened.)
                        if !ai { app.config.set("aiProviders", [String]()) }
                        else if app.providers.isEmpty { app.config.set("aiProviders", [Provider.claude.rawValue]) }
                        app.openAtLogin = atLogin
                        app.config.finishWelcome()
                        done()
                        app.notesWindow.show()
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Color(nsColor: app.accent))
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
            let found = Provider.allCases.filter { app.paths[$0] != nil }
            app.config.set("aiProviders", found.map(\.rawValue))
            ai = !found.isEmpty
            app.aiSetup.refreshAll()
        }
    }
}

/// Three notes as they look folded on the screen (the notes' own view), each on something else: a page, a document,
/// and one with a line for Petal AI.
struct WelcomePapers: View {
    private static let papers: [(words: String, place: String, book: String, part: Part, tilt: Double)] = [
        ("Cheaper on Tuesday\nTry the 7:40, one bag each", "Flights", "Trip", .routines, -2.5),
        ("Ask about the deposit\nPage 4 says two months", "Lease.pdf", "Home", .notes, 1.5),
        ("Dinner for six\n@Petal find a table on Friday", "On screen", "Inbox", .ai, -1),
    ]
    static let side: CGFloat = 150

    var body: some View {
        HStack(spacing: 28) {
            ForEach(Self.papers, id: \.words) { item in
                PaperView(paper: Self.sample(item.words, in: item.book), color: NSColor(item.part.color), glass: false, face: .folded,
                          place: item.place, notebook: item.book, others: "", footer: "")
                    .allowsHitTesting(false)
                    .scaleEffect(Self.side / PaperLook.folded)
                    .frame(width: Self.side, height: Self.side)
                    .rotationEffect(.degrees(item.tilt))
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel("Three sticky notes: on a page, on a document, and on the screen")
    }

    /// Never saved anywhere.
    private static func sample(_ words: String, in book: String) -> PaperNote {
        PaperNote(file: NoteFile(id: "welcome-" + book, created: Date(timeIntervalSinceReferenceDate: 0), body: "# " + words),
                  url: URL(fileURLWithPath: NSTemporaryDirectory()).appending(path: book + ".md"), notebook: book)
    }
}

/// The welcome's measures, shared by its rows and the AI apps' rows (Settings and the chat).
enum WelcomeLook {
    static let margin: CGFloat = 32
    static let rowHeight: CGFloat = 38
    static let mark: CGFloat = 20
}

/// A part's line mark, the one the site shows for it (notes, Petal AI), drawn in the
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
                Text(title).font(.system(size: TextSize.body, weight: .medium))
                if let help { Text(help).font(.system(size: TextSize.small)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 12)
            trailing.accessibilityLabel(title)
        }
        .frame(height: WelcomeLook.rowHeight)
        .contentShape(.rect)
        .help(hint)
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
            Toggle(provider.name, isOn: $on).toggleStyle(.switch).labelsHidden().controlSize(.small)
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
                    }))
            }
        }
    }
}
