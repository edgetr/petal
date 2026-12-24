import AppKit
import Carbon.HIToolbox
import Observation

/// Petal's keyboard shortcuts, global while `shortcuts` is on: Control-Option-Space opens the AI panel (with an AI),
/// Control-Option-N a new Petal Note on what's in front. A combination macOS or another app already uses
/// is left alone.
@MainActor @Observable
final class Hotkeys {
    struct Key: Identifiable {
        let id: UInt32
        let code: Int
        let label: String
    }

    /// The combinations Petal wanted but someone else has.
    private(set) var taken: Set<UInt32> = []
    @ObservationIgnored private var refs: [EventHotKeyRef] = []
    @ObservationIgnored private var registered: [UInt32] = []
    @ObservationIgnored private var handler: EventHandlerRef?

    static let modifiers = UInt32(controlKey | optionKey)
    static let ask: UInt32 = 100
    static let note: UInt32 = 102

    var app: PetalApp { PetalApp.shared }

    /// The keys Petal uses with these settings.
    var keys: [Key] {
        guard app.config.bool("shortcuts") else { return [] }
        return (app.providers.isEmpty ? [] : [Key(id: Self.ask, code: kVK_Space, label: "⌃⌥Space")])
            + [Key(id: Self.note, code: kVK_ANSI_N, label: "⌃⌥N")]
    }

    /// Registers what the settings ask for, and nothing else. Called at start and when settings change.
    func refresh() {
        let wanted = keys
        guard wanted.map(\.id) != registered else { return }
        for ref in refs { UnregisterEventHotKey(ref) }
        refs = []
        registered = wanted.map(\.id)
        var taken: Set<UInt32> = []
        guard !wanted.isEmpty else { self.taken = []; return }
        installHandler()
        let system = Self.systemShortcuts()
        for key in wanted {
            if system.contains(Self.combo(key.code, Self.modifiers)) { taken.insert(key.id); continue }
            var ref: EventHotKeyRef?
            let status = RegisterEventHotKey(UInt32(key.code), Self.modifiers, EventHotKeyID(signature: OSType(0x5045_544C), id: key.id),
                                             GetApplicationEventTarget(), OptionBits(kEventHotKeyExclusive), &ref)
            if status == noErr, let ref { refs.append(ref) } else { taken.insert(key.id) }
        }
        if taken != self.taken { self.taken = taken }
    }

    private func installHandler() {
        guard handler == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            let key = id.id
            DispatchQueue.main.async { MainActor.assumeIsolated { PetalApp.shared.hotkeys.fire(key) } }
            return noErr
        }, 1, &spec, nil, &handler)
    }

    private func fire(_ key: UInt32) {
        switch key {
        case Self.ask:
            app.claude.toggle()
        case Self.note:
            app.paper.newHere()
        default:
            break
        }
    }

    private static func combo(_ code: Int, _ modifiers: UInt32) -> Int { code << 16 | Int(modifiers & 0xFF00) }

    /// macOS's own shortcuts that are switched on (Mission Control, Spotlight, input sources, …).
    private static func systemShortcuts() -> Set<Int> {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let array = list?.takeRetainedValue() as? [[String: Any]] else { return [] }
        var found = Set<Int>()
        for entry in array where (entry[kHISymbolicHotKeyEnabled as String] as? Bool) ?? false {
            guard let code = (entry[kHISymbolicHotKeyCode as String] as? NSNumber)?.intValue,
                  let modifiers = (entry[kHISymbolicHotKeyModifiers as String] as? NSNumber)?.uint32Value else { continue }
            found.insert(combo(code, modifiers))
        }
        return found
    }
}
