import CoreGraphics
import Foundation

/// One control in a window, as Accessibility describes it (ComputerUse.swift reads them; this file only decides).
struct UINode: Equatable {
    var role: String
    var subrole = ""
    var title = ""
    var label = ""           // AXDescription
    var help = ""
    var placeholder = ""
    var identifier = ""      // AXIdentifier: the app's own name for it, never shown
    var value = ""           // never read for a password field
    var frame = CGRect.zero  // top-left origin, as Accessibility counts
    var enabled = true
    var focused = false
    var selected = false     // a row, cell or tab that says it's the one selected
    var pressable = false    // a group, image or text that says it can be pressed
    var web = false          // inside a web page
    var order = 0            // reading order (depth first)
    var parent = -1          // the order of what holds it (-1: the window)
    var sibling = 0          // its place among that parent's children
    var clip: CGRect?        // what's showing of the scroll areas it's in; nil when it's in none
}

/// The pure side of Petal AI using apps: which of a window's controls the AI is told about (actionable ones, the
/// visible first, about 150 at most), what each is called, and the keys and menu paths it hands Petal. Nothing
/// here touches Accessibility, so `macos/checks/run.sh` checks it.
enum UIMap {
    static let cap = 150
    /// How long a window's map is kept for `petal_act` (until the next `petal_ui`, or this).
    static let lifetime: TimeInterval = 300

    /// Roles that do something when used.
    static let actionableRoles: Set<String> = [
        "AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXComboBox", "AXTextField",
        "AXTextArea", "AXSearchField", "AXLink", "AXSlider", "AXIncrementor", "AXDisclosureTriangle", "AXRow",
        "AXMenuItem", "AXMenuBarItem", "AXColorWell", "AXDateField", "AXTimeField", "AXStepper", "AXTab",
        "AXSegmentedControl", "AXToolbarButton", "AXDockItem",
    ]
    /// Roles that count only when they say they can be pressed (a web page's clickable box, an image button).
    static let pressableRoles: Set<String> = ["AXGroup", "AXImage", "AXStaticText", "AXCell", "AXUnknown", "AXGenericElement"]
    /// Roles whose value is worth telling (what's typed, on or off, the choice shown).
    static let valueRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField", "AXCheckBox",
                                          "AXRadioButton", "AXSlider", "AXPopUpButton", "AXIncrementor", "AXDateField", "AXStepper"]

    /// Petal's own windows (its notes and their editors, its viewer, its settings) are never read or used through
    /// `petal_ui` and `petal_act`: they aren't an app to work in, and a note's words go only through the note tools.
    /// The refusal in words for a window of the process `pid` when it is Petal itself (`petal`), else nil.
    static func petalsOwn(_ pid: pid_t, petal: pid_t = getpid()) -> String? { pid == petal ? ownWords : nil }
    static let ownWords = "That's one of Petal's own windows: petal_ui and petal_act never read or use Petal itself. For a document in Petal's viewer, petal_view gives its words; a note's are petal_note_read's."

    static func isSecure(_ node: UINode) -> Bool { node.subrole == "AXSecureTextField" }

    static func isActionable(_ node: UINode) -> Bool {
        actionableRoles.contains(node.role) || (pressableRoles.contains(node.role) && node.pressable)
    }

    static func isText(_ node: UINode) -> Bool {
        ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(node.role)
    }

    /// On the screen: it has a size, and it overlaps the window and what's showing of its scroll areas.
    static func isVisible(_ node: UINode, window: CGRect) -> Bool {
        guard node.frame.width >= 1, node.frame.height >= 1 else { return false }
        if !window.isEmpty, !node.frame.intersects(window) { return false }
        if let clip = node.clip, !node.frame.intersects(clip) { return false }
        return true
    }

    /// What a person would call it: its title, else its label, placeholder or help.
    static func name(_ node: UINode) -> String {
        for text in [node.title, node.label, node.placeholder, node.help] {
            let clean = tidy(text)
            if !clean.isEmpty { return truncate(clean, 80) }
        }
        return ""
    }

    /// Its kind in plain words.
    static func kind(_ node: UINode) -> String {
        if isSecure(node) { return "password field" }
        switch node.subrole {
        case "AXSearchField": return "search field"
        case "AXTabButton": return "tab"
        case "AXCloseButton": return "close button"
        case "AXMinimizeButton": return "minimize button"
        case "AXZoomButton", "AXFullScreenButton": return "full screen button"
        case "AXToggle", "AXSwitch": return "switch"
        default: break
        }
        switch node.role {
        case "AXButton", "AXToolbarButton": return "button"
        case "AXCheckBox": return "checkbox"
        case "AXRadioButton": return "radio button"
        case "AXPopUpButton": return "pop-up menu"
        case "AXMenuButton": return "menu button"
        case "AXComboBox": return "combo box"
        case "AXTextField", "AXDateField", "AXTimeField": return "text field"
        case "AXSearchField": return "search field"
        case "AXTextArea": return "text area"
        case "AXLink": return "link"
        case "AXSlider": return "slider"
        case "AXIncrementor", "AXStepper": return "stepper"
        case "AXDisclosureTriangle": return "disclosure"
        case "AXRow": return "row"
        case "AXCell": return "cell"
        case "AXMenuItem": return "menu item"
        case "AXMenuBarItem": return "menu"
        case "AXColorWell": return "color well"
        case "AXTab": return "tab"
        case "AXSegmentedControl": return "segmented control"
        case "AXImage": return "image"
        case "AXStaticText": return "text"
        default: return "control"
        }
    }

    /// A control that holds a number and has nowhere to type it: `type` sets it.
    static func takesNumber(_ node: UINode) -> Bool { ["AXSlider", "AXIncrementor", "AXStepper"].contains(node.role) }

    /// A number as a person or a model writes it ("4", "0,5", "80%"); nil when it isn't one.
    static func number(_ text: String) -> Double? {
        var plain = tidy(text).trimmingCharacters(in: CharacterSet(charactersIn: "% "))
        // "1,000" is a thousand; "0,5" a half.
        let thousands = plain.range(of: #"^-?[1-9]\d{0,2}(,\d{3})+(\.\d+)?$"#, options: .regularExpression) != nil
        plain = plain.replacingOccurrences(of: ",", with: thousands ? "" : ".")
        return Double(plain).flatMap { $0.isFinite ? $0 : nil }
    }

    /// What it holds, in a few words: never a password field's; a checkbox's as on or off.
    static func value(_ node: UINode) -> String? {
        guard !isSecure(node), valueRoles.contains(node.role) || isToggle(role: node.role, subrole: node.subrole) else { return nil }
        let text = tidy(node.value)
        guard !text.isEmpty else { return nil }
        if ["AXCheckBox", "AXRadioButton"].contains(node.role) || node.subrole == "AXSwitch" || node.subrole == "AXToggle" {
            return text == "1" ? "on" : text == "0" ? "off" : text
        }
        return truncate(text, 120)
    }

    /// The controls the AI is told about, at most `cap`: actionable ones only, visible before hidden, enabled before
    /// greyed out, each in reading order; a control repeating the one around it (same place, same name) once.
    /// `find` keeps only those whose name, label or value has that text. `left` is how many more there were.
    static func select(_ nodes: [UINode], window: CGRect, find: String = "", alternatives: [String] = [], priority: Set<Int> = [], cap: Int = cap) -> (shown: [UINode], left: Int) {
        let wanted = ([find] + alternatives).map { tidy($0).lowercased() }.filter { !$0.isEmpty }
        var seen = Set<String>()
        var picked: [(node: UINode, visible: Bool)] = []
        for node in nodes.sorted(by: { $0.order < $1.order }) where isActionable(node) {
            if !wanted.isEmpty {
                let words = [node.title, node.label, node.placeholder, node.help, isSecure(node) ? "" : node.value].joined(separator: " ").lowercased()
                guard wanted.contains(where: { words.contains($0) }) else { continue }
            }
            let key = "\(Int(node.frame.minX)),\(Int(node.frame.minY)),\(Int(node.frame.width)),\(Int(node.frame.height))|\(name(node))"
            if !priority.contains(node.order), node.frame != .zero, !name(node).isEmpty, !seen.insert(key).inserted { continue }
            picked.append((node, isVisible(node, window: window)))
        }
        // Visible before offscreen, enabled before greyed out, web page controls before browser toolbar/sidebar chrome
        // so a big tab strip never crowds out the page itself.
        func rank(_ item: (node: UINode, visible: Bool)) -> Int {
            (priority.contains(item.node.order) ? -8 : 0) + (item.visible ? 0 : 4) + (item.node.enabled ? 0 : 2) + (item.node.web ? 0 : 1)
        }
        let kept = picked.enumerated().sorted { a, b in
            rank(a.element) != rank(b.element) ? rank(a.element) < rank(b.element) : a.offset < b.offset
        }.prefix(max(0, cap)).map(\.element)
        // Shown visible ones first, then the rest, each in reading order.
        let shown = kept.sorted { a, b in a.visible != b.visible ? a.visible : a.node.order < b.node.order }.map(\.node)
        return (shown, picked.count - shown.count)
    }

    /// One line of text, whitespace folded.
    static func tidy(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    static func truncate(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(max(0, limit - 1))) + "…"
    }

    /// The window or a control moved or changed size by more than a few points.
    static func moved(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 4) -> Bool {
        abs(a.minX - b.minX) > tolerance || abs(a.minY - b.minY) > tolerance
            || abs(a.width - b.width) > tolerance || abs(a.height - b.height) > tolerance
    }

    // MARK: Privacy

    static let hidden = "(hidden)"
    /// Words in a field's name or identifier that say it holds a secret, even when it isn't a password field.
    static let secretWords = ["password", "passwd", "passcode", "passphrase", "token", "secret", "api key", "apikey", "api_key",
                              "api-key", "access key", "private key"]
    /// A payment form's card number and security code fields, by their names and autofill identifiers.
    static let paymentWords = ["card number", "cardnumber", "card-number", "card_number", "cc-number", "ccnumber", "cc-csc",
                               "security code", "securitycode", "security-code", "card verification", "cvv", "cvc", "csc"]

    /// A field whose name or identifier says it holds a password, token, secret, API key, card number or security code.
    static func looksSecret(_ node: UINode) -> Bool {
        let words = [node.title, node.label, node.placeholder, node.help, node.identifier].joined(separator: " ").lowercased()
        return secretWords.contains { words.contains($0) } || paymentWords.contains { words.contains($0) }
    }

    /// A field one types into whose name says it holds a secret. A window, page or heading named "API keys" or
    /// "Reset your password" isn't one: what they show is still searched for the vault's own secrets.
    static func looksSecretField(_ node: UINode) -> Bool {
        (isText(node) || isSecure(node)) && looksSecret(node)
    }

    /// What a field for a one-time code (a 2FA, verification or sign-in code) is called. Not every "code": a postcode,
    /// a promo code or a booking's confirmation code isn't one, and "security code" is a card's (`paymentWords`).
    static let oneTimeWords = ["one-time code", "one time code", "one-time-code", "one-time pass", "one time pass", "verification code", "verification-code",
                               "verification_code", "verificationcode", "authentication code", "authenticator code", "two-factor", "two factor", "twofactor",
                               "two-step", "2-step", "sign-in code", "login code", "code we sent", "code sent to", "totp"]
    static let oneTimeShort: Set<String> = ["otp", "otc", "2fa", "mfa"]

    /// A field one types into whose name, placeholder or autofill hint says it takes a one-time code.
    static func looksOneTimeCode(_ node: UINode) -> Bool {
        guard isText(node) || isSecure(node) else { return false }
        let words = [node.title, node.label, node.placeholder, node.help, node.identifier].joined(separator: " ").lowercased()
        return oneTimeWords.contains { words.contains($0) }
            || words.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { oneTimeShort.contains(String($0)) }
    }

    /// What the words beside a control say it is, as far as Petal's rules go, in Petal's own words and none of theirs.
    static func sort(_ name: String, _ node: UINode) -> String {
        var called = node
        called.title = name
        var out: [String] = []
        if looksSecret(called) { out.append("secret") }
        if looksOneTimeCode(called) { out.append("verification code") }
        if mightCopy(called) { out.append("copy") }
        if mightPaste(called) { out.append("paste") }
        return out.joined(separator: ", ")
    }

    /// Why a one-time code isn't typed while signing in for the person is off (`aiSignIn`).
    static let codeIsTheirs = "That field takes a one-time code, and signing in for the user is off (aiSignIn; only they can turn it on, in Petal's settings): nothing was typed. Ask them in one line to enter the code themselves, and go on once they say it's in. Don't look for the code, and don't find another way."

    /// petal_look tells nothing of what's selected in a field holding a secret: a password field, one named for a
    /// password, key, card number or security code, one Petal filled with a secret (`filled`), or one whose text
    /// (`node.value`, all of it) holds a vault secret (`secret`, as petal_ui's `holdsSecret`): an API key pasted into
    /// a field called "Value". Not even what isn't a secret by itself: a key or card number selected a few characters
    /// at a time would be told whole over a few looks.
    static func selectionHidden(in node: UINode, filled: Bool, secret: (String) -> Bool) -> Bool {
        holdsSecret(node, filled: filled, secret: secret)
    }

    /// A control read for petal_ui holds a secret, so Copy and Cut stay away from its window: a password field, a
    /// field one types into named for a secret, a field Petal filled with a secret (`filled`, whatever it shows now:
    /// what's left of a cut or edited card number is still part of it), or any of its text holding a vault secret
    /// (`secret`, given the text as read, before it's redacted). A heading or label named "Card number" isn't one by
    /// its name alone.
    static func holdsSecret(_ node: UINode, filled: Bool = false, secret: (String) -> Bool) -> Bool {
        filled || isSecure(node) || looksSecretField(node)
            || [node.title, node.label, node.help, node.placeholder, node.value].contains { !$0.isEmpty && $0 != hidden && secret($0) }
    }

    /// What the AI is told a field reads after typing into it (`now`, read back): "(hidden)" for a field named for a
    /// secret, one Petal filled with a secret (`filled`), or text holding a vault secret; else the text, tidied and short.
    static func typedValue(_ now: String, node: UINode, filled: Bool, secret: (String) -> Bool) -> String {
        filled || looksSecret(node) || secret(now) ? hidden : truncate(tidy(now), 200)
    }

    /// Which part covers the one read `at` in a picture: itself when it has bounds (`frames`, by when each was read),
    /// else the nearest that holds it (`parents`, -1 for none) with some. nil: none has, so the window isn't read whole.
    static func cover(frames: [CGRect], parents: [Int], at: Int) -> Int? {
        var index = at
        var steps = 0
        while index >= 0, index < frames.count, steps <= frames.count {
            if frames[index].width > 0, frames[index].height > 0 { return index }
            index = parents[index]
            steps += 1
        }
        return nil
    }

    /// What a picture's check read of a window (Sensitive.scan): each element read, by an id that is its place among
    /// those read (an element gone before it could be read gets none, so nothing after it shifts), its frame and its
    /// parent's id, and the text each shows in the picture, to look for a secret shown in pieces.
    struct ScanParts<Element> {
        private(set) var elements: [Element] = []
        private(set) var frames: [CGRect] = []
        private(set) var parents: [Int] = []
        private(set) var pieces: [TextPiece] = []
        /// Each piece's element, by id.
        private(set) var pieceAt: [Int] = []

        /// An element read, with its frame and its parent's id (-1 for none): its id.
        mutating func read(_ element: Element, frame: CGRect, parent: Int) -> Int {
            elements.append(element)
            frames.append(frame)
            parents.append(parent)
            return elements.count - 1
        }

        /// The element `id` shows `text`, its place among its parent's children `order`.
        mutating func shows(_ text: String, id: Int, order: Int) {
            pieces.append(TextPiece(text: text, parent: parents[id], order: order, frame: frames[id]))
            pieceAt.append(id)
        }

        /// What covers element `id` in the picture (`UIMap.cover`), with its frame; nil when nothing around it has bounds.
        func cover(_ id: Int) -> (element: Element, frame: CGRect)? {
            UIMap.cover(frames: frames, parents: parents, at: id).map { (elements[$0], frames[$0]) }
        }

        /// The ids of the elements whose pieces show a secret only together (`joinedSecrets`), or nil when they
        /// couldn't be checked whole.
        func joined(matches: (String) -> Bool, spans: ((String) -> [Range<Int>])? = nil, going: () -> Bool = { true }) -> [Int]? {
            UIMap.joinedSecrets(pieces, matches: matches, spans: spans, going: going).map { $0.sorted().map { pieceAt[$0] } }
        }
    }

    /// What to black out of a picture taken between two reads of a window (`before`, `after`: where each part that
    /// may show a secret was, by an id for the element, the same id in both for the same element), so wherever it
    /// was while the picture was taken, it's covered: the bounding box of where it was in each, which takes in the
    /// way between. Nil (no picture): a part found in only one of the reads (it appeared, or went, meanwhile), or
    /// one that moved more than a quarter of the window's width or height (scrolling or animating: where it was in
    /// the picture can't be told).
    static func blackouts(before: [(id: Int, rect: CGRect)], after: [(id: Int, rect: CGRect)], window: CGRect) -> [CGRect]? {
        func grouped(_ list: [(id: Int, rect: CGRect)]) -> [Int: CGRect] {
            list.reduce(into: [:]) { out, part in out[part.id] = out[part.id].map { $0.union(part.rect) } ?? part.rect }
        }
        let then = grouped(before), now = grouped(after)
        guard Set(then.keys) == Set(now.keys) else { return nil }
        var out: [CGRect] = []
        for (id, a) in then.sorted(by: { $0.key < $1.key }) {
            guard let b = now[id] else { return nil }
            let dx = max(abs(a.minX - b.minX), abs(a.maxX - b.maxX)), dy = max(abs(a.minY - b.minY), abs(a.maxY - b.maxY))
            if dx > window.width / 4 || dy > window.height / 4 { return nil }
            out.append(a.union(b))
        }
        return out
    }

    /// The vault's secrets as hashes (Swift's, seeded afresh in each process): a whole secret, every run of `piece`
    /// characters of a longer one, and a short one (`short` to `piece` - 1 characters, a PIN) as a word of its own
    /// inside text, so text holding a secret, or part of a long one, is caught without keeping the secrets. A code
    /// written in an item's notes is caught whole, as a word of its own. A card's
    /// security code (any secret of 3 or 4 digits) is caught wherever it isn't part of a longer number ("CVV: 737",
    /// "cvc737", "CVV1234", not 737 in 17370). A card number is also caught across whatever separates its digits ("4242\u{00A0}4242", "4242.4242",
    /// full-width digits), and digits are digits in any script.
    struct SecretIndex {
        static let piece = 8
        static let short = 4
        /// A security code's length: digits only, caught inside text by numeric boundaries. The shortest secret
        /// looked for inside text.
        static let code = 3...4
        /// Text longer than this (in UTF-8 bytes, about 1 MB) isn't searched: it counts as holding a secret, and
        /// Petal doesn't move or show it.
        static let limit = 1_000_000
        /// What a check of some text found. `unreadable`: the vault couldn't be read, so nothing can be checked.
        enum Check: Equatable { case clean, secret, tooLong, unreadable }
        /// A card number's length in digits.
        static let cardDigits = 12...19
        /// At most this many characters between two digits of a card number when any of them is something other
        /// than a separator ("4242 · 4242", "4242)(4242").
        static let cardGap = 3
        /// At most this many separators between two digits of a card number ("4242    4242", a line break and an
        /// indent): spaces of any kind, line breaks, dots, slashes, dashes and invisible characters.
        static let cardSeparators = 16

        /// What may stand between a card number's digits however many there are (up to `cardSeparators`).
        static func separator(_ character: Character) -> Bool {
            if character.isWhitespace || character.isNewline || "./\\".contains(character) { return true }
            return character.unicodeScalars.allSatisfy { scalar in
                switch scalar.properties.generalCategory {
                case .format, .dashPunctuation, .spaceSeparator, .lineSeparator, .paragraphSeparator, .control: return true
                default: return false
                }
            }
        }

        private var wholes = Set<Int>()
        /// Every `piece` characters of a longer secret, as `window` hashes them.
        private var pieces = Set<UInt64>()
        /// Short secrets, by their length, as `window` hashes them.
        private var shorts: [Int: Set<UInt64>] = [:]
        /// The words found only whole (`words`), as `window` hashes them, and their lengths, shortest first, with
        /// `base` to each length's power.
        private var words = Set<UInt64>()
        private var wordLengths: [(length: Int, power: UInt64)] = []
        /// 3- and 4-digit secrets (security codes), by their length, as `window` hashes them.
        private var numbers: [Int: Set<UInt64>] = [:]
        /// Every `piece` digits of a card number (a secret that is 12 to 19 digits and separators), as `window`
        /// hashes ASCII digits: found in text whatever separates the digits.
        private var cards = Set<UInt64>()
        /// The vault couldn't be read (Keychain locked or refusing): every text counts as possibly secret.
        private(set) var unreadable = false

        /// The index when the vault can't be read: nothing is shown or moved as if it were checked.
        static var unavailable: SecretIndex {
            var index = SecretIndex([])
            index.unreadable = true
            return index
        }

        /// `words`: found only whole, as a word of its own, whatever its length (what reads as a code in an item's
        /// notes), never by its pieces, so the person's other words stay as they are.
        init(_ secrets: [String], words: [String] = []) {
            var lengths = Set<Int>()
            for word in words where !word.isEmpty {
                wholes.insert(word.hashValue)
                let codes = Self.codes(Array(word))
                self.words.insert(Self.window(codes[...]))
                lengths.insert(codes.count)
            }
            wordLengths = lengths.sorted().map { length in (length, (0..<length).reduce(UInt64(1)) { power, _ in power &* Self.base }) }
            for secret in secrets where !secret.isEmpty {
                wholes.insert(secret.hashValue)
                let characters = Array(secret)
                let digitsOnly = characters.compactMap(Self.digit)
                if Self.cardDigits.contains(digitsOnly.count),
                   characters.allSatisfy({ Self.digit($0) != nil || !($0.isLetter || $0.isNumber) }) {
                    Self.roll(digitsOnly.map { Self.digitCodes[$0] }, Self.piece) { _, hash in cards.insert(hash); return true }
                }
                // Digits of any script count as their ASCII digits (`codes` hashes them so, here and in what's
                // searched, one character each): a code saved as "１２３" is found as "123", and the other way round.
                let codes = Self.codes(characters)
                let digits = characters.allSatisfy { Self.digit($0) != nil }
                if digits, Self.code.contains(codes.count) {
                    numbers[codes.count, default: []].insert(Self.window(codes[...]))
                } else if codes.count >= Self.short, codes.count < Self.piece {
                    shorts[codes.count, default: []].insert(Self.window(codes[...]))
                }
                guard codes.count >= Self.piece else { continue }
                Self.roll(codes, Self.piece) { _, hash in pieces.insert(hash); return true }
            }
        }

        var isEmpty: Bool { wholes.isEmpty && !unreadable }

        /// The ASCII digits' hashes, 0 to 9.
        private static let digitCodes: [UInt64] = (0...9).map { UInt64(bitPattern: Int64(Character(String($0)).hashValue)) }

        /// The digit a character shows (0 to 9) in any script ("４", "٤"), a mark on it aside; nil for anything else.
        static func digit(_ character: Character) -> Int? {
            if let ascii = character.asciiValue { return (48...57).contains(ascii) ? Int(ascii - 48) : nil }
            guard let first = character.unicodeScalars.first, first.properties.numericType == .decimal,
                  let value = first.properties.numericValue, value >= 0, value <= 9 else { return nil }
            return Int(value)
        }

        /// Each character's own hash (Swift's, seeded afresh in each process), once, so every window after the first
        /// costs a multiply and an add: a 1 MB log is searched in a few milliseconds. A digit in another script hashes
        /// as its ASCII digit.
        private static func codes(_ characters: [Character]) -> [UInt64] {
            characters.map { character in
                if !character.isASCII, let digit = digit(character) { return digitCodes[digit] }
                return UInt64(bitPattern: Int64(character.hashValue))
            }
        }

        private static let base: UInt64 = 1_099_511_628_211

        /// A run of characters' hash: the same as `roll` gives for the same run anywhere in a text.
        private static func window(_ codes: ArraySlice<UInt64>) -> UInt64 {
            codes.reduce(0) { $0 &* base &+ $1 }
        }

        /// Hands every run of `length` codes' hash to `each` (with where it starts), until `each` says stop.
        private static func roll(_ codes: [UInt64], _ length: Int, _ each: (Int, UInt64) -> Bool) {
            guard length > 0, codes.count >= length else { return }
            var top: UInt64 = 1
            for _ in 1..<length { top = top &* base }
            var hash = window(codes[0..<length])
            var start = 0
            while each(start, hash) {
                let next = start + length
                guard next < codes.count else { return }
                hash = (hash &- codes[start] &* top) &* base &+ codes[next]
                start += 1
            }
        }

        /// Every part of `characters` that holds a secret (a short one only as a word of its own), by where it starts
        /// and how long it is, to `found`, until it says stop.
        private func scan(_ characters: [Character], _ found: (Int, Int) -> Bool) {
            let codes = Self.codes(characters)
            var going = true
            if !wordLengths.isEmpty { going = scanWords(characters, codes, found) }
            for (length, hashes) in shorts where going {
                Self.roll(codes, length) { start, hash in
                    if hashes.contains(hash), Self.edge(characters, start), Self.edge(characters, start + length) { going = found(start, length) }
                    return going
                }
            }
            for (length, hashes) in numbers where going {
                Self.roll(codes, length) { start, hash in
                    if hashes.contains(hash), Self.numberEdge(characters, start), Self.numberEdge(characters, start + length) { going = found(start, length) }
                    return going
                }
            }
            if going, !pieces.isEmpty {
                Self.roll(codes, Self.piece) { start, hash in
                    if pieces.contains(hash) { going = found(start, Self.piece) }
                    return going
                }
            }
            guard going, !cards.isEmpty else { return }
            // A card number's digits with whatever is between them: runs of digits are joined across up to
            // `cardSeparators` separators (spaces of any kind, line breaks, dots, slashes, dashes, invisible
            // characters), or `cardGap` characters when one of them is something else, never across a letter.
            var digits: [UInt64] = []
            var at: [Int] = []
            var gap = 0
            var plain = true
            func flush() {
                Self.roll(digits, Self.piece) { start, hash in
                    if cards.contains(hash) { going = found(at[start], at[start + Self.piece - 1] - at[start] + 1) }
                    return going
                }
                digits.removeAll(keepingCapacity: true)
                at.removeAll(keepingCapacity: true)
            }
            for (index, character) in characters.enumerated() {
                if let digit = Self.digit(character) {
                    digits.append(Self.digitCodes[digit])
                    at.append(index)
                    gap = 0
                    plain = true
                } else if !digits.isEmpty {
                    gap += 1
                    plain = plain && Self.separator(character)
                    if character.isLetter || gap > (plain ? Self.cardSeparators : Self.cardGap) {
                        flush()
                        gap = 0
                        plain = true
                        guard going else { return }
                    }
                }
            }
            flush()
        }

        /// The words found only whole, in one pass however many lengths they have: a word is letters, digits, dashes
        /// and underscores (Vault.noteCodes), so it can only be inside a run of those at least as long as the shortest
        /// word, starting at a letter or digit after the run's start or a dash or underscore, and ending where a word
        /// ends. Each such span of a word's length is hashed from the run's running hashes. False once `found` says stop.
        private func scanWords(_ characters: [Character], _ codes: [UInt64], _ found: (Int, Int) -> Bool) -> Bool {
            guard let shortest = wordLengths.first?.length else { return true }
            func inWord(_ character: Character) -> Bool { Self.letterOrDigit(character) || character == "-" || character == "_" }
            var prefix: [UInt64] = []
            var start = 0
            while start < characters.count {
                guard inWord(characters[start]) else { start += 1; continue }
                var end = start
                while end < characters.count, inWord(characters[end]) { end += 1 }
                defer { start = end }
                guard end - start >= shortest else { continue }
                // prefix[k]: the hash of the run's first k characters, so any span's is prefix[e] - prefix[s]·base^length.
                prefix.removeAll(keepingCapacity: true)
                prefix.append(0)
                for index in start..<end { prefix.append(prefix[prefix.count - 1] &* Self.base &+ codes[index]) }
                for from in start..<end where Self.letterOrDigit(characters[from]) {
                    guard from == start || !Self.letterOrDigit(characters[from - 1]) else { continue }
                    for (length, power) in wordLengths {
                        let to = from + length
                        guard to <= end else { break }
                        let hash = prefix[to - start] &- prefix[from - start] &* power
                        if words.contains(hash), Self.edge(characters, to), !found(from, length) { return false }
                    }
                }
            }
            return true
        }

        /// A letter or a digit of any script, ASCII's told at once.
        @inline(__always) static func letterOrDigit(_ character: Character) -> Bool {
            if let ascii = character.asciiValue { return (48...57).contains(ascii) || (65...90).contains(ascii) || (97...122).contains(ascii) }
            return character.isLetter || character.isNumber
        }

        /// `text` is a secret, holds `piece` characters or more of one, or holds a short one whole, not run into the
        /// letters or digits around it ("Door PIN: 739251", but not 1234 in 12345); or it's too long to check. All of
        /// it is searched, however long, up to `limit`.
        func check(_ text: String) -> Check {
            guard !text.isEmpty else { return .clean }
            if unreadable { return .unreadable }
            guard !wholes.isEmpty else { return .clean }
            guard text.utf8.count <= Self.limit else { return .tooLong }
            if wholes.contains(text.hashValue) || wholes.contains(text.trimmingCharacters(in: .whitespacesAndNewlines).hashValue) { return .secret }
            var hit = false
            scan(Array(text)) { _, _ in hit = true; return false }
            return hit ? .secret : .clean
        }

        /// `check` found a secret, the text was too long to look through, or the vault couldn't be read: either way it
        /// isn't shown or moved.
        func matches(_ text: String) -> Bool { check(text) != .clean }

        /// Between `at - 1` and `at` is the end of a word: not a letter or digit running on into another.
        static func edge(_ characters: [Character], _ at: Int) -> Bool {
            guard at > 0, at < characters.count else { return true }
            return !(characters[at - 1].isLetter || characters[at - 1].isNumber) || !(characters[at].isLetter || characters[at].isNumber)
        }

        /// Between `at - 1` and `at` is the end of a number: not two digits (of any script) side by side.
        static func numberEdge(_ characters: [Character], _ at: Int) -> Bool {
            guard at > 0, at < characters.count else { return true }
            return digit(characters[at - 1]) == nil || digit(characters[at]) == nil
        }

        /// The parts of `text` that `redacted` would hide, each as it's shown (runs that touch joined, so a card
        /// number shown whole is one part with its spaces): only the secret, never the words around it. All of
        /// `text` when it is a secret, is too long to check, or the vault can't be read; none when it holds none.
        func parts(_ text: String) -> [String] {
            let characters = Array(text)
            return spans(text).map { String(characters[$0]) }
        }

        /// Where `parts` are in `text`, in characters.
        func spans(_ text: String) -> [Range<Int>] {
            guard !text.isEmpty else { return [] }
            let characters = Array(text)
            if unreadable { return [0..<characters.count] }
            guard !wholes.isEmpty else { return [] }
            guard text.utf8.count <= Self.limit else { return [0..<characters.count] }
            if wholes.contains(text.hashValue) || wholes.contains(text.trimmingCharacters(in: .whitespacesAndNewlines).hashValue) {
                return [0..<characters.count]
            }
            var marked = [Bool](repeating: false, count: characters.count)
            scan(characters) { start, length in
                for at in start..<start + length { marked[at] = true }
                return true
            }
            var out: [Range<Int>] = []
            var at = 0
            while at < characters.count {
                guard marked[at] else { at += 1; continue }
                let start = at
                while at < characters.count, marked[at] { at += 1 }
                out.append(start..<at)
            }
            return out
        }

        /// `text` with every part that `matches` would catch replaced by "(hidden)": a whole secret, every run of
        /// `piece` characters of a longer one (runs that touch join, so a long secret goes as one), and a short one
        /// as a word of its own. The rest of the text stays, so a clipboard holding a key among other lines still
        /// says what else is there. Text too long to check, or any text while the vault can't be read, is "(hidden)"
        /// whole.
        func redacted(_ text: String) -> String {
            guard !text.isEmpty else { return text }
            if unreadable { return UIMap.hidden }
            guard !wholes.isEmpty else { return text }
            guard text.utf8.count <= Self.limit else { return UIMap.hidden }
            if wholes.contains(text.hashValue) || wholes.contains(text.trimmingCharacters(in: .whitespacesAndNewlines).hashValue) { return UIMap.hidden }
            let characters = Array(text)
            var marked = [Bool](repeating: false, count: characters.count)
            var any = false
            scan(characters) { start, length in
                for at in start..<start + length { marked[at] = true }
                any = true
                return true
            }
            guard any else { return text }
            var out = ""
            var at = 0
            while at < characters.count {
                if marked[at] {
                    out += UIMap.hidden
                    while at < characters.count, marked[at] { at += 1 }
                } else {
                    out.append(characters[at])
                    at += 1
                }
            }
            return out
        }
    }

    /// What the AI may be told of a control: a password field's value never, a field that looks like it holds a
    /// secret as "(hidden)", one Petal filled with one (`filled`, however its text was cut or edited since) with every
    /// text of its hidden, its name too, and any text holding a vault secret as "(hidden)".
    static func redact(_ node: UINode, filled: Bool = false, secret: (String) -> Bool) -> UINode {
        var out = node
        // A filled field's name may echo what's in it too (a page that repeats the card number in its label).
        if filled { hideAll(&out) }
        if isSecure(node) { out.value = "" }
        else if looksSecret(node), !node.value.isEmpty { out.value = hidden }
        for path in [\UINode.title, \.label, \.help, \.placeholder, \.value] where out[keyPath: path] != hidden && secret(out[keyPath: path]) {
            out[keyPath: path] = hidden
        }
        return out
    }

    // MARK: Has the window changed?

    /// What a window shows that an act depends on: its title, what has the keyboard (and what's in it), and which
    /// rows are selected. If any of these changed since `petal_ui`, the same button may act on something else (another
    /// email selected while the person was asked), so the act is refused.
    struct Fingerprint: Equatable {
        var title = ""
        /// What has the keyboard: its kind, the app's name for it, where it is, and what's in it.
        var focus = ""
        var selection = ""
        /// Petal could read how many rows are selected, and every one of them (up to `rowCap`), in time.
        var selectionKnown = true
        /// The control with the keyboard itself (an AXUIElement): two empty fields alike are still two fields.
        var focused: AnyObject?
        /// `focus` without where it is and where its caret is: the same while a field only moves on the screen.
        var held = ""

        static func == (a: Fingerprint, b: Fingerprint) -> Bool {
            a.title == b.title && a.focus == b.focus && a.selection == b.selection && a.selectionKnown == b.selectionKnown
                && UIMap.same(a.focused, b.focused)
        }
    }

    /// One list's selected rows as read: how many in all (nil when that couldn't be read), and each row read in a few
    /// words (its index and texts), at most `rowCap`; `complete` false when the reading ran out of time first.
    struct Selected {
        var count: Int?
        var rows: [String] = []
        var complete = true
    }

    /// How many selected rows of a list are read for the fingerprint.
    static let rowCap = 500

    /// Which rows are selected, as the fingerprint keeps it: for each list, how many in all and a hash of every row
    /// read (so a sixth file selected while the person is asked is a change, wherever it is). Not known when a count
    /// couldn't be read, more rows are selected than `rowCap`, or the rows weren't all read in time; then only the
    /// count and the first few rows count, so a slow app's big selection isn't a change at every look.
    static func selection(_ lists: [Selected]) -> (text: String, known: Bool) {
        var known = true
        let parts = lists.map { list -> String in
            guard let count = list.count else { known = false; return "?" }
            let whole = list.complete && count <= rowCap && list.rows.count >= count
            if !whole { known = false }
            var hasher = Hasher()
            for row in whole ? list.rows : Array(list.rows.prefix(5)) { hasher.combine(truncate(tidy(row), 120)) }
            return "\(count):\(whole ? "" : "part"):\(hasher.finalize())"
        }
        return (parts.joined(separator: "\n"), known)
    }

    /// `selected`: the selected rows, in a few words each, all of one list read whole; `selection` (Reader's)
    /// instead, when given.
    static func fingerprint(title: String, focusRole: String, focusSubrole: String, focusValue: String, focusIdentifier: String = "",
                            focusFrame: CGRect = .zero, focusRange: String = "", focused: AnyObject? = nil, selected: [String] = [],
                            selection: (text: String, known: Bool)? = nil) -> Fingerprint {
        let secure = focusSubrole == "AXSecureTextField"
        let place = [focusFrame.minX, focusFrame.minY, focusFrame.width, focusFrame.height].map { String(Int($0.rounded())) }.joined(separator: ",")
        // The whole value by its hash (an edit anywhere in a long draft counts), and the caret or selection.
        var whole = Hasher()
        whole.combine(focusValue)
        let value = secure ? "" : "\(focusValue.count):\(whole.finalize())"
        let focus = focusRole.isEmpty ? "" : "\(focusRole)/\(focusSubrole)#\(focusIdentifier)@\(place)[\(focusRange)]=" + value
        let rows = selection ?? Self.selection(selected.isEmpty ? [] : [Selected(count: selected.count, rows: selected)])
        return Fingerprint(title: tidy(title), focus: focus, selection: rows.text, selectionKnown: rows.known,
                           focused: focusRole.isEmpty ? nil : focused,
                           held: focusRole.isEmpty ? "" : "\(focusRole)/\(focusSubrole)#\(focusIdentifier)=" + value)
    }

    /// Text as keystroke batches of up to 16 UTF-16 units, split only between whole characters: an emoji (a
    /// surrogate pair, or a family joined by ZWJ) is never cut in two. A single character longer than 16 goes alone.
    static func batches(_ text: String, size: Int = 16) -> [[UInt16]] {
        var batches: [[UInt16]] = []
        var current: [UInt16] = []
        for character in text {
            let units = Array(String(character).utf16)
            if !current.isEmpty, current.count + units.count > size {
                batches.append(current)
                current = []
            }
            current += units
        }
        if !current.isEmpty { batches.append(current) }
        return batches
    }

    /// How soon after `petal_ui` a destructive menu item or key may go when Petal couldn't tell which rows are selected.
    static let freshLook: TimeInterval = 20

    /// Why a destructive act (Delete, Trash, Close, Quit) can't go ahead now, or nil: when Petal couldn't tell which
    /// rows are selected (then, or now), it goes only straight after a `petal_ui` (`age`: seconds since it).
    static func unsure(_ then: Fingerprint, _ now: Fingerprint, destructive: Bool, age: TimeInterval) -> String? {
        guard destructive, !then.selectionKnown || !now.selectionKnown, age > freshLook else { return nil }
        return "Petal couldn't tell what's selected in this window, so it only deletes, trashes, closes or quits right after a look. Call petal_ui again, then act straight away."
    }

    /// Words of a menu item that removes or closes something.
    static let destructiveWords: Set<String> = ["delete", "trash", "bin", "close", "quit", "erase", "remove", "discard", "empty"]

    /// The last part of a menu path ("File › Move to Trash") deletes, trashes, closes or quits.
    static func destructive(menu title: String?) -> Bool {
        guard let last = title.flatMap({ menuPath($0).last }) else { return false }
        return words(last).contains { destructiveWords.contains($0) }
    }

    /// Delete or Forward Delete (any modifiers: ⌘⌫ moves to the Trash), ⌘W, ⌘Q.
    static func destructive(key: Key) -> Bool {
        if key.code == 51 || key.code == 117 { return true }
        return key.command && ["w", "q"].contains(key.character ?? "")
    }

    // MARK: The clipboard

    /// What a menu item, key or button does with the clipboard: copy (or cut) puts something on it, paste takes it off.
    /// `send` hands what's selected to another app without the clipboard (a Service, Share, Look Up): checked as a
    /// copy is.
    enum Clip { case copy, paste, send }

    /// ⌘V with any other modifiers (⌥⇧⌘V pastes and matches style) pastes; ⌘C and ⌘X copy.
    static func clip(key: Key) -> Clip? {
        guard key.command else { return nil }
        return clip(character: key.character)
    }

    /// A menu item's shortcut as Accessibility gives it (AXMenuItemCmdChar, AXMenuItemCmdModifiers; 8 is "no ⌘"):
    /// the same in every language, so it's what a menu item is known by first.
    static func clip(shortcut character: String?, modifiers: Int = 0) -> Clip? {
        guard modifiers & 8 == 0 else { return nil }
        return clip(character: character)
    }

    private static func clip(character: String?) -> Clip? {
        switch character?.lowercased() {
        case "v": return .paste
        case "c", "x": return .copy
        default: return nil
        }
    }

    /// The app's own name for it (AXIdentifier), which for AppKit's menu items and buttons is often the action's
    /// selector: "paste:", "pasteAsPlainText:", "copy:", "cut:", a web page's "paste-button".
    static func clip(identifier: String) -> Clip? {
        let parts = identifierWords(identifier)
        if parts.contains("paste") { return .paste }
        if parts.contains("copy") || parts.contains("cut") { return .copy }
        return nil
    }

    /// "pasteAsPlainText:" as ["paste", "as", "plain", "text"].
    static func identifierWords(_ identifier: String) -> [String] {
        var parts: [String] = []
        var current = ""
        for character in identifier {
            guard character.isLetter else {
                if !current.isEmpty { parts.append(current); current = "" }
                continue
            }
            if character.isUppercase, current.last?.isLowercase == true { parts.append(current); current = "" }
            current.append(character)
        }
        if !current.isEmpty { parts.append(current) }
        return parts.map { $0.lowercased() }
    }

    /// The words of a Paste, Copy or Cut command in the languages macOS speaks most, for when the shortcut and the
    /// app's own name for it don't say: the first word of the title ("Paste and Match Style", "Düzen › Yapıştır").
    static let pasteWords = ["paste", "yapıştır", "einsetzen", "einfügen", "coller", "pegar", "incolla", "colar", "plakken", "plak",
                             "вставить", "вставка"]
    static let copyWords = ["copy", "cut", "kopyala", "kes", "kopieren", "ausschneiden", "copier", "couper", "copiar", "cortar", "copia",
                            "taglia", "recortar", "kopiëren", "kopieer", "knippen", "knip", "скопировать", "копировать", "вырезать"]
    /// Languages written without spaces: how the title starts.
    static let pasteStarts = ["ペースト", "貼り付け", "粘贴", "粘貼", "貼上", "붙여넣"]
    static let copyStarts = ["コピー", "カット", "拷贝", "拷貝", "复制", "剪切", "剪下", "복사", "잘라내"]
    private static let foldedPaste = Set(pasteWords.map(fold)), foldedCopy = Set(copyWords.map(fold))
    private static let foldedPasteStarts = pasteStarts.map(fold), foldedCopyStarts = copyStarts.map(fold)

    /// Lowercase, without accents, and Turkish's dotless ı as i ("YAPIŞTIR" and "Yapıştır" alike).
    static func fold(_ text: String) -> String {
        text.lowercased().replacingOccurrences(of: "ı", with: "i").folding(options: .diacriticInsensitive, locale: nil)
    }

    /// The last part of a menu path, or a button's title, says Paste, Copy or Cut (in any of the languages above).
    static func clip(title: String?) -> Clip? {
        guard let last = title.flatMap({ menuPath($0).last }) else { return nil }
        let folded = fold(last)
        if let first = words(folded).first {
            if foldedPaste.contains(first) { return .paste }
            if foldedCopy.contains(first) { return .copy }
        }
        if foldedPasteStarts.contains(where: folded.hasPrefix) { return .paste }
        if foldedCopyStarts.contains(where: folded.hasPrefix) { return .copy }
        return nil
    }

    /// A menu item: its shortcut first, then the app's own name for it, then its words.
    static func clip(menuItem title: String?, identifier: String = "", character: String? = nil, modifiers: Int = 0) -> Clip? {
        clip(shortcut: character, modifiers: modifiers) ?? clip(identifier: identifier) ?? clip(title: title)
    }

    // MARK: Handing the selection on

    /// Menus whose items hand what's selected to another app, or say it out loud: Services, Share and Speech (folded;
    /// Turkish's Servisler, Paylaş and Konuşma too).
    static let sendMenus: Set<String> = ["services", "share", "speech", "servisler", "paylas", "konusma"]
    /// Items that do, by the words they start with or hold: Look Up “…”, Search With Google, Translate “…”, Use
    /// Selection for Find (it goes on the find clipboard, which every app reads), Start Speaking, Share…, and
    /// Turkish's "…" Sözcüğünü Ara, Google ile Ara, Çevir, Seçimi Bulmak için Kullan, Konuşmaya Başla, Paylaş.
    static let sendPhrases = ["look up", "search with", "search in", "search the web", "translate", "use selection for find",
                              "start speaking", "share", "sozcugunu ara", "ile ara", "cevir", "secimi bulmak icin kullan",
                              "konusmaya basla", "paylas"]

    /// The menu at this place in an app's menu bar, as Accessibility lists it, is the app's own (About, Services,
    /// Quit): the Apple menu comes first, then the app's.
    static func ownMenu(at index: Int) -> Bool { index == 1 }

    /// A menu item that hands what's selected to another app: anything under Services, Share or Speech, anything in
    /// a submenu of the app's own menu (`appMenu`: where Services is, in every language), an item whose words say so,
    /// and ⌘E (Use Selection for Find, in every language).
    static func sends(menu title: String?, appMenu: Bool = false, character: String? = nil, modifiers: Int = 0) -> Bool {
        if modifiers == 0, character?.lowercased() == "e" { return true }
        let path = title.map(menuPath) ?? []
        if appMenu, path.count > 2 { return true }
        let folded = path.map { words(fold($0)).joined(separator: " ") }
        if folded.dropLast().contains(where: sendMenus.contains) { return true }
        guard let last = folded.last else { return false }
        let padded = " " + last + " "
        return sendPhrases.contains { padded.contains(" " + $0 + " ") }
    }

    /// A key that may hand what's selected to another app: ⌘ with a character that none of the app's own menus has
    /// (`claimed`) is one macOS offers to Services (⇧⌘L searches the web with the selection, ⇧⌘Y makes a sticky
    /// note of it, ⌃⌘D looks it up), whatever keys the person gave theirs. A key the menus have is judged as that
    /// item (`sends(menu:)`); one that types nothing (an arrow, Delete, Return) is no Service's.
    static func sends(key: Key, claimed: Bool) -> Bool {
        key.command && key.character != nil && !claimed
    }

    /// A button or other control: the app's own name for it, then its title, description and help.
    static func clip(control node: UINode) -> Clip? {
        clip(identifier: node.identifier) ?? [node.title, node.label, node.help].lazy.compactMap { clip(title: $0) }.first
    }

    /// Any word anywhere in a control's names is a paste word ("Quick paste", "Clipboard: paste here"): refused while
    /// the clipboard holds a secret, even when `clip(control:)` can't tell.
    static func mightPaste(_ node: UINode) -> Bool {
        mentions(node, foldedPaste, foldedPasteStarts)
    }

    /// Any word anywhere in a control's names is a copy or cut word ("Click to copy API key", "Kopyalamak için
    /// tıkla"): it gets a Copy button's checks (the window read for secrets first, the clipboard watched after),
    /// even when `clip(control:)` can't tell.
    static func mightCopy(_ node: UINode) -> Bool {
        mentions(node, foldedCopy, foldedCopyStarts)
    }

    /// After a copy-like press, the clipboard is watched for a moment, from its change count `start` just before:
    /// `wait` while it hasn't moved, `look` once it moved by exactly one (the press's own copy), and `leave` for good
    /// once it moved further (someone else copied too) or the person typed or clicked: then it's theirs.
    enum CopyWatch: Equatable { case wait, look, leave }

    static func copyWatch(start: Int, now: Int, input: Bool) -> CopyWatch {
        if input { return .leave }
        if now == start { return .wait }
        return now == start &+ 1 ? .look : .leave
    }

    /// The clipboard is cleared only when what the press copied (`seen`, one step after `start`) holds a secret, it is
    /// still exactly that copy right before clearing (`now`), and the person gave no input meanwhile.
    static func clearsCopy(start: Int, seen: Int, now: Int, input: Bool, secret: Bool) -> Bool {
        secret && !input && seen == start &+ 1 && now == seen
    }

    /// One of `words` is a word of its title, description, help or the app's own name for it ("copyApiKey"), or one of
    /// `starts` (languages written without spaces) is anywhere in them.
    private static func mentions(_ node: UINode, _ words: Set<String>, _ starts: [String]) -> Bool {
        if identifierWords(node.identifier).map(fold).contains(where: words.contains) { return true }
        return [node.title, node.label, node.help, node.identifier].contains { text in
            let folded = fold(text)
            return Self.words(folded).contains(where: words.contains) || starts.contains(where: folded.contains)
        }
    }

    static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
    }

    // MARK: Text shown in pieces

    /// A bit of text a window shows (a static text's value, a label), with what holds it (`parent`, any number that
    /// stands for it), its place among that parent's children, and where it is on the screen.
    struct TextPiece {
        var text: String
        var parent: Int
        var order: Int
        var frame: CGRect
    }

    /// At most this many neighbours are joined, up to this many characters, out of at most this many pieces (more
    /// than that and the window isn't checked whole).
    static let joinRun = 8
    static let joinLength = 160
    static let joinPieces = 12_000

    /// Which pieces show a secret only together (a card number as four "4111"s, an API key in short spans, a PIN one
    /// digit a box): runs of up to `joinRun` neighbours, joined with spaces or run together, that `matches` catches
    /// when no shorter run inside them does (a single piece is checked on
    /// its own already). Neighbours are a parent's children in order, and pieces on one line with little room
    /// between them. nil when there are too many pieces, or `going` says time's up first. `spans` (where the secrets are
    /// in a text, `SecretIndex.spans`): a piece holding a secret by itself (a card number in one span) takes its
    /// neighbours along only when a secret runs on into them, so the order number beside it isn't a piece; without
    /// it, any run starting there does.
    static func joinedSecrets(_ pieces: [TextPiece], matches: (String) -> Bool, spans: ((String) -> [Range<Int>])? = nil,
                              going: () -> Bool = { true }) -> Set<Int>? {
        let usable = pieces.indices.filter { !pieces[$0].text.isEmpty && pieces[$0].text.count <= joinLength }
        guard usable.count <= joinPieces else { return nil }
        guard usable.count >= 2 else { return [] }
        var groups: [[Int]] = []
        // A parent's children, in order.
        var byParent: [Int: [Int]] = [:]
        for index in usable { byParent[pieces[index].parent, default: []].append(index) }
        for (_, list) in byParent where list.count > 1 { groups.append(list.sorted { pieces[$0].order < pieces[$1].order }) }
        // One line: the middles level within half the shorter's height, left to right, close together.
        let placed = usable.filter { pieces[$0].frame.width > 0 && pieces[$0].frame.height > 0 }.sorted { pieces[$0].frame.midY < pieces[$1].frame.midY }
        var line: [Int] = []
        func closeLine() {
            let row = line.sorted { pieces[$0].frame.minX < pieces[$1].frame.minX }
            var run: [Int] = []
            for index in row {
                if let last = run.last {
                    let a = pieces[last].frame, b = pieces[index].frame
                    let gap = b.minX - a.maxX
                    if gap > max(a.height, b.height) * 1.5 || gap < -a.width / 2 {
                        if run.count > 1 { groups.append(run) }
                        run = []
                    }
                }
                run.append(index)
            }
            if run.count > 1 { groups.append(run) }
            line = []
        }
        for index in placed {
            if let first = line.first {
                let a = pieces[first].frame, b = pieces[index].frame
                if abs(b.midY - a.midY) > min(a.height, b.height) / 2 { closeLine() }
            }
            line.append(index)
        }
        closeLine()

        // A run's text both ways: with a space between pieces (a card number's groups, words), and run together (an
        // API key in short spans, a PIN one digit a box), with where each piece is in it.
        func joined(_ group: [Int], _ from: Int, _ to: Int, tight: Bool) -> (text: String, at: [Range<Int>]) {
            var text = ""
            var at: [Range<Int>] = []
            var count = 0
            for index in group[from...to] {
                if !tight, !text.isEmpty { text += " "; count += 1 }
                let piece = pieces[index].text
                text += piece
                at.append(count..<count + piece.count)
                count += piece.count
            }
            return (text, at)
        }
        // How the run from `from` to `to` holds a secret: spaced (false), run together (true), or not at all (nil).
        // `past`: only a secret reaching past that many characters (the first piece, caught alone already) counts.
        func caught(_ group: [Int], _ from: Int, _ to: Int, past: Int? = nil) -> Bool? {
            for tight in [false, true] {
                let text = joined(group, from, to, tight: tight).text
                guard matches(text) else { continue }
                if let past, let spans, !spans(text).contains(where: { $0.upperBound > past }) { continue }
                return tight
            }
            return nil
        }
        var found = Set<Int>()
        for group in groups {
            guard going() else { return nil }
            for start in group.indices {
                let first = pieces[group[start]].text
                var length = first.count
                let alone = spans != nil && matches(first)
                var end = start + 1
                while end < group.count, end - start < joinRun {
                    length += 1 + pieces[group[end]].text.count
                    if length > joinLength { break }
                    // Caught already by the first piece alone: only a secret reaching past it joins the rest.
                    guard let tight = caught(group, start, end, past: alone ? first.count : nil) else { end += 1; continue }
                    // Only the shortest run: one starting further in that's caught too (or a piece caught on its own,
                    // already covered) is marked from there.
                    if caught(group, start + 1, end) == nil {
                        for at in start...end { found.insert(group[at]) }
                        // A long secret may run on past the shortest run that shows it (its last few characters in
                        // the next piece): every piece the secret reaches is marked.
                        if let spans {
                            var next = end + 1
                            while next < group.count, next - start < joinRun {
                                length += 1 + pieces[group[next]].text.count
                                if length > joinLength { break }
                                let run = joined(group, start, next, tight: tight)
                                guard spans(run.text).contains(where: { $0.overlaps(run.at[next - start]) }) else { break }
                                found.insert(group[next])
                                next += 1
                            }
                        }
                    }
                    break
                }
            }
        }
        return found
    }

    /// The text of a control's that counts as its piece: its value when it's told, or a static text's (a web page's
    /// span shows its text only there), never a password field's; else its title, else its description; one already
    /// hidden is passed over.
    static func pieceText(_ node: UINode) -> WritableKeyPath<UINode, String>? {
        if valueRoles.contains(node.role) || node.role == "AXStaticText", !isSecure(node), !node.value.isEmpty, node.value != hidden { return \.value }
        if !node.title.isEmpty, node.title != hidden { return \.title }
        if !node.label.isEmpty, node.label != hidden { return \.label }
        return nil
    }

    /// Every text of a control's that goes out (its value, title, description, help and placeholder, and so its
    /// name), hidden.
    static func hideAll(_ node: inout UINode) {
        for path in [\UINode.value, \.title, \.label, \.help, \.placeholder] where !node[keyPath: path].isEmpty {
            node[keyPath: path] = hidden
        }
    }

    /// `nodes` (every control read, by `order`, as read: before anything of them is redacted, so a piece holding part
    /// of a secret by itself still finds the rest beside it) with a secret only several show
    /// together (a card number as four fields of four digits) hidden in every piece of it, as `joinedSecrets` finds
    /// them: neighbours within a parent, or on one line. When the pieces can't be checked whole (too many, or `going`
    /// says time's up), only a piece that `matches` catches by itself is hidden: pieces that are a secret only
    /// together can't be told apart from ordinary short texts then. A control hidden this way has every
    /// text of its hidden (`hideAll`), not only its piece: the digits may be in its title as well as its value.
    /// A control with a text already hidden still counts by what else it shows. `hid`: something was.
    static func hideJoined(_ nodes: [UINode], matches: (String) -> Bool, spans: ((String) -> [Range<Int>])? = nil,
                           going: () -> Bool = { true }) -> (nodes: [UINode], hid: Bool) {
        var out = nodes
        let which = joinedHidden(nodes, matches: matches, spans: spans, going: going).hidden
        for index in which { hideAll(&out[index]) }
        return (out, !which.isEmpty)
    }

    /// Which of `nodes` (by index) `hideJoined` hides, and whether they were checked whole (else the fallback hid them).
    static func joinedHidden(_ nodes: [UINode], matches: (String) -> Bool, spans: ((String) -> [Range<Int>])? = nil,
                             going: () -> Bool = { true }) -> (hidden: Set<Int>, whole: Bool) {
        var pieces: [TextPiece] = []
        var owners: [Int] = []
        for (index, node) in nodes.enumerated() {
            guard !isSecure(node), let path = pieceText(node) else { continue }
            pieces.append(TextPiece(text: node[keyPath: path], parent: node.parent, order: node.sibling, frame: node.frame))
            owners.append(index)
        }
        let found: Set<Int>
        let joined = joinedSecrets(pieces, matches: matches, spans: spans, going: going)
        if let joined {
            found = joined
        } else {
            found = Set(pieces.indices.filter { matches(pieces[$0].text) })
        }
        return (Set(found.map { owners[$0] }), joined != nil)
    }

    /// The secrets a control shows whole in its own text (its value, title or description, never a password
    /// field's), each only the secret's part of the text (`SecretIndex.parts`), not the words around it.
    static func ownSecrets(_ node: UINode, secret: (String) -> Bool, parts: (String) -> [String]) -> [String] {
        guard !isSecure(node) else { return [] }
        return [node.value, node.title, node.label].filter { !$0.isEmpty && $0 != hidden && secret($0) }.flatMap(parts)
    }

    /// `own` (each control's `ownSecrets`, by order) given to it and to everything that holds it in `nodes` (by
    /// `parent`): a page's web area has the keyboard while a span of it is selected, so it's checked against the
    /// secrets it shows.
    static func guardedSecrets(_ nodes: [UINode], own: [Int: [String]]) -> [Int: [String]] {
        var out: [Int: [String]] = [:]
        for (order, parts) in own where !parts.isEmpty {
            var at = order
            var seen = Set<Int>()
            while at >= 0, at < nodes.count, seen.insert(at).inserted {
                out[at, default: []].append(contentsOf: parts)
                at = nodes[at].parent
            }
        }
        return out
    }

    /// Nothing of what has the keyboard (`focus`, the orders it was found at in its window's read) is told selected
    /// or copied, since it may be a piece of a secret the window shows only in pieces (`hidden`, from `joinedHidden`;
    /// `pieces`, their texts, in reading order): a card number in four fields of four digits, or four spans of a page,
    /// copied or selected a piece at a time, would be whole again. So: the control is one of the pieces; or it holds
    /// some (`around`: the pieces' ancestors, a page's web area) or wasn't found in the read, and what's selected in
    /// it (`selected`) is in them (`inPieces`). `pieces` are given only when the window's pieces were checked whole
    /// (`joinedHidden`'s `whole`). When the window wasn't read whole (`complete` false) or the control wasn't found,
    /// what's selected is refused only when it holds a secret by itself (`matches`, the redaction's own rules: a
    /// whole secret, a run of one, a code standing alone, a card number across separators): an ordinary word or
    /// digit isn't refused because some secret happens to contain it.
    /// `guarded` (from `guardedSecrets`): a control showing a secret whole by itself (a card number in one span of a
    /// page) and everything holding it, with the secret's parts. The same rule as the pieces: when what has the
    /// keyboard is one of them, or wasn't found, what's selected in it is refused when it's in a part (selecting a
    /// card number four digits at a time would show it whole); what isn't in the secret is selected as usual.
    static func focusInJoined(focus: Set<Int>, hidden: Set<Int>, around: Set<Int> = [], pieces: [String] = [],
                              guarded: [Int: [String]] = [:], complete: Bool,
                              selected: [String], matches: (String) -> Bool) -> Bool {
        if !focus.isDisjoint(with: hidden) { return true }
        let found = complete && !focus.isEmpty
        if !pieces.isEmpty, !found || !focus.isDisjoint(with: around), selected.contains(where: { inPieces($0, pieces) }) { return true }
        if !guarded.isEmpty {
            let parts = found ? Set(focus.flatMap { guarded[$0] ?? [] }) : Set(guarded.values.joined())
            if selected.contains(where: { text in parts.contains { inPieces(text, [$0]) } }) { return true }
        }
        if found { return false }
        return selected.contains(where: matches)
    }

    /// `text` (its separators left out) is in what `pieces` show one after another, or any word of it is in one of
    /// them (pieces shown in another order than they're read): a selection holding even a little of a secret shown
    /// in pieces.
    static func inPieces(_ text: String, _ pieces: [String]) -> Bool {
        func compact(_ text: String) -> String { String(text.filter { !SecretIndex.separator($0) }) }
        let whole = compact(text)
        guard !whole.isEmpty else { return false }
        let shown = pieces.map(compact).filter { !$0.isEmpty }
        if shown.joined().contains(whole) { return true }
        let words = text.split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
        return words.contains { word in shown.contains { $0.contains(word) } }
    }

    /// The same element (CFEqual: for Accessibility, the same control of the same app), or neither.
    static func same(_ a: AnyObject?, _ b: AnyObject?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case let (x?, y?): return CFEqual(x as CFTypeRef, y as CFTypeRef)
        default: return false
        }
    }

    /// Why an act can't go ahead on a window whose fingerprint is now `now`, or nil.
    static func changed(_ then: Fingerprint, _ now: Fingerprint) -> String? {
        if then.title != now.title { return "The window changed (its title is different now); look again with petal_ui." }
        if then.selection != now.selection { return "The window changed (something else is selected now); look again with petal_ui." }
        if then.focus != now.focus || !same(then.focused, now.focused) {
            return "The window changed (another control has the keyboard now); look again with petal_ui."
        }
        return nil
    }

    // MARK: Changes that don't matter

    /// An act about to go on a control of a window that changed since `petal_ui`, for telling a change that doesn't
    /// matter to it (the window moved, a chat's count went up, lines above pushed the control down) from one that does.
    struct Held {
        var action: String
        var role: String
        /// It's surely the control the AI chose: the same element, saying the same, with a name, and either the only
        /// one called that or in a row that still says what it said.
        var sure: Bool
        /// Its name says it deletes, trashes, closes or quits: never on a window that changed at all.
        var destructive: Bool
        /// What has the keyboard, then or now, is this very control.
        var typedIn = false
        /// type, going in at the cursor.
        var inserts = false
    }

    /// Controls whose press only chooses or shows something, so what has the keyboard elsewhere doesn't matter to it.
    static let choosing: Set<String> = ["AXRow", "AXTab", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXDisclosureTriangle"]

    /// Whether the act can go ahead although its window isn't as it was: nothing it depends on changed. What's
    /// selected must be the same, the title too but for a count or an "edited" mark, and what has the keyboard, unless the
    /// act has nothing to do with it.
    static func harmless(_ then: Fingerprint, _ now: Fingerprint, _ held: Held) -> Bool {
        guard held.sure, !held.destructive, then.selectionKnown, now.selectionKnown, then.selection == now.selection,
              sameTitle(window: then.title, now.title) else { return false }
        if same(then.focused, now.focused), then.held == now.held {
            // It only moved, or its caret did: that matters to what goes in at the cursor.
            return !held.inserts || then.focus == now.focus
        }
        guard !held.typedIn else { return false }
        switch held.action {
        // Never focus or typing: the person may be the one in the other field, and their keys would land in this one.
        case "scroll", "choose": return true
        case "press": return choosing.contains(held.role)
        default: return false
        }
    }

    /// The same window title but for a count before it ("(3) Team chat") or a mark that it's edited.
    static func sameTitle(window a: String, _ b: String) -> Bool {
        func plain(_ title: String) -> String {
            var text = Substring(title)
            for mark in ["• ", "● ", "* "] where text.hasPrefix(mark) { text = text.dropFirst(mark.count) }
            if text.first == "(", let end = text.firstIndex(of: ")"), text.index(after: end) < text.endIndex {
                let inside = text[text.index(after: text.startIndex)..<end]
                // A count, not a year: "(3)", "(99+)", "(1,204)".
                if !inside.isEmpty, inside.count <= 6, inside.allSatisfy({ $0.isNumber || $0 == "+" || $0 == "." || $0 == "," }),
                   inside.count != 4 || !inside.allSatisfy(\.isNumber) {
                    text = text[text.index(after: end)...]
                }
            }
            for mark in [" — Edited", " - Edited"] where text.hasSuffix(mark) { text = text.dropLast(mark.count) }
            return tidy(String(text))
        }
        let x = plain(a), y = plain(b)
        return a == b || (!x.isEmpty && x == y)
    }

    /// Any word of a control's name deletes, trashes, closes, quits or the like, in the languages Petal's people
    /// use most.
    static func destructive(name: String) -> Bool {
        let folded = words(fold(name))
        return folded.contains { destructiveWords.contains($0) || destructiveFolded.contains($0) }
    }
    private static let destructiveFolded: Set<String> = Set(["sil", "kaldır", "kapat", "çık", "boşalt", "löschen", "entfernen", "schließen", "beenden",
                                                             "supprimer", "fermer", "quitter", "eliminar", "borrar", "cerrar", "elimina", "chiudi",
                                                             "clear", "reset", "uninstall", "leave", "archive", "unsubscribe", "cancel"].map(fold))

    // MARK: Has the control changed?

    /// What a control means, as `petal_ui` saw it: what it is, what it says, and a switch's state. The same button may
    /// mean the opposite a moment later (Mute becomes Unmute when the person mutes by keyboard while asked), so this
    /// is read again right before acting, and any change refuses the act. Kept by Petal, never told to the AI.
    struct Meaning: Equatable {
        var role = ""
        var subrole = ""
        var title = ""
        var label = ""
        /// A checkbox's, radio button's, switch's or toggle's value ("1", "0", "2"); empty for every other control.
        var state = ""
    }

    static func checkboxChange(from old: Meaning, to new: Meaning) -> String? {
        var expected = old
        expected.state = new.state
        guard old.role == "AXCheckBox", old.state != new.state, expected == new else { return nil }
        return ["0": "off", "1": "on", "2": "mixed"][new.state]
    }

    /// A control that is on or off: a checkbox, radio button, switch or toggle (its value is its state).
    static func isToggle(role: String, subrole: String) -> Bool {
        ["AXCheckBox", "AXRadioButton"].contains(role) || ["AXSwitch", "AXToggle"].contains(subrole)
    }

    /// The meaning as kept: each text tidied and cut to 200 characters (as Reader cuts them), the state only for a toggle.
    static func meaning(role: String, subrole: String, title: String, label: String, value: String = "") -> Meaning {
        func clean(_ text: String) -> String { String(tidy(text).prefix(200)) }
        return Meaning(role: role, subrole: subrole, title: clean(title), label: clean(label),
                       state: isToggle(role: role, subrole: subrole) ? clean(value) : "")
    }

    /// Why an act can't go ahead on a control that meant `then` and means `now`, or nil. `secret`: a text holding one
    /// of the vault's secrets, which the reason never repeats.
    static func changed(_ then: Meaning, _ now: Meaning, secret: (String) -> Bool = { _ in false }) -> String? {
        guard then != now else { return nil }
        let look = "; look again with petal_ui."
        if then.role != now.role || then.subrole != now.subrole {
            return "That control changed (it's a \(kind(UINode(role: now.role, subrole: now.subrole))) now)" + look
        }
        if then.title != now.title || then.label != now.label {
            let said = name(UINode(role: now.role, title: now.title, label: now.label))
            if said.isEmpty { return "That control changed (it has no name now)" + look }
            return "That control changed (it now says \(secret(said) ? hidden : said))" + look
        }
        let state = now.state == "1" ? "on" : now.state == "0" ? "off" : now.state == "2" ? "mixed" : truncate(now.state, 40)
        return "That control changed (it's \(state.isEmpty ? "different" : state) now)" + look
    }

    // MARK: Menus

    /// "File > Export…" (or ›, or →) as ["File", "Export…"].
    static func menuPath(_ text: String) -> [String] {
        var parts = [text]
        for separator in [">", "›", "→"] { parts = parts.flatMap { $0.components(separatedBy: separator) } }
        return parts.map(tidy).filter { !$0.isEmpty }
    }

    /// A menu path as petal_act tells it ("File › Export…"). A menu's titles are its app's own text (the Window menu
    /// lists every window by its title), so each goes through `shown`, the vault's redaction, before it's told.
    static func menuShown(_ walked: [String], shown: (String) -> String) -> String {
        walked.filter { !$0.isEmpty }.map(shown).joined(separator: " › ")
    }

    /// Why there's no menu called `asked` (the AI's own word for it), with the menus there are, each through `shown`.
    static func noMenu(_ asked: String, menus: [String], shown: (String) -> String) -> String {
        "There's no “\(asked)” menu. The menus are: \(menus.filter { !$0.isEmpty }.map(shown).joined(separator: ", "))."
    }

    /// Why the menu at `walked` has no item called `asked`, with up to 30 of the items it has, each through `shown`.
    static func noMenuItem(_ asked: String, in walked: [String], items: [String], shown: (String) -> String) -> String {
        let names = items.filter { !$0.isEmpty }.prefix(30).map(shown)
        return "There's no “\(asked)” in \(menuShown(walked, shown: shown)). It has: \(names.joined(separator: ", "))."
    }

    /// A menu item's title matches what was asked: case aside, "..." the same as "…", and a trailing "…" optional.
    static func sameTitle(_ a: String, _ b: String) -> Bool {
        func plain(_ s: String) -> String {
            var t = tidy(s).lowercased().replacingOccurrences(of: "...", with: "…")
            while t.hasSuffix("…") { t.removeLast() }
            return t.trimmingCharacters(in: .whitespaces)
        }
        let x = plain(a), y = plain(b)
        return !x.isEmpty && x == y
    }

    // MARK: Keys

    struct Key: Equatable {
        var code: UInt16
        var flags: CGEventFlags
        var character: String?     // what it types, for a key that types something
        var label: String          // "⌘S"

        static func == (a: Key, b: Key) -> Bool { a.code == b.code && a.flags.rawValue == b.flags.rawValue && a.character == b.character }

        var command: Bool { flags.contains(.maskCommand) }
        /// Accessibility's menu-item modifiers for this key: shift 1, option 2, control 4, and 8 for no ⌘.
        var menuModifiers: Int {
            (flags.contains(.maskShift) ? 1 : 0) | (flags.contains(.maskAlternate) ? 2 : 0)
                | (flags.contains(.maskControl) ? 4 : 0) | (command ? 0 : 8)
        }
    }

    /// Virtual key codes (ANSI layout); what a letter types is sent along, so other layouts get the right one.
    static let codes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
        "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
        "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
    ]
    static let named: [String: (code: UInt16, label: String)] = [
        "return": (36, "↩"), "enter": (36, "↩"), "tab": (48, "⇥"), "space": (49, " Space"), "delete": (51, "⌫"),
        "backspace": (51, "⌫"), "escape": (53, "⎋"), "esc": (53, "⎋"), "forwarddelete": (117, "⌦"), "home": (115, "↖"),
        "end": (119, "↘"), "pageup": (116, "⇞"), "pagedown": (121, "⇟"), "left": (123, "←"), "right": (124, "→"),
        "down": (125, "↓"), "up": (126, "↑"), "f1": (122, "F1"), "f2": (120, "F2"), "f3": (99, "F3"), "f4": (118, "F4"),
        "f5": (96, "F5"), "f6": (97, "F6"), "f7": (98, "F7"), "f8": (100, "F8"), "f9": (101, "F9"), "f10": (109, "F10"),
        "f11": (103, "F11"), "f12": (111, "F12"),
    ]
    static let modifiers: [String: (flag: CGEventFlags, label: String)] = [
        "cmd": (.maskCommand, "⌘"), "command": (.maskCommand, "⌘"), "⌘": (.maskCommand, "⌘"),
        "shift": (.maskShift, "⇧"), "⇧": (.maskShift, "⇧"),
        "opt": (.maskAlternate, "⌥"), "option": (.maskAlternate, "⌥"), "alt": (.maskAlternate, "⌥"), "⌥": (.maskAlternate, "⌥"),
        "ctrl": (.maskControl, "⌃"), "control": (.maskControl, "⌃"), "⌃": (.maskControl, "⌃"),
        "fn": (.maskSecondaryFn, "fn"),
    ]

    /// "cmd-shift-s", "cmd+s", "⌘S", "return", "escape": nil when it isn't one key with modifiers.
    static func parseKey(_ text: String) -> Key? {
        var rest = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !rest.isEmpty else { return nil }
        var flags: CGEventFlags = []
        var label = ""
        // Symbols run together: ⌘⇧S.
        while let first = rest.first, ["⌘", "⇧", "⌥", "⌃"].contains(first), rest.count > 1 {
            let mod = modifiers[String(first)]!
            if !flags.contains(mod.flag) { flags.insert(mod.flag) }
            rest.removeFirst()
        }
        var parts: [String]
        if rest.count == 1 { parts = [rest] }
        else {
            let separator: Character = rest.contains("+") ? "+" : "-"
            parts = rest.split(separator: separator, omittingEmptySubsequences: false).map(String.init)
            // "cmd--" and "cmd++": the key is the separator itself.
            if parts.count >= 2, parts.last == "", parts[parts.count - 2] == "" { parts.removeLast(2); parts.append(String(separator)) }
            if parts.last == "" { return nil }
        }
        guard let key = parts.last else { return nil }
        for part in parts.dropLast() {
            guard let mod = modifiers[part.trimmingCharacters(in: .whitespaces)] else { return nil }
            flags.insert(mod.flag)
        }
        for (name, mod) in [("⌃", CGEventFlags.maskControl), ("⌥", .maskAlternate), ("⇧", .maskShift), ("⌘", .maskCommand)] where flags.contains(mod) {
            label += name
        }
        if flags.contains(.maskSecondaryFn) { label = "fn " + label }
        let trimmed = key.trimmingCharacters(in: .whitespaces)
        if let named = named[trimmed.replacingOccurrences(of: " ", with: "")] {
            return Key(code: named.code, flags: flags, character: nil, label: label + named.label)
        }
        if let code = codes[trimmed] {
            return Key(code: code, flags: flags, character: trimmed, label: label + trimmed.uppercased())
        }
        return nil
    }

    // MARK: Words

    /// What the fake cursor's chip says while it does it: "Pressing Export", "Typing in Search".
    static func caption(_ action: String, name: String, kind: String, key: String = "") -> String {
        let thing = name.isEmpty ? "the \(kind)" : name
        switch action {
        case "press": return "Pressing \(thing)"
        case "choose": return "Choosing in \(thing)"
        case "type": return "Typing in \(thing)"
        case "focus": return "Going to \(thing)"
        case "scroll": return "Scrolling \(thing)"
        case "menu": return "Choosing \(thing)"
        case "key": return "Pressing \(key)"
        default: return action.capitalized
        }
    }
}

// MARK: - Reading that must be whole

extension UIMap {
    /// `build`, done again while `generation` moved on under it (something it depends on changed meanwhile), at most
    /// `attempts` times: the value and the generation it holds for, or nil when it never settled. The vault's index
    /// and what's redacted with it use this, so a secret Petal starts typing while either is made is never missed.
    static func settled<T>(attempts: Int = 3, generation: () -> Int, _ build: () -> T) -> (value: T, generation: Int)? {
        for _ in 0..<max(1, attempts) {
            let before = generation()
            let value = build()
            if generation() == before { return (value, before) }
        }
        return nil
    }

    /// What asking an element for its children through Accessibility said.
    enum ChildRead: Equatable {
        case children(Int)
        /// It has none (the attribute isn't there or holds nothing).
        case none
        /// The element went away meanwhile: nothing of it shows any more.
        case gone
        /// The app didn't answer (busy, or an error): what's under it is unknown.
        case unreadable
    }

    /// An AXError's raw value (and how many children came back) as a ChildRead: 0 success, -25202 invalid element,
    /// -25205 attribute unsupported, -25212 no value, -25208 not implemented; anything else (-25204 cannot complete,
    /// -25200 failure, …) is unreadable.
    static func childRead(error: Int32, count: Int) -> ChildRead {
        switch error {
        case 0: return count > 0 ? .children(count) : .none
        case -25205, -25212, -25208: return .none
        case -25202: return .gone
        default: return .unreadable
        }
    }

    /// Roles that hold other things and draw no text of their own (their title or description isn't in the picture;
    /// what's under them is read). Every other role may show text: labels, fields, buttons, links, cells, rows, menu
    /// items, tabs, and roles Petal doesn't know.
    static let silentRoles: Set<String> = ["AXApplication", "AXWindow", "AXGroup", "AXScrollArea", "AXScrollBar", "AXSplitGroup",
                                           "AXSplitter", "AXWebArea", "AXList", "AXOutline", "AXTable", "AXBrowser", "AXColumn",
                                           "AXTabGroup", "AXRadioGroup", "AXToolbar", "AXLayoutArea", "AXGrowArea", "AXMatte",
                                           "AXRuler", "AXDrawer", "AXSheet", "AXImage"]

    /// Reading an attribute failed (an AXError's raw value), rather than saying there's nothing there: anything but
    /// 0 success, -25212 no value, -25205 attribute unsupported and -25208 not implemented.
    static func readFailed(_ error: Int32) -> Bool { ![0, -25212, -25205, -25208].contains(error) }

    /// Whether an element may show text a picture's check couldn't read: one that may show text (any role but
    /// `silentRoles`, or one whose role couldn't be read, `roleError`) with any of its texts (title, description,
    /// help, placeholder, value: `errors`) failing to read. Then it's covered as if it held a secret, or, with nothing
    /// around it that has bounds, the window isn't read whole.
    static func textUnread(role: String, roleError: Int32 = 0, errors: [Int32]) -> Bool {
        (!silentRoles.contains(role) || readFailed(roleError)) && errors.contains(where: readFailed)
    }

    /// Whether a scan that must see a whole window (what a picture would show) saw all that's under an element: not
    /// when its children couldn't be read, nor when it has children past the deepest the scan goes.
    static func covered(_ read: ChildRead, depth: Int, maxDepth: Int) -> Bool {
        switch read {
        case .unreadable: return false
        case .children: return depth < maxDepth
        case .none, .gone: return true
        }
    }
}

// MARK: - A window's words

extension UIMap {
    /// What petal_look's words may tell of a control (its value, title, description, help and placeholder), as
    /// `redact` decides, but a text holding a vault secret loses only the secret's part (`redacted`, the vault's
    /// `SecretIndex.redacted`), so a page with a key in one sentence still reads; a text the vault still finds a
    /// secret in once that's done is hidden whole.
    static func redactWords(_ node: UINode, filled: Bool = false, secret: (String) -> Bool, redacted: (String) -> String) -> UINode {
        var out = node
        if filled { hideAll(&out) }
        if isSecure(node) { out.value = "" }
        else if looksSecret(node), !node.value.isEmpty { out.value = hidden }
        for path in [\UINode.title, \.label, \.help, \.placeholder, \.value] where !out[keyPath: path].isEmpty && out[keyPath: path] != hidden {
            let clean = redacted(out[keyPath: path])
            out[keyPath: path] = secret(clean) ? hidden : clean
        }
        return out
    }
}

/// The words a window shows, for petal_look's `text`: a page, a document or a thread in reading order, made from what
/// Accessibility read of it (`UINode`s in reading order, each already through the vault's redaction). In a web page
/// (a browser's or a web view's), only the page, never the browser's own toolbar. A password field gives nothing.
/// Pure, so `macos/checks/run.sh` checks it.
enum WindowText {
    /// The most one answer tells: about 12,000 characters, the rest in further parts.
    static let cap = 12_000
    /// The most of a window's words read at once (under what the vault's index searches whole, `SecretIndex.limit`).
    static let most = 800_000
    /// The most of one control's own text that's kept (a document in one text area).
    static let pieceCap = 200_000
    /// Fields whose value is the text (what's typed, or a document's body).
    static let fields: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]
    /// Roles whose own name is told when nothing inside them said anything (a link or button whose words are its
    /// title, a heading with no text under it).
    static let named: Set<String> = ["AXLink", "AXButton", "AXHeading", "AXCell", "AXMenuButton", "AXPopUpButton", "AXCheckBox",
                                     "AXRadioButton", "AXTab", "AXDisclosureTriangle", "AXMenuItem", "AXToolbarButton"]
    /// Roles that run on inside a line of text (a link in a sentence): a piece in one belongs to the block around it.
    /// Anything else is a block of its own (a paragraph, a heading, a button, a cell).
    static let inline: Set<String> = ["AXLink", "AXStaticText"]

    /// One line of a window's words and the pieces it was made from (their indices in the nodes given).
    struct Line: Equatable {
        var text: String
        var nodes: [Int]
    }

    /// The window's lines as text (`sourced`).
    static func lines(_ nodes: [UINode]) -> [String] { sourced(nodes).map(\.text) }

    /// The window's lines: each piece of text in reading order, the pieces of one block (a paragraph with links in
    /// it) on one line, a heading's line starting "# ", a field's text on lines of its own. A line the same as the one
    /// before it is told once (its pieces counted with that one). Each line keeps which pieces made it.
    static func sourced(_ nodes: [UINode]) -> [Line] {
        let webOnly = nodes.contains(where: \.web)
        var index: [Int: Int] = [:]
        for (at, node) in nodes.enumerated() { index[node.order] = at }
        func parent(_ at: Int) -> Int? { index[nodes[at].parent] }
        // Each node's own text (static text, a field's value), before its name is considered.
        func own(_ node: UINode) -> String {
            if UIMap.isSecure(node) || (webOnly && !node.web) { return "" }
            if node.role == "AXStaticText" { return node.value.isEmpty ? node.title : node.value }
            if fields.contains(node.role) { return node.value }
            return ""
        }
        var texts = nodes.map { String(own($0).prefix(pieceCap)) }
        // Whether anything inside a node says something: bottom up, children come after their parent.
        var inside = [Bool](repeating: false, count: nodes.count)
        for at in nodes.indices.reversed() {
            if !UIMap.tidy(texts[at]).isEmpty || inside[at], let up = parent(at) { inside[up] = true }
        }
        // Children first, so a cell holding a button that says its name doesn't say its own too.
        for at in nodes.indices.reversed() where texts[at].isEmpty && !inside[at] && named.contains(nodes[at].role) && !(webOnly && !nodes[at].web) {
            texts[at] = UIMap.name(nodes[at])
            // Its name says it for whatever holds it too.
            if !texts[at].isEmpty {
                var up = parent(at)
                while let u = up, !inside[u] { inside[u] = true; up = parent(u) }
            }
        }
        // In a heading, and which block each node's line belongs to (itself, or for an inline one its holder's).
        var heading = [Bool](repeating: false, count: nodes.count)
        var block = [Int](repeating: -1, count: nodes.count)
        for at in nodes.indices {
            let up = parent(at)
            heading[at] = nodes[at].role == "AXHeading" || (up.map { heading[$0] } ?? false)
            block[at] = inline.contains(nodes[at].role) ? (up.map { block[$0] } ?? -1) : at
        }
        var lines: [Line] = []
        var line = ""
        var from: [Int] = []
        var lineBlock: Int?
        var lineHeading = false
        func flush() {
            let clean = tidyLine(line)
            let pieces = from
            line = ""
            from = []
            lineBlock = nil
            guard !clean.isEmpty else { return }
            let said = lineHeading ? "# " + clean : clean
            if lines.last?.text == said {
                lines[lines.count - 1].nodes += pieces.filter { !lines[lines.count - 1].nodes.contains($0) }
            } else {
                lines.append(Line(text: said, nodes: pieces))
            }
        }
        for at in nodes.indices {
            let text = texts[at]
            guard !UIMap.tidy(text).isEmpty else { continue }
            if fields.contains(nodes[at].role) {
                // A field's text stands alone, its own line breaks kept.
                flush()
                lineHeading = false
                for part in text.components(separatedBy: .newlines) {
                    line = part
                    from = [at]
                    flush()
                }
                continue
            }
            if lineBlock != block[at] || lineHeading != heading[at] { flush() }
            lineBlock = block[at]
            lineHeading = heading[at]
            // A line break in a piece starts a new line.
            let parts = text.components(separatedBy: .newlines)
            for (n, part) in parts.enumerated() {
                if n > 0 { let keep = lineBlock; flush(); lineBlock = keep }
                line = join(line, part)
                if !from.contains(at) { from.append(at) }
            }
        }
        flush()
        return lines
    }

    /// Two pieces of one line, as a page spaces them: none added where one already ends or the next starts with a
    /// space, or the next is punctuation.
    static func join(_ a: String, _ b: String) -> String {
        guard let last = a.last, let first = b.first else { return a + b }
        if last.isWhitespace || first.isWhitespace || ".,;:!?)]}%".contains(first) || "([{".contains(last) { return a + b }
        return a + " " + b
    }

    /// A line with its runs of spaces made one and its ends trimmed.
    static func tidyLine(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    /// Lines longer than `cap` cut into pieces of at most `cap` characters, each keeping the line's pieces.
    static func chunked(_ lines: [Line], cap: Int = cap) -> [Line] {
        guard cap > 0 else { return lines }
        return lines.flatMap { line -> [Line] in
            guard line.text.count > cap else { return [line] }
            var out: [Line] = []
            var rest = Substring(line.text)
            while !rest.isEmpty {
                out.append(Line(text: String(rest.prefix(cap)), nodes: line.nodes))
                rest = rest.dropFirst(cap)
            }
            return out
        }
    }

    /// `lines` (none longer than `cap`: `chunked`) in parts of whole lines, each at most `cap` characters joined by
    /// line breaks: the range of lines of each part.
    static func parts(_ lines: [Line], cap: Int = cap) -> [Range<Int>] {
        var out: [Range<Int>] = []
        var start = 0, size = 0
        for (at, line) in lines.enumerated() {
            let adds = line.text.count + (at > start ? 1 : 0)
            if at > start, size + adds > cap {
                out.append(start..<at)
                start = at
                size = line.text.count
            } else {
                size += adds
            }
        }
        if start < lines.count { out.append(start..<lines.count) }
        return out
    }

    /// Part `part` (1 is the first) of `lines`: its lines, its number, how many parts there are, and how many
    /// characters come after it.
    static func page(_ lines: [Line], part: Int, cap: Int = cap) -> (lines: Range<Int>, part: Int, parts: Int, left: Int) {
        let all = parts(lines, cap: cap)
        guard !all.isEmpty else { return (0..<0, 1, 0, 0) }
        let at = min(max(part, 1), all.count)
        let left = all[at...].reduce(0) { sum, range in sum + lines[range].reduce(0) { $0 + $1.text.count + 1 } - 1 }
        return (all[at - 1], at, all.count, left)
    }

    /// What petal_look's text tells: part `part` of the window's words, or with `find` the passages around a word.
    /// `text` nil: Petal couldn't finish checking what it would tell for a secret shown in pieces (`unchecked`).
    struct Told: Equatable {
        var text: String?
        var part = 1
        var parts = 0
        var left = 0
        var found = 0
        var findLeft = 0
        /// Something was hidden as a secret shown in pieces in what's told, the window's own scan having missed it.
        var hid = false
        /// The words were more than `most` and only their start was read.
        var cut = false
        var unchecked: Bool { text == nil }
    }

    /// The part (or the passages) told of a window's words, checked whole before it goes: `shown` is every element
    /// read, through the vault's redaction; `raw` the same elements as read (by index). However far the window's own
    /// scan for a secret shown only in pieces got (a long page runs out of its time), the pieces of exactly what's
    /// told are checked together (`UIMap.joinedHidden`), each one holding part of a secret hidden whole, and the part
    /// made again until nothing new is hidden; each line and the whole through `redact` again. If even that can't be
    /// finished (`going` says time's up), nothing is told (`text` nil).
    static func told(shown: [UINode], raw: [UINode], part: Int, find: String, cap: Int = cap, most: Int = most,
                     redact: (String) -> String, matches: (String) -> Bool, spans: ((String) -> [Range<Int>])? = nil,
                     going: () -> Bool = { true }) -> Told {
        var shown = shown
        var hidden = Set<Int>()
        var told = Told()
        for _ in 0..<4 {
            var lines: [Line] = []
            var size = 0
            told.cut = false
            for line in sourced(shown) {
                if size + line.text.count > most { told.cut = true; break }
                lines.append(Line(text: redact(line.text), nodes: line.nodes))
                size += line.text.count + 1
            }
            lines = chunked(lines, cap: cap)
            // The lines told: a part, or the passages around a word.
            var chosen: [[Line]] = []
            if find.isEmpty {
                let page = page(lines, part: part, cap: cap)
                (told.part, told.parts, told.left) = (page.part, page.parts, page.left)
                chosen = [Array(lines[page.lines])]
            } else {
                let found = passages(find, in: lines.map(\.text), cap: cap)
                (told.found, told.findLeft) = (found.found, found.left)
                chosen = found.spans.map { Array(lines[$0]) }
            }
            let nodes = Array(Set(chosen.flatMap { $0.flatMap(\.nodes) })).sorted()
            let check = UIMap.joinedHidden(nodes.map { raw[$0] }, matches: matches, spans: spans, going: going)
            guard check.whole else { return Told(part: told.part, parts: told.parts) }
            let fresh = Set(check.hidden.map { nodes[$0] }).subtracting(hidden)
            if fresh.isEmpty {
                let text = chosen.map { $0.map(\.text).joined(separator: "\n") }.joined(separator: "\n…\n")
                told.text = redact(text)
                return told
            }
            // Hidden in every text of theirs, and the part made again from that.
            for index in fresh { UIMap.hideAll(&shown[index]) }
            hidden.formUnion(fresh)
            told.hid = true
        }
        return Told(part: told.part, parts: told.parts)
    }

    /// The passages around `word` (case and accents aside): each line that has it with `around` lines before and after,
    /// passages that touch made one, apart by "…"; at most `cap` characters, and how many passages there were and
    /// how many didn't fit.
    static func find(_ word: String, in lines: [String], around: Int = 1, cap: Int = cap) -> (text: String, found: Int, left: Int) {
        let found = passages(word, in: lines, around: around, cap: cap)
        return (found.spans.map { lines[$0].joined(separator: "\n") }.joined(separator: "\n…\n"), found.found, found.left)
    }

    /// The same as ranges of lines (a passage longer than `cap` is its first lines that fit, at least one).
    static func passages(_ word: String, in lines: [String], around: Int = 1, cap: Int = cap) -> (spans: [ClosedRange<Int>], found: Int, left: Int) {
        let wanted = UIMap.tidy(word)
        guard !wanted.isEmpty else { return ([], 0, 0) }
        let hits = lines.indices.filter { lines[$0].range(of: wanted, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        var spans: [ClosedRange<Int>] = []
        for hit in hits {
            let span = max(0, hit - around)...min(lines.count - 1, hit + around)
            if let last = spans.last, span.lowerBound <= last.upperBound + 1 {
                spans[spans.count - 1] = last.lowerBound...max(last.upperBound, span.upperBound)
            } else {
                spans.append(span)
            }
        }
        var told: [ClosedRange<Int>] = []
        var size = 0
        for span in spans {
            // A passage too long by itself: its first lines that fit (one at least, never more than `cap` in all).
            var end = span.lowerBound
            var length = lines[end].count
            while end < span.upperBound, length + 1 + lines[end + 1].count <= cap { end += 1; length += 1 + lines[end].count }
            if size + length > cap, !told.isEmpty { break }
            told.append(span.lowerBound...end)
            size += length + 3
        }
        return (told, spans.count, spans.count - told.count)
    }

}
