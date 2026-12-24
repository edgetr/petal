import AppKit

/// What apps tell macOS about themselves, heard from Launch Services as macOS's Dock hears it, with no permission: an app
/// starting (whoever opened it), ready for use, asking for attention or done asking, and its badge. Launch Services'
/// functions for it are looked up by name; gone from a later macOS, nothing is heard and the dock goes by its windows.
final class AppSignals: @unchecked Sendable {
    static let shared = AppSignals()

    enum Event: Equatable, Sendable {
        case starting(path: String)
        case ready(path: String)
        /// It asks for the person (its icon bounces): once, for a second, or until they look.
        case attention(pid: pid_t, wanted: Bool)
        case gone(path: String)
    }

    /// Launch Services' numbers for what's heard.
    private enum Code {
        static let starting: UInt32 = 0x10b, launched: UInt32 = 0x100, ready: UInt32 = 0x120, attention: UInt32 = 0x233
        static let gone: UInt32 = 0x102
        static let all = [starting, launched, ready, attention, gone]
    }

    private typealias Heard = @convention(c) (UInt32, Double, UnsafeRawPointer?, UnsafeRawPointer?, UnsafeMutableRawPointer?, UInt32, UnsafeRawPointer?) -> Void
    private typealias Schedule = @convention(c) (Int32, Heard, UnsafeRawPointer?, UnsafeMutableRawPointer?, DispatchQueue) -> UnsafeMutableRawPointer?
    private typealias Modify = @convention(c) (UnsafeMutableRawPointer?, UInt32, UnsafePointer<UInt32>?, UInt32, UnsafePointer<UInt32>?, CFArray?, CFArray?) -> UnsafeMutableRawPointer?
    private typealias MakeASN = @convention(c) (CFAllocator?, pid_t) -> Unmanaged<CFTypeRef>?
    private typealias Ask = @convention(c) (Int32, CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?

    private static let everywhere = UnsafeMutableRawPointer(bitPattern: -2)
    private static func find<T>(_ name: String, as type: T.Type) -> T? { dlsym(everywhere, name).map { unsafeBitCast($0, to: type) } }
    private static let makeASN = find("_LSASNCreateWithPid", as: MakeASN.self)
    private static let ask = find("_LSCopyApplicationInformationItem", as: Ask.self)

    @MainActor private var started = false
    @MainActor var handler: ((Event) -> Void)?

    @MainActor func start(_ handler: @escaping (Event) -> Void) {
        self.handler = handler
        guard !started, let schedule = Self.find("_LSScheduleNotificationFunctionOnQueue_f", as: Schedule.self),
              let modify = Self.find("_LSModifyNotification", as: Modify.self) else { return }
        started = true
        // On the main queue: each carries a small dictionary, and there are a handful for an app's whole life.
        let id = schedule(-2, { code, _, data, _, _, _, _ in
            let info = data.map { Unmanaged<CFTypeRef>.fromOpaque($0).takeUnretainedValue() } as? [String: Any] ?? [:]
            MainActor.assumeIsolated { AppSignals.shared.heard(code, info) }
        }, nil, nil, .main)
        _ = modify(id, UInt32(Code.all.count), Code.all, 0, nil, nil, nil)
    }

    @MainActor private func heard(_ code: UInt32, _ info: [String: Any]) {
        if code == Code.attention {
            guard let asn = info["LSASN"], let pid = pid(of: "\(asn)") else { return }
            handler?(.attention(pid: pid, wanted: ((info["LSWantsAttention"] as? NSNumber)?.boolValue) ?? false))
            return
        }
        // Only apps with a place in the Dock: a menu bar app or a helper starts unseen.
        guard info["ApplicationType"] as? String == "Foreground", let raw = info["LSBundlePath"] as? String else { return }
        let path = URL(fileURLWithPath: raw).resolvingSymlinksInPath().path
        if let asn = info["LSASN"], let pid = (info["pid"] as? NSNumber)?.int32Value { pids["\(asn)"] = code == Code.gone ? nil : pid }
        switch code {
        case Code.starting, Code.launched: handler?(.starting(path: path))
        case Code.ready: handler?(.ready(path: path))
        case Code.gone: handler?(.gone(path: path))
        default: break
        }
    }

    /// Each app's serial number, as Launch Services writes it, and its process.
    @MainActor private var pids: [String: pid_t] = [:]

    @MainActor private func pid(of asn: String) -> pid_t? {
        if let known = pids[asn] { return known }
        guard let makeASN = Self.makeASN else { return nil }
        for app in NSWorkspace.shared.personsApplications where app.activationPolicy == .regular {
            if let its = makeASN(nil, app.processIdentifier)?.takeRetainedValue() { pids["\(its)"] = app.processIdentifier }
        }
        return pids[asn]
    }

    /// The badge an app has on its icon now ("3", "•"); nil for none. About 50 µs; any thread.
    static func badge(_ pid: pid_t) -> String? {
        guard let makeASN, let ask, let asn = makeASN(nil, pid)?.takeRetainedValue(),
              let status = ask(-2, asn, "StatusLabel" as CFString)?.takeRetainedValue() as? [String: Any],
              let label = status["label"] as? String, !label.isEmpty else { return nil }
        return label
    }
}
