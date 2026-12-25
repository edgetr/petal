import AppKit
import SwiftUI

// General's keyboard shortcuts.

/// A key combination, drawn as a key: clear glass of its own on the glass it sits on.
struct KeyCaps: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: TextSize.small, weight: .semibold, design: .rounded))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .glassEffect(.clear, in: .rect(cornerRadius: Radius.chip))
    }
}

/// A row of a legend: the keys in one column, then what they do, and whether another app already has them.
struct KeyRow: View {
    let keys: String
    let what: String
    var taken = false
    /// The keys' column, so every row's words start on one line.
    var column: CGFloat = 112

    var body: some View {
        HStack(spacing: 10) {
            KeyCaps(text: keys).frame(width: column, alignment: .leading)
            Text(what).font(.system(size: TextSize.body))
            Spacer(minLength: 8)
            if taken { Text("Another app uses these keys").font(.system(size: TextSize.small)).foregroundStyle(.secondary) }
        }
    }
}

extension SettingsList {
    /// Petal's own keyboard shortcuts: their switch, and while it's on, which keys do what.
    static let shortcuts = SettingsBlock("Shortcuts", [
        SettingsEntry(SettingToggle(key: "shortcuts", title: "Keyboard shortcuts"), words: "hotkeys keys"),
        SettingsEntry("shortcutKeys", "Shortcut keys", words: "keyboard open petal ai new note", when: { $0.config.bool("shortcuts") }) { _ in
            ShortcutKeys()
        },
    ])
}

/// Petal's shortcuts, each with what it does.
struct ShortcutKeys: View {
    @Environment(PetalApp.self) private var app

    var body: some View {
        ForEach(app.hotkeys.keys) { key in
            KeyRow(keys: key.label, what: what(key), taken: app.hotkeys.taken.contains(key.id))
        }
    }

    private func what(_ key: Hotkeys.Key) -> String {
        switch key.id {
        case Hotkeys.ask: "Open Petal AI"
        case Hotkeys.note: "A new note on what’s in front"
        default: ""
        }
    }
}
