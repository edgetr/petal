import AppKit
import SwiftUI

/// The @ in a note's editor: what each @ and understood word bound to, drawn as a small chip after it (@Friday 9:00),
/// mentions tinted in the notebook's color, and the @ menu (Petal, then notes and notebooks by name) under the cursor.
/// Only drawing and the menu: the note's text is never changed by any of it (chips sit in room kept with kerning,
/// mentions are tinted with the layout manager's temporary attributes), so the Markdown round trip stays exact.
@MainActor
final class MentionState {
    var menu: MentionMenuPanel?
    var choices: [MentionChoice] = []
    var selected = 0
    /// Where the @ being typed is.
    var start: Int?
    /// Each chip: the character after which it's drawn, and its words.
    var chips: [(at: Int, text: String)] = []
    /// The room each chip's words take.
    var rooms: [String: CGFloat] = [:]
}

/// One decoration on a stretch of a note's text (a tint, an underline, a chip's room), so what's there can be compared
/// with what should be.
struct MentionMark: Equatable {
    let range: NSRange
    let value: NSObject

    /// What's in the text now, in order: `read` gives the value at a place and how far it reaches.
    static func read(in whole: NSRange, _ read: (Int, NSRangePointer) -> Any?) -> [MentionMark] {
        var found: [MentionMark] = []
        var at = whole.location
        while at < NSMaxRange(whole) {
            var range = NSRange(location: at, length: 1)
            if let value = read(at, &range) as? NSObject { found.append(MentionMark(range: range, value: value)) }
            at = max(at + 1, NSMaxRange(range))
        }
        return found
    }

    /// The marks to take off, then the ones to put on; one already there as it should be is in neither.
    static func change(from old: [MentionMark], to new: [MentionMark]) -> (gone: [MentionMark], new: [MentionMark]) {
        let wanted = Dictionary(new.map { ($0.range, $0.value) }, uniquingKeysWith: { $1 })
        let there = Dictionary(old.map { ($0.range, $0.value) }, uniquingKeysWith: { $1 })
        return (old.filter { wanted[$0.range] != $0.value }, new.filter { there[$0.range] != $0.value })
    }
}

/// A chip's mark in the text (with the kerning that keeps room for it): a decoration, never written to the note.
let mentionChipKey = NSAttributedString.Key("petal.mentionChip")

extension NoteTextView {
    static let chipFont = NSFont.systemFont(ofSize: TextSize.caption, weight: .medium)

    private func color(_ amount: Double, _ other: NoteInk.RGB) -> NSColor {
        let c = NoteInk.mix(tint, amount, other)
        return NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
    }

    /// Mentions and understood words found again: tinted, and room kept for their chips. Runs at every key, so only
    /// what's different is changed: text whose kerning or tint changes is laid out and drawn again, and nearly
    /// every key leaves every mention as it was.
    func decorateMentions() {
        guard let storage = textStorage, let layoutManager else { return }
        let text = storage.string as NSString
        let whole = NSRange(location: 0, length: text.length)
        var backs: [MentionMark] = [], inks: [MentionMark] = [], lines: [MentionMark] = [], rooms: [MentionMark] = []
        let mentioned = text.length < 40_000 && (text.contains("@") || text.range(of: "when", options: .caseInsensitive).location != NSNotFound)
        if mentioned {
            let names = mentionNames()
            let now = Date()
            let back = color(0.18, NoteInk.RGB(r: 1, g: 1, b: 1)), ink = color(0.70, NoteInk.RGB(r: 0, g: 0, b: 0))
            var location = 0
            for line in (storage.string).components(separatedBy: "\n") {
                let length = (line as NSString).length
                defer { location += length + 1 }
                guard line.contains("@"), !literalTask(at: location) else { continue }
                for binding in NoteHelp.bindings(line, notes: names.notes, notebooks: names.notebooks, now: now, place: names.place) {
                    let range = NSRange(location: location + binding.range.location, length: binding.range.length)
                    guard NSMaxRange(range) <= text.length else { continue }
                    if binding.at {
                        backs.append(MentionMark(range: range, value: back))
                        inks.append(MentionMark(range: range, value: ink))
                    } else {
                        lines.append(MentionMark(range: range, value: (NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue) as NSNumber))
                    }
                    guard !binding.chip.isEmpty else { continue }
                    rooms.append(MentionMark(range: NSRange(location: NSMaxRange(range) - 1, length: 1), value: binding.chip as NSString))
                }
            }
        }
        for (key, wanted) in [(NSAttributedString.Key.backgroundColor, backs), (.foregroundColor, inks), (.underlineStyle, lines)] {
            let change = MentionMark.change(from: MentionMark.read(in: whole) { layoutManager.temporaryAttribute(key, atCharacterIndex: $0, longestEffectiveRange: $1, in: whole) }, to: wanted)
            for mark in change.gone { layoutManager.removeTemporaryAttribute(key, forCharacterRange: mark.range) }
            for mark in change.new { layoutManager.addTemporaryAttribute(key, value: mark.value, forCharacterRange: mark.range) }
        }
        // The room for the chips: kerning in the text itself, so a change here lays its line out again. A line made a
        // heading brings its own kerning, so the room is compared too, not only the chip.
        var change = MentionMark.change(from: MentionMark.read(in: whole) { storage.attribute(mentionChipKey, at: $0, longestEffectiveRange: $1, in: whole) }, to: rooms)
        for mark in rooms where !change.new.contains(mark) && storage.attribute(.kern, at: mark.range.location, effectiveRange: nil) as? CGFloat != room(mark) {
            change.new.append(mark)
        }
        if !change.gone.isEmpty || !change.new.isEmpty {
            storage.beginEditing()
            for mark in change.gone {
                storage.removeAttribute(mentionChipKey, range: mark.range)
                storage.removeAttribute(.kern, range: mark.range)
            }
            for mark in change.new { storage.addAttributes([.kern: room(mark), mentionChipKey: mark.value], range: mark.range) }
            storage.endEditing()
        }
        mentions.chips = rooms.map { ($0.range.location, $0.value as? String ?? "") }
        if mentioned { needsDisplay = true }
    }

    /// How much room a chip needs after its word (each chip's words measured once).
    private func room(_ mark: MentionMark) -> CGFloat {
        let chip = mark.value as? String ?? ""
        if let known = mentions.rooms[chip] { return known }
        let width = ceil((chip as NSString).size(withAttributes: [.font: Self.chipFont]).width) + 6
        mentions.rooms[chip] = width
        return width
    }

    /// The chips, each in the room kept after its word: a little raised, in the notebook's ink.
    func drawMentionChips() {
        guard !mentions.chips.isEmpty, let layoutManager, let storage = textStorage else { return }
        let ink = color(0.70, NoteInk.RGB(r: 0, g: 0, b: 0)).withAlphaComponent(0.65)
        for chip in mentions.chips where chip.at < storage.length {
            let glyph = layoutManager.glyphIndexForCharacter(at: chip.at)
            guard glyph < layoutManager.numberOfGlyphs else { continue }
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let x = fragment.minX + layoutManager.location(forGlyphAt: glyph).x
            var plain = storage.attributes(at: chip.at, effectiveRange: nil)
            plain[.kern] = nil
            let own = (storage.attributedSubstring(from: NSRange(location: chip.at, length: 1)).string as NSString).size(withAttributes: plain).width
            let size = (chip.text as NSString).size(withAttributes: [.font: Self.chipFont])
            let origin = NSPoint(x: textContainerOrigin.x + x + own + 3, y: textContainerOrigin.y + fragment.minY + (fragment.height - size.height) / 2 - 2)
            (chip.text as NSString).draw(at: origin, withAttributes: [.font: Self.chipFont, .foregroundColor: ink])
        }
    }

    /// The line the cursor ends, when Return there asks a helper: the cursor at its very end, nothing selected.
    func helperLine() -> (words: String, line: NoteLine)? {
        let text = string as NSString
        let selection = selectedRange()
        guard selection.length == 0 else { return nil }
        let line = text.lineRange(for: NSRange(location: min(selection.location, text.length), length: 0))
        var end = NSMaxRange(line)
        if end > line.location, end <= text.length, text.character(at: end - 1) == 10 { end -= 1 }
        guard selection.location == end, !literalTask(at: line.location) else { return nil }
        // The request is the line from its @Petal on (what's before it, a task's checkbox or words, stays writing).
        let content = text.substring(with: NSRange(location: line.location, length: end - line.location))
        let request = NoteHelp.request(in: content)
        let words = NoteHelp.visible((content as NSString).substring(from: request.start)
            .replacingOccurrences(of: "\u{FFFC}", with: "")).trimmingCharacters(in: .whitespaces)
        // Only the line as the person wrote or edited it (its mark still runnable): an untouched line makes a new line.
        guard NoteHelp.calls(words), let runnable = runnableLine(NSRange(location: line.location, length: end - line.location)) else { return nil }
        return (words, runnable)
    }

    // MARK: The @ menu

    /// The @ being typed (right before the cursor, on this line): its menu shows, narrowed by what follows it.
    func updateMentionMenu() {
        let text = string as NSString
        let selection = selectedRange()
        guard selection.length == 0, window != nil, isEditable else { return closeMentionMenu() }
        var index = selection.location - 1
        while index >= 0, selection.location - index <= 40 {
            let character = text.character(at: index)
            if character == 64 { break }   // @
            if character == 10 { return closeMentionMenu() }
            index -= 1
        }
        guard index >= 0, text.character(at: index) == 64, !literalTask(at: index) else { return closeMentionMenu() }
        if index > 0, let before = Unicode.Scalar(text.character(at: index - 1)), CharacterSet.alphanumerics.contains(before) { return closeMentionMenu() }
        let typed = text.substring(with: NSRange(location: index + 1, length: selection.location - index - 1))
        guard !typed.contains("]"), !typed.contains("  "), typed.split(separator: " ").count <= 3 else { return closeMentionMenu() }
        let names = mentionNames()
        let fresh = typed.isEmpty && (index == 0 || text.character(at: index - 1) == 10) &&
            (selection.location == text.length || text.character(at: selection.location) == 10)
        let choices = MentionChoice.choices(typed.hasPrefix("[") ? String(typed.dropFirst()) : typed,
                                            notes: names.notes, notebooks: names.notebooks, starters: fresh)
        guard !choices.isEmpty else { return closeMentionMenu() }
        if mentions.start != index || mentions.choices != choices { mentions.selected = 0 }
        mentions.start = index
        mentions.choices = choices
        showMentionMenu()
    }

    private func showMentionMenu() {
        guard let start = mentions.start, let window else { return }
        let rect = firstRect(forCharacterRange: NSRange(location: start, length: 1), actualRange: nil)
        guard rect.width.isFinite, window.isVisible else { return }
        let menu = mentions.menu ?? MentionMenuPanel()
        mentions.menu = menu
        menu.show(MentionMenuView(choices: mentions.choices, selected: mentions.selected, accent: style.accent) { [weak self] index in
            guard let self else { return }
            MainActor.assumeIsolated {
                self.mentions.selected = index
                _ = self.pickMention()
            }
        }, under: rect)
        if menu.parent == nil { window.addChildWindow(menu, ordered: .above) }
    }

    func closeMentionMenu() {
        mentions.start = nil
        mentions.choices = []
        guard let menu = mentions.menu else { return }
        menu.parent?.removeChildWindow(menu)
        menu.orderOut(nil)
    }

    /// Return or Tab (or a click) on the menu: the @ and what's typed after it become the choice's mention.
    @discardableResult
    func pickMention() -> Bool {
        guard mentions.menu?.isVisible == true, let start = mentions.start, mentions.choices.indices.contains(mentions.selected) else { return false }
        let choice = mentions.choices[mentions.selected]
        let end = selectedRange().location
        closeMentionMenu()
        guard end >= start else { return true }
        insertText(choice.insertion, replacementRange: NSRange(location: start, length: end - start))
        if choice.kind == .petal { petalPicked() }
        return true
    }

    func mentionCommand(_ selector: Selector) -> Bool {
        guard mentions.menu?.isVisible == true, !mentions.choices.isEmpty else { return false }
        switch selector {
        case #selector(NSResponder.moveDown(_:)): mentions.selected = (mentions.selected + 1) % mentions.choices.count
        case #selector(NSResponder.moveUp(_:)): mentions.selected = (mentions.selected + mentions.choices.count - 1) % mentions.choices.count
        case #selector(NSResponder.insertTab(_:)): return pickMention()
        case #selector(NSResponder.cancelOperation(_:)): closeMentionMenu(); return true
        default: return false
        }
        showMentionMenu()
        return true
    }
}

// MARK: - The @ menu

/// What the @ menu offers: Petal first, then notes and notebooks whose names start with (or hold) what's typed.
struct MentionChoice: Equatable, Identifiable {
    enum Kind { case petal, note, notebook, reminder, summary }
    let kind: Kind
    let name: String
    var id: String { "\(kind)" + name }

    static let reminder = MentionChoice(kind: .reminder, name: "Bring this back…")
    static let summary = MentionChoice(kind: .summary, name: "Summarize this note")

    var isReference: Bool { kind == .note || kind == .notebook }

    var insertion: String {
        switch kind {
        case .reminder: NoteHelp.mention(NoteHelp.petal) + " bring this back "
        case .summary: NoteHelp.mention(NoteHelp.petal) + " summarize this note"
        default: NoteHelp.mention(name) + " "
        }
    }

    static func choices(_ typed: String, notes: [String], notebooks: [String], starters: Bool = false) -> [MentionChoice] {
        let query = typed.lowercased()
        let fits = { (name: String) in query.isEmpty || name.lowercased().hasPrefix(query) || name.lowercased().contains(" " + query) || name.lowercased().contains(query) }
        var out: [MentionChoice] = []
        if fits(NoteHelp.petal) { out.append(MentionChoice(kind: .petal, name: NoteHelp.petal)) }
        // Only a bare @ on a line of its own. A reference inside a request keeps all its usual choices.
        if starters && typed.isEmpty { out += [summary, reminder] }
        out += notes.filter(fits).prefix(6).map { MentionChoice(kind: .note, name: $0) }
        out += notebooks.filter(fits).prefix(3).map { MentionChoice(kind: .notebook, name: $0) }
        return out
    }
}

/// The @ menu, as the sketch draws it: a small light panel, Petal, a line, then notes and notebooks.
struct MentionMenuView: View {
    let choices: [MentionChoice]
    let selected: Int
    let accent: NSColor
    let pick: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(choices.enumerated()), id: \.element.id) { index, choice in
                if index > 0, choice.isReference, !choices[index - 1].isReference {
                    Rectangle().fill(.black.opacity(0.1)).frame(height: 0.5).padding(.vertical, 4).padding(.horizontal, 8)
                }
                Button { pick(index) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: symbol(choice.kind)).frame(width: 14)
                        Text(choice.name).lineLimit(1)
                        Spacer(minLength: 6)
                        if choice.kind == .petal { Text("Ask, then press Return").opacity(0.85) }
                        if choice.kind == .reminder { Text("Add a time").opacity(0.7) }
                    }
                    .font(.system(size: TextSize.callout))
                    .foregroundStyle(index == selected ? Color.white : Color(white: 0.11))
                    .padding(.vertical, 5).padding(.horizontal, 8)
                    .background(index == selected ? Color(nsColor: accent) : .clear, in: .rect(cornerRadius: Radius.control))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(5)
        .frame(width: 250)
        .background(Color(.sRGB, red: 250 / 255, green: 250 / 255, blue: 252 / 255, opacity: 0.97), in: .rect(cornerRadius: Radius.tile))
        .overlay { RoundedRectangle(cornerRadius: Radius.tile).stroke(.black.opacity(0.2), lineWidth: 0.5) }
        .shadow(color: .black.opacity(0.22), radius: 16, y: 12)
        .environment(\.colorScheme, .light)
    }

    private func symbol(_ kind: MentionChoice.Kind) -> String {
        switch kind {
        case .petal: "bubble.left.fill"
        case .summary: "text.alignleft"
        case .reminder: "alarm"
        case .note: "note.text"
        case .notebook: "book.closed"
        }
    }
}

/// The @ menu's panel, under the cursor in a note: never takes the keyboard (the note keeps typing; arrows, Return,
/// Tab and Escape reach it through the editor).
final class MentionMenuPanel: NSPanel {
    private var host: NSHostingView<AnyView>?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 270, height: 100), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .popUpMenu
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        hidesOnDeactivate = false
        canHide = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    @MainActor func show(_ view: MentionMenuView, under rect: NSRect) {
        let content = AnyView(view.padding(EdgeInsets(top: 4, leading: 10, bottom: 24, trailing: 10)))
        if let host { host.rootView = content } else {
            let made = NSHostingView(rootView: content)
            host = made
            contentView = made
        }
        let size = host?.fittingSize ?? NSSize(width: 270, height: 100)
        let screen = Screens.all.first { $0.frame.intersects(rect) }?.visibleFrame ?? Screens.main?.visibleFrame ?? rect
        var origin = NSPoint(x: rect.minX - 10, y: rect.minY - size.height)
        if origin.y < screen.minY { origin.y = rect.maxY }
        origin.x = min(max(origin.x, screen.minX), screen.maxX - size.width)
        setFrame(NSRect(origin: origin, size: size), display: true)
        orderFront(nil)
    }
}
