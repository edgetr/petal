import Foundation
import Observation

/// A Claude usage limit: what share of it is used (0–1) and when it resets.
struct UsageLimit: Equatable {
    let label: String
    let percent: Double
    let resetsAt: Date?
}

/// How much of the person's plan is used, every 5 minutes, for Settings. Codex keeps its limits in its own session logs. Claude's
/// come from Anthropic's usage endpoint, asked with the Claude Code login's access token for the 5-hour session and
/// the weekly limit. Claude Code keeps its login in the Keychain, read here with
/// macOS's own `security` tool. The token goes nowhere but that one request's Authorization header.
@MainActor @Observable
final class Usage {
    /// Kept per AI, so switching shows the right one straight away and a slow check can't land on the wrong one.
    private(set) var limitsBy: [Provider: [UsageLimit]] = [:] { didSet { save() } }
    private(set) var helpBy: [Provider: String] = [:]
    /// Anthropic's usage check answers a few times an hour at most: asked at most every 2 minutes, and not again
    /// until it says after it refuses (429).
    @ObservationIgnored private var claudeAsked: Date?
    @ObservationIgnored private var claudeWait: Date?

    init() { load(); loadSpend() }

    // MARK: Spent on an API key

    /// What Petal's own runs spent on an API key this calendar month, per AI: Claude Code's own figure for each
    /// answer, and Codex's tokens at approximate list prices (APIPricing). Kept in state.json beside the activity
    /// history ("aiSpend"), never in settings.
    private(set) var spentBy: [Provider: Double] = [:]
    @ObservationIgnored private var spentMonth = ""
    @ObservationIgnored private let spendQueue = DispatchQueue(label: "tech.edgetr.petal.spend", qos: .utility)

    private static func month(_ date: Date = Date()) -> String {
        let parts = Calendar.current.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    private func loadSpend() {
        let saved = PetalState.read()["aiSpend"] as? [String: Any] ?? [:]
        spentMonth = saved["month"] as? String ?? Self.month()
        for provider in Provider.allCases { spentBy[provider] = saved[provider.rawValue] as? Double }
        if spentMonth != Self.month() { spentMonth = Self.month(); spentBy = [:] }
    }

    func addSpend(_ dollars: Double, for provider: Provider) {
        guard dollars > 0, dollars.isFinite else { return }
        if spentMonth != Self.month() { spentMonth = Self.month(); spentBy = [:] }
        spentBy[provider, default: 0] += dollars
        var record: [String: Any] = ["month": spentMonth]
        for (key, value) in spentBy { record[key.rawValue] = value }
        spendQueue.async { PetalState.set("aiSpend", record) }
    }

    /// "$1.20 this month" for an AI on an API key; nil on a subscription.
    func spentText(_ provider: Provider) -> String? {
        guard PetalApp.shared.usesAPIKey(provider) else { return nil }
        let spent = spentMonth == Self.month() ? spentBy[provider] ?? 0 : 0
        return UsageText.spend(spent)
    }

    /// The chat's AI's.
    var spentText: String? { PetalApp.shared.chatProvider.flatMap(spentText) }

    /// The last limits seen, kept through a restart (the check may not answer again for minutes).
    private static let store = "usageLimits"

    private func save() {
        guard !Headless.on else { return }
        let plain = limitsBy.mapValues { $0.map { ["label": $0.label, "percent": $0.percent, "resets": $0.resetsAt?.timeIntervalSince1970 ?? 0] } }
        UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: plain.map { ($0.key.rawValue, $0.value) }), forKey: Self.store)
    }

    private func load() {
        let saved = UserDefaults.standard.dictionary(forKey: Self.store) as? [String: [[String: Any]]] ?? [:]
        for (key, list) in saved {
            guard let provider = Provider(rawValue: key) else { continue }
            limitsBy[provider] = list.compactMap { item in
                guard let label = item["label"] as? String, let percent = item["percent"] as? Double else { return nil }
                let resets = (item["resets"] as? Double).flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
                // A window that has reset since is unused again.
                if let resets, resets < Date() { return UsageLimit(label: label, percent: 0, resetsAt: nil) }
                return UsageLimit(label: label, percent: percent, resetsAt: resets)
            }
        }
    }

    /// On an API key there are no plan limits (the ring stays empty); what's spent shows instead.
    var limits: [UsageLimit] {
        guard let provider = PetalApp.shared.chatProvider, !PetalApp.shared.usesAPIKey(provider) else { return [] }
        return limitsBy[provider] ?? []
    }
    var help: String { PetalApp.shared.chatProvider.flatMap { helpBy[$0] } ?? "" }
    @ObservationIgnored private var timer: Timer?

    /// Keep the last readings in Settings on a failed check, but don't warn in chat from stale numbers.
    var worst: UsageLimit? {
        guard help.isEmpty else { return nil }
        let now = Date()
        return limits.filter { ($0.resetsAt ?? .distantFuture) > now }.max { $0.percent < $1.percent }
    }

    func start(enabled: @escaping () -> Bool) {
        timer?.invalidate()
        let poll = { [weak self] in
            guard enabled() else { self?.limitsBy = [:]; return }
            Task { await self?.refreshAll() }
        }
        poll()
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in MainActor.assumeIsolated { poll() } }
    }

    /// The chat's AI.
    func refresh() async {
        if let provider = PetalApp.shared.chatProvider { await refresh(provider) }
    }

    /// Every chosen AI, the chat's first.
    func refreshAll() async {
        let app = PetalApp.shared
        for provider in [app.chatProvider].compactMap({ $0 }) + app.providers.filter({ $0 != app.chatProvider }) {
            await refresh(provider)
        }
    }

    func refresh(_ provider: Provider) async {
        // A headless run (a bench, a snapshot, a check) reads no Keychain and asks no usage endpoint.
        guard !Headless.on else { return }
        guard !PetalApp.shared.usesAPIKey(provider) else { return }
        switch provider {
        case .claude: await refreshClaude()
        case .codex: await refreshCodex()
        }
    }

    /// The newest Codex session log's last rate limits: a primary and maybe a secondary window. Read off the main
    /// thread: a log can be long.
    private func refreshCodex() async {
        let found = await Task.detached { Self.codexLimits() }.value
        limitsBy[.codex] = found ?? []
        helpBy[.codex] = found == nil ? "Ask Petal AI something to see your usage." : ""
    }

    /// The newest rate limits with numbers in them, from the newest session logs back. Many sessions carry none
    /// (one opened and left, a quick `codex exec`), and some log the limits empty: those are passed over.
    nonisolated private static func codexLimits() -> [UsageLimit]? {
        let root = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".codex/sessions")
        let files = (FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.contentModificationDateKey])?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "jsonl" }) ?? []
        let date = { (url: URL) in (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        for file in files.sorted(by: { date($0) > date($1) }).prefix(40) {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n").reversed() where line.contains("\"rate_limits\"") {
                guard let event = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      let limits = find("rate_limits", in: event) as? [String: Any] else { continue }
                var found: [UsageLimit] = []
                for key in ["primary", "secondary"] {
                    guard let window = limits[key] as? [String: Any], let used = number(window["used_percent"]) else { continue }
                    let minutes = number(window["window_minutes"]) ?? 0
                    let label = minutes >= 10_000 ? "Weekly (7-day)" : minutes >= 300 ? "Session (5-hour)" : "Limit"
                    let resets = number(window["resets_at"]).map { Date(timeIntervalSince1970: $0) }
                    // A window that has reset since is unused again.
                    let percent = resets.map { $0 < Date() } == true ? 0 : min(1, max(0, used / 100))
                    found.append(UsageLimit(label: label, percent: percent, resetsAt: resets.flatMap { $0 < Date() ? nil : $0 }))
                }
                if !found.isEmpty { return found }
            }
        }
        return nil
    }

    nonisolated private static func find(_ key: String, in object: Any) -> Any? {
        if let dictionary = object as? [String: Any] {
            if let value = dictionary[key] { return value }
            for value in dictionary.values { if let found = find(key, in: value) { return found } }
        } else if let array = object as? [Any] {
            for value in array { if let found = find(key, in: value) { return found } }
        }
        return nil
    }

    private func refreshClaude() async {
        let now = Date()
        if let claudeWait, now < claudeWait { return }
        if let claudeAsked, now.timeIntervalSince(claudeAsked) < 120, limitsBy[.claude]?.isEmpty == false { return }
        claudeAsked = now
        guard let token = await Self.accessToken() else {
            helpBy[.claude] = "Sign in to Claude above to see your usage."
            return
        }
        var request = URLRequest(url: URL(string: "https://api.anthropic.com/api/oauth/usage")!, timeoutInterval: 10)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let status = (response as? HTTPURLResponse)?.statusCode else {
            helpBy[.claude] = "Couldn't reach Anthropic. Trying again shortly."
            return
        }
        if status == 429 {
            // Asked too often: wait as long as it says (5 minutes if it doesn't), and keep showing the last numbers.
            let after = ((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Retry-After")).flatMap(Double.init) ?? 300
            claudeWait = Date().addingTimeInterval(max(60, after))
            helpBy[.claude] = "Anthropic’s usage check is busy. Petal will try again later."
            return
        }
        guard status == 200, let payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            helpBy[.claude] = status == 401 || status == 403 ? "Sign in to Claude again in Settings › Petal AI." : "Couldn’t read your usage. Trying again shortly."
            return
        }
        var found: [UsageLimit] = []
        for (key, label) in [("five_hour", "Session (5-hour)"), ("seven_day", "Weekly (7-day)")] {
            guard let bucket = payload[key] as? [String: Any], let used = Self.number(bucket["utilization"]) else { continue }
            // The endpoint answers percentages: 0.6 is 0.6%, as Claude Code's own /usage shows it.
            found.append(UsageLimit(label: label, percent: min(1, max(0, used / 100)), resetsAt: Self.date(bucket["resets_at"])))
        }
        limitsBy[.claude] = found
        helpBy[.claude] = found.isEmpty ? "Your plan shows no limits right now." : ""
    }

    private static func accessToken() async -> String? {
        let output = await Task.detached { () -> Data? in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
            process.arguments = ["find-generic-password", "-s", "Claude Code-credentials", "-w"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? data : nil
        }.value
        guard let output,
              let login = (try? JSONSerialization.jsonObject(with: output) as? [String: Any])?["claudeAiOauth"] as? [String: Any],
              let token = login["accessToken"] as? String, !token.isEmpty else { return nil }
        return token
    }

    nonisolated private static func number(_ value: Any?) -> Double? {
        if let n = value as? Double { return n }
        if let n = value as? Int { return Double(n) }
        if let s = value as? String { return Double(s.replacingOccurrences(of: "%", with: "")) }
        return nil
    }

    private static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }
}
