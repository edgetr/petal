import CoreGraphics
import Foundation

/// A window as text for an AI that can't see it: everything Accessibility read, in reading order, with an id on what
/// can be used (`[e3] text field "Email" = "ada@example.com"`). Headings start with #; a row says what's in it; a
/// control with no name of its own is called by the words beside it; sheets, pages and open menus are marked, their
/// contents a step in. Made from nodes already through the vault's redaction, and the whole text goes through it once
/// more. Pure, so `macos/checks/run.sh` checks it.
struct UIOutline {
    struct Wait {
        let phrase: String
        let gone: Bool
        let seconds: Double

        init?(_ args: [String: Any]) {
            guard (args["waitFor"] == nil) != (args["waitGone"] == nil),
                  let text = (args["waitFor"] ?? args["waitGone"]) as? String, !UIMap.tidy(text).isEmpty else { return nil }
            phrase = UIMap.tidy(text)
            gone = args["waitGone"] != nil
            seconds = min(30, max(0, (args["timeout"] as? NSNumber)?.doubleValue ?? 10))
        }

        func matches(_ outline: UIOutline, partial: Bool) -> Bool {
            let present = outline.marked.lowercased().contains(phrase.lowercased())
            return gone ? !partial && outline.left.isEmpty && !present : present
        }
    }

    /// One control told, by its id's place in `controls` ("e1" is the first).
    struct Control: Equatable {
        /// Its node's order.
        var order: Int
        /// What it's called in the text: its own name, else what's in it, else the words beside it; empty when none.
        var name: String
        /// No other control of the window is called the same and of the same kind.
        var alone = true
        var dialogButton = false
    }

    /// The text, with `mark` where each control's id goes (`numbered`).
    var marked = ""
    var controls: [Control] = []
    /// What was left out, in a sentence; empty when nothing was.
    var left = ""
    /// Every element something is told of, by order: what's checked by itself for a secret shown in pieces.
    var told: Set<Int> = []

    /// A private character, taken out of every text first. The ids go in after the vault's redaction, so one never looks like a saved code.
    static let mark = "\u{10F8FF}"
    /// The text with its ids, the first `first`.
    func numbered(from first: Int) -> String {
        let parts = marked.components(separatedBy: Self.mark)
        return parts.dropFirst().enumerated().reduce(into: parts[0]) { $0 += "[e\(first + $1.offset)] " + $1.element }
    }
    var text: String { numbered(from: 1) }

    /// Use the final redacted lines and the very same ids as the full view.
    func dialogActions(from first: Int) -> String {
        guard controls.contains(where: \.dialogButton) else { return "" }
        let lines = marked.components(separatedBy: Self.mark).dropFirst()
        guard lines.count == controls.count else { return "" }
        return zip(controls, lines).enumerated().compactMap { index, pair in
            guard pair.0.dialogButton, let line = pair.1.split(separator: "\n", omittingEmptySubsequences: false).first,
                  !line.isEmpty else { return nil }
            return "[e\(first + index)] \(line)"
        }.joined(separator: "\n")
    }

    /// The most of the window's own words told, and the most its controls' lines may come to, in characters.
    static let textCap = 12_000
    static let controlsCap = 30_000
    /// The most of one row, text or field told.
    static let pieceCap = 600
    static let nameCap = 160

    /// Roles whose words are what's in them, when they have no name of their own.
    static let holders: Set<String> = ["AXRow", "AXCell", "AXGroup", "AXLink", "AXButton", "AXTab", "AXMenuItem", "AXImage", "AXUnknown", "AXGenericElement"]
    /// Native and browser dialogs, including Chromium’s HTML dialog role.
    static let dialogs: Set<String> = ["AXDialog", "AXSystemDialog", "AXAlertDialog", "AXApplicationDialog", "AXApplicationAlertDialog"]
    var disabledDialogAction = false

    /// What holds other things and is worth saying, as its line says it.
    static let marks: [String: String] = ["AXSheet": "sheet", "AXPopover": "popover", "AXMenu": "open menu", "AXToolbar": "toolbar", "AXWebArea": "page",
                                          "AXDrawer": "drawer"]
    /// Things one of many in a list: what's done to a control in one depends on which one it is.
    static let listed: Set<String> = ["AXRow", "AXCell"]
    static let lists: Set<String> = ["AXList", "AXTable", "AXOutline", "AXGrid", "AXBrowser", "AXCollection"]

    /// The same row but for a size or a percentage that counts on, or a time that passes ("12.4 MB of 300 MB", "2 min
    /// ago"): its first words are the same, and so is all else. Never a bare number, which may be what tells two rows
    /// apart (an invoice's).
    static func counting(_ then: [String], _ now: [String]) -> Bool {
        guard then.count == now.count, then.count > 1, then[0] == now[0] else { return false }
        let size = #"\d+([.,]\d+)?\s?(%|[KMGT]?B\b)"#
        let time = #"\d+([.,]\d+)?\s?(s|secs?|seconds?|m|mins?|minutes?|h|hrs?|hours?|sn|saniye|dk|dakika|sa|saat)\b"#
        func still(_ text: String) -> String {
            let sized = text.replacingOccurrences(of: size, with: "#", options: [.regularExpression, .caseInsensitive])
            guard text.range(of: #"\b(ago|left|remaining|önce|kaldı)\b"#, options: [.regularExpression, .caseInsensitive]) != nil else { return sized }
            return sized.replacingOccurrences(of: time, with: "#", options: [.regularExpression, .caseInsensitive])
        }
        return zip(then, now).allSatisfy { $0 == $1 || still($0) == still($1) }
    }

    /// A row's evidence changed only by what one of its fields now holds (`typed`).
    static func onlyTyped(_ then: [String], _ now: [String], _ typed: String) -> Bool {
        if then == now { return true }
        return now.indices.contains { at in
            guard now[at] == typed else { return false }
            var rest = now, before = then
            rest.remove(at: at)
            if rest == before { return true }
            guard before.count == now.count else { return false }
            before.remove(at: at)
            return rest == before
        }
    }

    /// `nodes`: every element read, in reading order (`order` is its place), redacted. `rows`: for a list showing only
    /// some of its rows, how many it has in all, by the list's order. `redact`: the vault's. `words` false: the window's
    /// words couldn't be checked for secrets shown in pieces, so only the controls are told, one with no name of its own
    /// by nothing but what kind of thing the words beside it say it is (`UIMap.sort`).
    static func make(_ nodes: [UINode], window: CGRect, title: String = "", find: String = "", alternatives: [String] = [], rows: [Int: Int] = [:],
                     cap: Int = UIMap.cap, words: Bool = true, redact: (String) -> String = { $0 }) -> UIOutline {
        let tree = Tree(nodes)
        var maker = Maker(tree: tree, window: window, title: UIMap.tidy(title), find: UIMap.tidy(find).lowercased(), alternatives: alternatives.map { UIMap.tidy($0).lowercased() }.filter { !$0.isEmpty }, rows: rows, wordy: words)
        return maker.make(cap: cap, redact: redact)
    }

    /// The nodes with what's in what. A node's place in `nodes` is its order.
    struct Tree {
        let nodes: [UINode]
        private(set) var children: [[Int]]
        private(set) var tops: [Int] = []

        init(_ nodes: [UINode]) {
            self.nodes = nodes
            children = Array(repeating: [], count: nodes.count)
            for at in nodes.indices {
                let up = nodes[at].parent
                if up >= 0, up < at { children[up].append(at) } else { tops.append(at) }
            }
        }

        func up(_ at: Int) -> Int? { nodes[at].parent >= 0 && nodes[at].parent < at ? nodes[at].parent : nil }

        /// What a node shows of its own as words: a static text's, or an image's description.
        func words(_ at: Int) -> String {
            let node = nodes[at]
            switch node.role {
            case "AXStaticText": return UIMap.tidy([node.value, node.title, node.label].first { !$0.isEmpty } ?? "")
            case "AXHeading": return children[at].isEmpty ? UIMap.name(node) : ""
            default: return ""
            }
        }

        /// The words of everything in `at`, piece by piece; a field's text when nothing else says anything (a file's name in
        /// a list is one), then a picture's description.
        func contents(_ at: Int, most: Int = 24) -> [String] {
            var texts: [String] = [], fields: [String] = [], pictures: [String] = []
            var stack = Array(children[at].reversed())
            while let next = stack.popLast(), texts.count < most {
                let node = nodes[next]
                let said = words(next)
                if !said.isEmpty { if texts.last != said { texts.append(said) } }
                else if UIMap.isText(node), !UIMap.isSecure(node), !node.value.isEmpty { fields.append(UIMap.tidy(node.value)) }
                else if node.role == "AXImage", !UIMap.name(node).isEmpty { pictures.append(UIMap.name(node)) }
                else if node.role == "AXLink", !UIMap.name(node).isEmpty { texts.append(UIMap.name(node)) }
                stack.append(contentsOf: children[next].reversed())
            }
            return !texts.isEmpty ? texts : !fields.isEmpty ? fields : pictures
        }

        /// What tells one row from another, whatever it's called by: every word, field, box and button in it. Only for
        /// comparing a row with itself a moment later, never told.
        func evidence(_ at: Int) -> [String] {
            var out: [String] = []
            for next in [at] + inside(at) {
                let node = nodes[next]
                if UIMap.isSecure(node) { continue }
                let said = [words(next), UIMap.name(node), UIMap.isText(node) ? UIMap.tidy(node.value) : ""].filter { !$0.isEmpty }
                if let first = said.first { out.append(first); out += said.dropFirst().filter { $0 != first } }
            }
            return out
        }

        /// Everything in `at`, in reading order.
        func inside(_ at: Int) -> [Int] {
            var out: [Int] = []
            var stack = Array(children[at].reversed())
            while let next = stack.popLast() {
                out.append(next)
                stack.append(contentsOf: children[next].reversed())
            }
            return out
        }

        /// The thing in a list that `at` is or is in, or nil.
        func item(_ at: Int) -> Int? {
            var current: Int? = at
            for _ in 0..<80 {
                guard let here = current else { return nil }
                if UIOutline.listed.contains(nodes[here].role) {
                    // A cell's row, when it has one: the whole row says which it is.
                    if nodes[here].role == "AXCell", let row = up(here), nodes[row].role == "AXRow" { return row }
                    return here
                }
                if let holder = up(here), UIOutline.lists.contains(nodes[holder].role) { return here }
                current = up(here)
            }
            return nil
        }
    }

    private struct Maker {
        let tree: Tree
        let window: CGRect
        let title: String
        let find: String
        let alternatives: [String]
        var context: [Int: String] = [:]
        var nearby: [Int: String] = [:]
        let rows: [Int: Int]
        let wordy: Bool
        var names: [Int: String] = [:]
        /// What a control shows as its value that Accessibility has only as words beside it (a stepper's number).
        var beside: [Int: String] = [:]
        /// The words elsewhere a control's name and value come from.
        var sources: [Int: [Int]] = [:]
        /// Words told already as some control's name or value.
        var used: Set<Int> = []
        /// The text the last line ends with, while another may run on from it.
        var lastPiece: Int?

        struct Line {
            var text: String
            var control: Int?
            var depth: Int
            var visible: Bool
            /// Marks (a sheet, a page) told before this line when they weren't yet.
            var under: [Int]
            /// Whether `find` finds it.
            var found: Bool
            /// The elements it tells of.
            var of: [Int]
        }
        var lines: [Line] = []

        var nodes: [UINode] { tree.nodes }

        mutating func make(cap: Int, redact: (String) -> String) -> UIOutline {
            // A window's greyed out title bar buttons say nothing.
            let usable = nodes.indices.filter { UIMap.isActionable(nodes[$0]) && (nodes[$0].enabled || !windowButton(nodes[$0])) }
            name(usable)
            if !wordy {
                beside = [:]
                sources = [:]
                for at in usable where UIMap.name(nodes[at]).isEmpty { names[at] = UIMap.sort(names[at] ?? "", nodes[at]) }
            }
            // The same choosing as ever (visible first, no repeats, a cap), by the names it's told under.
            let word = find
            let named = usable.map { at -> UINode in
                var node = nodes[at]
                node.title = names[at] ?? ""
                node.order = at
                // Nor does find tell, a letter at a time, what a field called a key by the words beside it holds.
                if UIMap.looksSecret(node), !UIOutline.listed.contains(node.role) { node.value = "" }
                return node
            }
            // Reserve both control and character budgets for buttons inside dialogs, even while disabled.
            let buttons = Set(usable.filter { at in
                guard nodes[at].role == "AXButton" else { return false }
                var parent = tree.up(at)
                while let i = parent {
                    if nodes[i].role == "AXSheet" || UIOutline.dialogs.contains(nodes[i].subrole) { return true }
                    parent = tree.up(i)
                }
                return false
            })
            let picked = UIMap.select(named, window: window, find: word, alternatives: alternatives, priority: buttons, cap: cap)
            let shown = Set(picked.shown.map(\.order))
            for top in tree.tops { walk(top, depth: 0, under: [], inside: nil, shown: shown) }

            var out = UIOutline()
            out.disabledDialogAction = buttons.contains { !nodes[$0].enabled }
            var kept = [Bool](repeating: false, count: lines.count)
            var told = 0, controlled = 0, textLeft = 0, controlsLeft = picked.left
            // Two budgets, what's visible first in each, so a long page's end never crowds out what's on the screen.
            for pass in 0...2 {
                for at in lines.indices where lines[at].found {
                    let priority = lines[at].control.map(buttons.contains) == true
                    guard (priority ? 0 : lines[at].visible ? 1 : 2) == pass else { continue }
                    if lines[at].control != nil {
                        if controlled >= UIOutline.controlsCap { controlsLeft += 1; continue }
                        controlled += lines[at].text.count
                    } else {
                        if told >= UIOutline.textCap { textLeft += 1; continue }
                        told += lines[at].text.count
                    }
                    kept[at] = true
                }
            }
            var said: [String] = []
            var marked = Set<Int>()
            for at in lines.indices where kept[at] {
                let line = lines[at]
                for (step, mark) in line.under.enumerated() where marked.insert(mark).inserted {
                    said.append(String(repeating: "  ", count: step) + "▸ " + plain(self.mark(mark)) + ":")
                    out.told.insert(mark)
                }
                var text = plain(line.text)
                out.told.formUnion(line.of)
                if let control = line.control {
                    out.controls.append(Control(order: control, name: redact(names[control] ?? ""), dialogButton: buttons.contains(control)))
                    text = UIOutline.mark + text
                }
                said.append(String(repeating: "  ", count: line.depth) + text)
            }
            // Which of them could be taken for another.
            var count: [String: Int] = [:]
            func key(_ at: Int) -> String { UIMap.kind(nodes[at]) + "|" + (names[at] ?? "").lowercased() }
            for at in usable { count[key(at), default: 0] += 1 }
            for at in out.controls.indices { out.controls[at].alone = count[key(out.controls[at].order)] == 1 }

            var left: [String] = []
            if controlsLeft > 0 { left.append("\(controlsLeft) more controls") }
            if textLeft > 0 { left.append("\(textLeft) more lines of text") }
            if !left.isEmpty { out.left = "Left out: " + left.joined(separator: " and ") + ". Use find with a word or list of words." }
            // The whole at once, for a secret over two lines; a line at a time should that ever take an id's place with it.
            let whole = redact(said.joined(separator: "\n"))
            let marks = whole.components(separatedBy: UIOutline.mark).count - 1
            out.marked = marks == out.controls.count ? whole : said.map(redact).joined(separator: "\n")
            return out
        }

        /// A window's own words never look like an id Petal gives.
        func plain(_ text: String) -> String {
            text.replacingOccurrences(of: UIOutline.mark, with: "")
                .replacingOccurrences(of: #"\[(e\d+)\]"#, with: "($1)", options: .regularExpression)
        }

        /// A sheet, page, menu or named box, as its line says it.
        func mark(_ at: Int) -> String {
            let node = nodes[at]
            let name = UIMap.name(node)
            let kind = UIOutline.marks[node.role] ?? (UIOutline.dialogs.contains(node.subrole) ? "dialog" : "")
            if kind.isEmpty { return name }
            return kind + (name.isEmpty ? "" : " “\(name)”")
        }

        func isMark(_ at: Int) -> Bool {
            let node = nodes[at]
            if UIOutline.marks[node.role] != nil || (UIOutline.dialogs.contains(node.subrole) && node.role != "AXWindow") { return true }
            // A named box (a group with a title, a landmark), when it holds something.
            return ["AXGroup", "AXTabGroup", "AXRadioGroup", "AXList", "AXTable", "AXOutline"].contains(node.role) && !node.pressable
                && !UIMap.name(node).isEmpty && !tree.children[at].isEmpty
        }

        // MARK: What each is called

        mutating func name(_ usable: [Int]) {
            for at in usable {
                let node = nodes[at]
                var name = UIMap.name(node)
                if name.isEmpty, UIOutline.holders.contains(node.role) {
                    name = tree.contents(at).joined(separator: " · ")
                }
                names[at] = UIMap.truncate(name, node.role == "AXRow" ? UIOutline.pieceCap : UIOutline.nameCap)
            }
            // Keep context separate from the control name and its uniqueness and safety checks.
            if wordy {
                var heading: (order: Int, text: String)?
                let repeats = Dictionary(grouping: usable, by: { names[$0]?.lowercased() ?? "" })
                for at in nodes.indices {
                    let node = nodes[at]
                    if node.role == "AXWebArea" || UIOutline.dialogs.contains(node.subrole) { heading = nil }
                    if node.role == "AXHeading" {
                        let own = UIMap.name(node)
                        let source = own.isEmpty ? tree.inside(at).first { !tree.words($0).isEmpty } : at
                        heading = source.map { ($0, UIMap.truncate($0 == at ? own : tree.words($0), 80)) }
                    }
                    guard let name = names[at], !name.isEmpty, node.web, !UIMap.isText(node) else { continue }
                    let toggle = node.role == "AXCheckBox" || node.role == "AXRadioButton"
                    if let heading, heading.text != name, (repeats[name.lowercased()]?.count ?? 0) > 1 {
                        context[at] = heading.text
                        sources[at, default: []].append(heading.order)
                    }
                    // A sibling immediately beside a named checkbox can disagree with its AX label.
                    let next = at + 1
                    if toggle, nodes.indices.contains(next), tree.up(next) == tree.up(at), nodes[next].role == "AXStaticText",
                       node.frame.width > 0, nodes[next].frame.width > 0,
                       abs(nodes[next].frame.midY - node.frame.midY) <= 8,
                       (-6...28).contains(nodes[next].frame.minX - node.frame.maxX) {
                        let words = tree.words(next)
                        if !words.isEmpty, words != name {
                            nearby[at] = UIMap.truncate(words, 80)
                            sources[at, default: []].append(next)
                        }
                    }
                }
            }
            // The words beside those with none: only words that are nobody else's (not in another row or button).
            let bare = usable.filter { names[$0]?.isEmpty != false && nodes[$0].frame.width > 0 && !windowButton(nodes[$0]) }
            guard !bare.isEmpty else { return }
            let texts = nodes.indices.filter { nodes[$0].role == "AXStaticText" && nodes[$0].frame.width > 0 && !tree.words($0).isEmpty }
            let placed = usable.filter { nodes[$0].frame.width > 0 && !UIOutline.listed.contains(nodes[$0].role) }
            var owner: [Int: Int?] = [:]
            func held(_ text: Int) -> Int? {
                if let known = owner[text] { return known }
                var up = tree.up(text)
                while let here = up, !UIMap.isActionable(nodes[here]) { up = tree.up(here) }
                owner[text] = .some(up)
                return up
            }
            func within(_ at: Int, _ holder: Int) -> Bool {
                var up = tree.up(at)
                while let here = up { if here == holder { return true }; up = tree.up(here) }
                return false
            }
            for at in bare {
                let node = nodes[at]
                // An arrow of a stepper is called by the stepper.
                if ["AXIncrementArrow", "AXDecrementArrow"].contains(node.subrole) { continue }
                let near = texts.filter { text in held(text).map { within(at, $0) } ?? true }
                guard let found = label(at, texts: near, controls: placed) else { continue }
                names[at] = UIMap.truncate(tree.words(found.text), UIOutline.nameCap)
                // In a row its words are the row's own; elsewhere they're told here, and not again.
                sources[at] = [found.text]
                if held(found.text) == nil { used.insert(found.text) }
                if let value = found.value {
                    beside[at] = tree.words(value)
                    sources[at]?.append(value)
                    if held(value) == nil { used.insert(value) }
                }
            }
            for at in bare {
                let up = ["AXIncrementArrow": "increase", "AXDecrementArrow": "decrease"][nodes[at].subrole]
                guard let up else { continue }
                let stepper = tree.up(at).flatMap { names[$0] } ?? ""
                names[at] = up + (stepper.isEmpty ? "" : " " + stepper)
            }
        }

        /// The words that name the control at `at`: beside a checkbox or radio button on its right, else on its left on
        /// the same line with no other control between, else right above it. A number alone isn't a name: it's what the
        /// control shows (`value`), and the words before it are the name.
        func label(_ at: Int, texts: [Int], controls: [Int]) -> (text: Int, value: Int?)? {
            let node = nodes[at], frame = node.frame
            func level(_ other: CGRect) -> Bool { abs(other.midY - frame.midY) <= max(6, min(frame.height, other.height) / 2) }
            func between(_ from: CGFloat, _ to: CGFloat) -> Bool {
                controls.contains { $0 != at && tree.up($0) != at && level(nodes[$0].frame) && nodes[$0].frame.midX > from && nodes[$0].frame.midX < to }
            }
            if ["AXCheckBox", "AXRadioButton"].contains(node.role), node.subrole != "AXSwitch", node.subrole != "AXToggle" {
                let right = texts.filter { level(nodes[$0].frame) && nodes[$0].frame.minX >= frame.maxX - 6 && nodes[$0].frame.minX - frame.maxX <= 28 }
                if let nearest = right.min(by: { nodes[$0].frame.minX < nodes[$1].frame.minX }) { return (nearest, nil) }
            }
            var value: Int?
            let before = texts.filter { level(nodes[$0].frame) && nodes[$0].frame.midX < frame.minX && nodes[$0].frame.maxX <= frame.minX + 8 }
                .sorted { nodes[$0].frame.maxX > nodes[$1].frame.maxX }
            for text in before {
                if between(nodes[text].frame.midX, frame.minX) { break }
                if tree.words(text).contains(where: \.isLetter) { return (text, value) }
                if value == nil { value = text }
            }
            guard UIMap.isText(node) || ["AXPopUpButton", "AXSlider", "AXIncrementor"].contains(node.role) else { return nil }
            let above = texts.filter {
                let other = nodes[$0].frame
                return other.maxY <= frame.minY + 4 && frame.minY - other.maxY <= 20 && abs(other.minX - frame.minX) <= 24 && tree.words($0).contains(where: \.isLetter)
            }
            return above.max(by: { nodes[$0].frame.maxY < nodes[$1].frame.maxY }).map { ($0, nil) }
        }

        // MARK: The lines

        mutating func walk(_ at: Int, depth: Int, under: [Int], inside holder: Int?, shown: Set<Int>) {
            let node = nodes[at]
            var depth = depth, under = under, holder = holder
            if shown.contains(at) {
                add(control: at, depth: depth, under: under)
                if UIOutline.holders.contains(node.role) { depth += 1; holder = at }
            } else if node.role == "AXHeading" {
                let words = UIMap.name(node).isEmpty ? tree.contents(at).joined(separator: " ") : UIMap.name(node)
                if wordy, !words.isEmpty { add("# " + UIMap.truncate(words, 300), at, depth: depth, under: under) }
                // A link in a heading still gets its id.
                for child in tree.children[at] { walk(child, depth: depth + 1, under: under, inside: at, shown: shown) }
                return
            } else if node.role == "AXStaticText" {
                let words = tree.words(at)
                // Told already in the row or button it's in, or as a control's name; and never the window's title again.
                if wordy, holder == nil, !used.contains(at), !words.isEmpty, !(words == title && node.frame.maxY <= window.minY + 60 && !node.web) {
                    piece(words, at, depth: depth, under: under)
                }
            } else if node.role == "AXImage", wordy, holder == nil, !UIMap.name(node).isEmpty {
                add("image “\(UIMap.name(node))”", at, depth: depth, under: under)
            } else if node.role == "AXWebArea", tree.children[at].isEmpty, node.frame.width > 40, node.frame.height > 40 {
                add(mark(at) + ": nothing in it yet (it may still be loading: petal_ui again in a moment)", at, depth: depth, under: under)
            } else if isMark(at) {
                under.append(at)
                depth += 1
            }
            for child in tree.children[at] { walk(child, depth: depth, under: under, inside: holder, shown: shown) }
            if let all = rows[at] {
                let here = tree.children[at].filter { nodes[$0].role == "AXRow" }.count
                if all > here, here > 0 { add("(\(here) of \(all) rows shown here: scroll the list for more)", at, depth: depth, under: under) }
            }
        }

        /// A piece of text: on the same line as the one before when it runs on from it (a page's paragraph in spans, two labels
        /// side by side).
        mutating func piece(_ words: String, _ at: Int, depth: Int, under: [Int]) {
            if let last = lines.indices.last, lines[last].control == nil, let before = lastPiece, nodes[before].parent == nodes[at].parent,
               lines[last].text.count + words.count < UIOutline.pieceCap, runsOn(nodes[before], nodes[at]) {
                lines[last].text += " " + words
                lines[last].found = lines[last].found || matches(words)
                lines[last].visible = lines[last].visible || visible(at)
                lines[last].of.append(at)
                lastPiece = at
                return
            }
            add(UIMap.truncate(words, UIOutline.pieceCap * 4), at, depth: depth, under: under)
            lastPiece = at
        }

        func runsOn(_ a: UINode, _ b: UINode) -> Bool {
            guard a.frame.width > 0, b.frame.width > 0, abs(a.frame.midY - b.frame.midY) <= min(a.frame.height, b.frame.height) / 2 else { return false }
            let gap = b.frame.minX - a.frame.maxX
            return gap >= -4 && gap <= 24
        }

        func matches(_ text: String) -> Bool {
            if find.isEmpty && alternatives.isEmpty { return true }
            let words = text.lowercased()
            return (!find.isEmpty && words.contains(find)) || alternatives.contains { words.contains($0) }
        }
        func visible(_ at: Int) -> Bool { UIMap.isVisible(nodes[at], window: window) }

        mutating func add(_ text: String, _ at: Int, depth: Int, under: [Int]) {
            lastPiece = nil
            lines.append(Line(text: text, control: nil, depth: depth, visible: visible(at), under: under, found: matches(text),
                              of: nodes[at].role == "AXHeading" ? [at] + tree.inside(at) : [at]))
        }

        mutating func add(control at: Int, depth: Int, under: [Int]) {
            lastPiece = nil
            // `select` found it already (by its name, label or value).
            lines.append(Line(text: line(at), control: at, depth: depth, visible: visible(at), under: under, found: true,
                              of: [at] + (sources[at] ?? []) + (UIMap.name(nodes[at]).isEmpty ? tree.inside(at) : [])))
        }

        func windowButton(_ node: UINode) -> Bool {
            ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"].contains(node.subrole)
        }

        /// One control: `text field "Email" = "ada@example.com" (focused)`.
        func line(_ at: Int) -> String {
            let node = nodes[at]
            let name = names[at] ?? ""
            // What the words beside a field call it says whether it holds a secret as well as its own name would.
            var called = node
            if UIMap.name(node).isEmpty, !UIOutline.listed.contains(node.role) { called.title = name }
            let secret = UIMap.looksSecret(called)
            var out = UIMap.kind(node)
            if !name.isEmpty { out += " \"" + name + "\"" }
            if node.role == "AXCheckBox" || node.role == "AXRadioButton" || node.subrole == "AXSwitch" || node.subrole == "AXToggle" {
                if let state = UIMap.value(node) { out += ": " + (state == "2" ? "mixed" : state) }
            } else if UIMap.isText(node), !UIMap.isSecure(node) {
                let value = secret && !node.value.isEmpty ? UIMap.hidden : UIMap.tidy(node.value)
                out += value.isEmpty ? " (empty)" : " = \"" + UIMap.truncate(value, 400) + "\""
                let hint = UIMap.tidy(node.placeholder)
                if value.isEmpty, !hint.isEmpty, hint != name { out += " (hint: \(UIMap.truncate(hint, 80)))" }
            } else if let value = beside[at] ?? UIMap.value(node) {
                out += " = \"" + (secret ? UIMap.hidden : UIMap.truncate(value, 200)) + "\""
            }
            var notes: [String] = []
            if name.isEmpty, !windowButton(node), !UIMap.isSecure(node) { notes.append("no name, " + place(node.frame)) }
            if let label = nearby[at] { notes.append("beside “" + label + "”") }
            if let heading = context[at] { notes.append("after heading “" + heading + "”") }
            if node.web, node.role == "AXButton", !name.isEmpty, sources[at] != nil, UIMap.name(node).isEmpty {
                notes.append("nearby text, " + place(node.frame))
            }
            if node.selected { notes.append("selected") }
            if node.focused { notes.append("has the cursor") }
            if !node.enabled { notes.append("greyed out") }
            if !visible(at) { notes.append("offscreen") }
            return out + (notes.isEmpty ? "" : " (" + notes.joined(separator: ", ") + ")")
        }

        /// Where a control nobody named is, in words.
        func place(_ frame: CGRect) -> String {
            guard window.width > 0, window.height > 0, frame.width > 0 else { return "somewhere in the window" }
            let x = (frame.midX - window.minX) / window.width, y = (frame.midY - window.minY) / window.height
            return (y < 1 / 3 ? "top" : y < 2 / 3 ? "middle" : "bottom") + " " + (x < 1 / 3 ? "left" : x < 2 / 3 ? "center" : "right")
        }
    }
}
