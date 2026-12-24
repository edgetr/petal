import AppKit
import ApplicationServices
import Observation

/// What apps signal to the dock: badges, asking for attention, installs and downloads, what's playing, and whether the
/// Trash has anything in it.
@MainActor @Observable
final class Signals {
    /// Badge text by app ("3", "•"): the open apps' own, and what macOS's Dock says of the others.
    var badges: [String: String] { closedBadges.merging(openBadges) { _, open in open } }
    private var openBadges: [String: String] = [:]
    private var closedBadges: [String: String] = [:]
    /// Apps asking for the person now: their icons bounce until they're looked at.
    private(set) var asking: Set<String> = []
    /// Icons to hop once each time their count goes up: a folder a download just landed in.
    private(set) var bounces: [String: Int] = [:]
    /// Downloads in progress, 0–1, by the folder they land in (the stack's path, with ~).
    private(set) var progress: [String: Double] = [:]
    /// Apps being installed or updated, 0–1, and those Screen Time holds back (macOS's Dock says both).
    private(set) var installing: [String: Double] = [:]
    private(set) var limited: Set<String> = []
    private(set) var nowPlaying: NowPlaying?
    private(set) var artwork: NSImage?
    /// Music or Spotify, running and not yet asked whether Petal may see what's playing: its preview offers to ask.
    private(set) var playersWaiting: Set<String> = []
    private(set) var trashEmpty = true

    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var subscribers: [Any] = []
    @ObservationIgnored private var active: [ObjectIdentifier: (folder: String, progress: Progress)] = [:]
    @ObservationIgnored private var observations: [ObjectIdentifier: NSKeyValueObservation] = [:]
    @ObservationIgnored private var tick = 0
    @ObservationIgnored private var askingPlayers = false

    @ObservationIgnored private var watched: [String] = []
    @ObservationIgnored private var trashWatch: SettingWatch?
    @ObservationIgnored private lazy var folders = FolderWatcher("petal.folders") { [weak self] folder, _ in
        DispatchQueue.main.async { MainActor.assumeIsolated { self?.folderChanged(folder) } }
    }

    /// Watches the dock's folders for downloads and new files again when they change.
    func watch(_ folders: [String]) {
        guard folders != watched else { return }
        watched = folders
        watchDownloads(in: folders)
        self.folders.watch(folders)
    }

    func start(watchFolders: [String]) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer?.tolerance = 0.2
        watch(watchFolders)
        // macOS's Dock keeps an eye on every disk's Trash, with no permission to give, and says whether it's full.
        trashWatch = SettingWatch("com.apple.dock", ["trash-full"]) { [weak self] in self?.lookAtTrash() }
        lookAtTrash()
        // A browser says so when a download is done: the folder it's in hops, as in macOS's Dock.
        DistributedNotificationCenter.default().addObserver(forName: Notification.Name("com.apple.DownloadFileFinished"), object: nil, queue: .main) { [weak self] note in
            guard let path = note.object as? String else { return }
            MainActor.assumeIsolated { self?.downloaded(path) }
        }
    }

    private func poll() {
        tick += 1
        readBadges()
        // What's playing only while the dock shows it: with it off, the players aren't asked at all.
        if tick % 2 == 1 && !askingPlayers && PetalApp.shared.config.bool("nowPlaying") { askNowPlaying() }
    }

    /// Apple events wait for a busy player, so they never run on the dock's thread.
    private func askNowPlaying() {
        askingPlayers = true
        NowPlaying.queue.async {
            let current = NowPlaying.current()
            let waiting = NowPlaying.waiting()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.askingPlayers = false
                    if waiting != self.playersWaiting { self.playersWaiting = waiting }
                    if current != self.nowPlaying {
                        let newTrack = current?.title != self.nowPlaying?.title || current?.player != self.nowPlaying?.player
                            || current?.artist != self.nowPlaying?.artist || current?.artwork != self.nowPlaying?.artwork
                        self.nowPlaying = current
                        if newTrack { self.loadArtwork(current) }
                    }
                }
            }
        }
    }

    /// The music controls: "previous track", "playpause" or "next track", sent to the player off the main thread.
    /// Play and pause show at once; the player is asked again right after the command (the same queue, so in order),
    /// so a new song shows without waiting for the next look.
    func control(_ command: String) {
        guard let playing = nowPlaying else { return }
        NowPlaying.send(command, to: playing.player)
        if command == "playpause" {
            nowPlaying = NowPlaying(player: playing.player, title: playing.title, artist: playing.artist, playing: !playing.playing,
                                    artwork: playing.artwork)
        }
        askNowPlaying()
    }

    /// Spotify gives a link to the cover; Music gives the picture itself.
    private func loadArtwork(_ playing: NowPlaying?) {
        guard let playing else { artwork = nil; return }
        // A cover is taken only while the song it was fetched for is still the one showing: one that comes back after
        // the next song started is dropped.
        let same = { [weak self] in self?.nowPlaying.map { NowPlaying.sameSong($0, playing) } ?? false }
        if let url = playing.artwork {
            Task {
                let data = try? await URLSession.shared.data(from: url).0
                if same() { artwork = data.flatMap(NSImage.init(data:)) }
            }
        } else if playing.player == "com.apple.Music" {
            NowPlaying.queue.async {
                var error: NSDictionary?
                let data = NSAppleScript(source: "if application \"Music\" is running then tell application \"Music\" to get raw data of artwork 1 of current track")?
                    .executeAndReturnError(&error).data
                DispatchQueue.main.async { MainActor.assumeIsolated { if same() { self.artwork = data.flatMap(NSImage.init(data:)) } } }
            }
        } else {
            artwork = nil
        }
    }

    // MARK: Folders and the Trash

    /// What's in a folder of the dock's changed: its pile is drawn again, and an open stack follows it.
    private func folderChanged(_ folder: String) {
        LiveIcons.shared.look(folder)
        if let open = PetalApp.shared.popups.stack, open.folder == folder { open.load { PetalApp.shared.popups.refit() } }
    }

    private func downloaded(_ path: String) {
        let place = URL(fileURLWithPath: path).deletingLastPathComponent().standardizedFileURL.path
        guard let folder = watched.first(where: { Stacks.url($0).standardizedFileURL.path == place }) else { return }
        bounces["stack:" + folder, default: 0] += 1
    }

    /// Whether there's anything in the Trash.
    func lookAtTrash() {
        let empty = !((SystemDock.read("trash-full") as? NSNumber)?.boolValue ?? false)
        if empty != trashEmpty { trashEmpty = empty }
    }

    // MARK: Asking for the person, and what macOS's Dock says

    func attention(_ id: String, _ wanted: Bool) {
        if wanted { asking.insert(id) } else if asking.contains(id) { asking.remove(id) }
    }

    /// The person looked: it's in front now, or gone.
    func attended(_ id: String) { if asking.contains(id) { asking.remove(id) } }

    func dockSaid(progress: [String: Double], limited: Set<String>, badges: [String: String]) {
        if badges != closedBadges { closedBadges = badges }
        if progress != installing { installing = progress }
        if limited != self.limited { self.limited = limited }
    }

    /// "Show what's playing…" in a player's preview: macOS asks the person once for that player, then it's looked at
    /// again. A player that isn't running any more is asked nothing.
    func askPlayer(_ id: String) {
        guard playersWaiting.contains(id) else { return }
        PetalApp.shared.browsers.ask(id) { [weak self] _ in
            guard let self else { return }
            self.playersWaiting.remove(id)
            if !self.askingPlayers { self.askNowPlaying() }
        }
    }

    /// What `Petal --snapshot` and the checks draw the dock with.
    func preview(trashEmpty: Bool, nowPlaying: NowPlaying? = nil, playersWaiting: Set<String> = [], badges: [String: String] = [:],
                 asking: Set<String> = [], installing: [String: Double] = [:], progress: [String: Double] = [:]) {
        self.trashEmpty = trashEmpty
        self.nowPlaying = nowPlaying
        self.playersWaiting = playersWaiting
        self.openBadges = badges
        self.asking = asking
        self.installing = installing
        self.progress = progress
    }

    /// Hops an icon once (IPC testBounce).
    func bounce(_ id: String) { bounces[id, default: 0] += 1 }

    // MARK: Badges

    /// Each app keeps its badge with Launch Services, where macOS's Dock reads it too (AppSignals.badge). Nothing says when
    /// one changes, so the running apps' are read once a second, off the main thread: well under a millisecond for all of
    /// them.
    private func readBadges() {
        guard !readingBadges, PetalApp.shared.config.bool("badges") else { return }
        readingBadges = true
        let apps = PetalApp.shared.docks.runningPids
        Self.badgeQueue.async {
            var found: [String: String] = [:]
            for (id, pid) in apps { if let label = AppSignals.badge(pid) { found[id] = label } }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.readingBadges = false
                    if found != self.openBadges { self.openBadges = found }
                }
            }
        }
    }
    @ObservationIgnored private var readingBadges = false
    nonisolated private static let badgeQueue = DispatchQueue(label: "petal.badges", qos: .utility)

    // MARK: Download progress

    /// Browsers and Finder publish a file's progress while it downloads or copies; anything landing in a folder of the
    /// dock's shows as a bar on it.
    private func watchDownloads(in folders: [String]) {
        for subscriber in subscribers { Progress.removeSubscriber(subscriber) }
        subscribers = []
        for folder in folders {
            let url = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath)
            // Foundation may call these on any thread.
            let subscriber = Progress.addSubscriber(forFileURL: url) { [weak self] progress in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.track(progress, in: folder) } }
                return { [weak self] in
                    DispatchQueue.main.async { MainActor.assumeIsolated { self?.untrack(progress) } }
                }
            }
            subscribers.append(subscriber)
        }
    }

    private func track(_ item: Progress, in folder: String) {
        let key = ObjectIdentifier(item)
        active[key] = (folder, item)
        observations[key] = item.observe(\.fractionCompleted) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.updateProgress() } }
        }
        updateProgress()
    }

    private func untrack(_ item: Progress) {
        let key = ObjectIdentifier(item)
        active[key] = nil
        observations[key] = nil
        updateProgress()
    }

    private func updateProgress() {
        var byFolder: [String: (done: Double, count: Double)] = [:]
        for (_, entry) in active where !entry.progress.isFinished {
            byFolder[entry.folder, default: (0, 0)].done += max(0, entry.progress.fractionCompleted)
            byFolder[entry.folder, default: (0, 0)].count += 1
        }
        let rounded = byFolder.mapValues { (($0.done / max(1, $0.count)) * 50).rounded() / 50 }
        if rounded != progress { progress = rounded }
    }
}

/// The track playing in Music or Spotify. macOS keeps its system-wide now playing to Apple's own apps, so Petal
/// asks the two players directly; macOS asks the person once before Petal may (Automation). Never by surprise: only
/// a player that already said yes is asked anything, and one that hasn't been asked yet gets a line in its preview
/// ("Show what's playing…", `Signals.askPlayer`), or its row in settings.
struct NowPlaying: Equatable {
    let player: String   // bundle id
    let title: String
    let artist: String
    let playing: Bool
    let artwork: URL?

    static let players = ["com.spotify.client", "com.apple.Music"]
    static let queue = DispatchQueue(label: "petal.nowplaying")

    /// The song the dock shows: every allowed player that has one is asked, and one playing shows before one paused
    /// (a paused Spotify never hides Music playing), so the controls go to the player that's playing.
    nonisolated static func current() -> NowPlaying? {
        let songs = players.compactMap(song)
        return SignalRules.shownPlayer(playing: songs.map(\.playing)).map { songs[$0] }
    }

    /// The same song, from the same player (its cover belongs to it).
    static func sameSong(_ a: NowPlaying, _ b: NowPlaying) -> Bool {
        a.player == b.player && a.title == b.title && a.artist == b.artist && a.artwork == b.artwork
    }

    /// What one player has: nil when it isn't running, isn't allowed, or has nothing playing or paused.
    nonisolated private static func song(_ id: String) -> NowPlaying? {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: id).first != nil, Browsers.access(id) == .allowed else { return nil }
        let app = id == "com.spotify.client" ? "Spotify" : "Music"
        let artwork = id == "com.spotify.client" ? "artwork url of current track" : "\"\""
        let script = """
        if application "\(app)" is not running then return ""
        tell application "\(app)"
          if player state is stopped then return ""
          set sep to ASCII character 31
          return (name of current track) & sep & (artist of current track) & sep & (player state as text) & sep & \(artwork)
        end tell
        """
        var error: NSDictionary?
        guard let text = NSAppleScript(source: script)?.executeAndReturnError(&error).stringValue, !text.isEmpty else { return nil }
        let parts = text.components(separatedBy: "\u{1F}")
        guard parts.count >= 3 else { return nil }
        return NowPlaying(player: id, title: parts[0], artist: parts[1], playing: parts[2] == "playing",
                          artwork: parts.count > 3 ? URL(string: parts[3]) : nil)
    }

    /// The players running now that haven't been asked yet, each looked at here without prompting (`current` asks only
    /// the players that said yes).
    nonisolated static func waiting() -> Set<String> {
        Set(players.filter { Browsers.access($0) == .notAsked })
    }

    /// "playpause", "next track", "previous track".
    static func send(_ command: String, to player: String) {
        let app = player == "com.spotify.client" ? "Spotify" : "Music"
        queue.async {
            var error: NSDictionary?
            NSAppleScript(source: "if application \"\(app)\" is running then tell application \"\(app)\" to \(command)")?
                .executeAndReturnError(&error)
        }
    }
}
