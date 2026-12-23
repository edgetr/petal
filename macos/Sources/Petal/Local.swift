import Foundation

// Petal's words in the Mac's language: the dock, its menus and questions, the menu bar's menu, the welcome, and the
// settings' Dock and Look pages, from `Resources/<language>.lproj/Dock.strings` (each English text is its own key; what
// isn't there stays English). The rest of Petal is in English whole, so these words have a table of their own: a plain
// `Text("Cancel")` elsewhere never turns up in another language among English ones. What macOS's Dock says too comes in
// macOS's own words (`DockWords`). `macos/checks/words.py` keeps the languages' lists whole.

func local(_ text: String) -> String { Bundle.main.localizedString(forKey: text, value: text, table: "Dock") }
func local(_ format: String, _ values: any CVarArg...) -> String { String(format: local(format), arguments: values) }

extension StringProtocol {
    /// Whether `text` is in this one, in any case, the same in every language: in Turkish, `localizedCaseInsensitiveContains`
    /// takes "I" and "i" for two letters, and "insta" wouldn't find Instagram.
    func holds(_ text: some StringProtocol) -> Bool { range(of: text, options: .caseInsensitive) != nil }
}
