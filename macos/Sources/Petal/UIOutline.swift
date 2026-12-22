import CoreGraphics
import Foundation

/// A window as text for an AI that can't see it: everything Accessibility read, in reading order, with an id on what
/// can be used (`[e3] text field "Email" = "ada@example.com"`). Headings start with #; a row says what's in it; a
/// control with no name of its own is called by the words beside it; sheets, pages and open menus are marked, their
/// contents a step in. Made from nodes already through the vault's redaction, and the whole text goes through it once
/// more. Pure, so `macos/checks/run.sh` checks it.
struct UIOutline {
    /// One control told, by its id's place in `controls` ("e1" is the first).
    struct Control: Equatable {
        /// Its node's order.
        var order: Int
        /// What it's called in the text: its own name, else what's in it, else the words beside it; empty when none.
        var name: String
        /// No other control told is called the same and of the same kind.
        var alone = true
    }

    var text = ""
    var controls: [Control] = []
    /// What was left out, in a sentence; empty when nothing was.
    var left = ""

    /// The most of the window's own words told, and the most its controls' lines may come to, in characters.
    static let textCap = 12_000
    static let controlsCap = 30_000
    /// The most of one row, text or field told.
    static let pieceCap = 600
    static let nameCap = 160

    /// Roles whose words are what's in them, when they have no name of their own.
    static let holders: Set<String> = ["AXRow", "AXCell", "AXGroup", "AXLink", "AXButton", "AXTab", "AXMenuItem", "AXImage", "AXUnknown", "AXGenericElement"]
    /// What holds other things and is worth saying, as its line says it.
    static let marks: [String: String] = ["AXSheet": "sheet", "AXPopover": "popover", "AXMenu": "open menu", "AXToolbar": "toolbar", "AXWebArea": "page",
                                          "AXDrawer": "drawer"]
    /// Things one of many in a list: what's done to a control in one depends on which one it is.
    static let listed: Set<String> = ["AXRow", "AXCell"]
    static let lists: Set<String> = ["AXList", "AXTable", "AXOutline", "AXGrid", "AXBrowser", "AXCollection"]

    /// `nodes`: every element read, in reading order (`order` is its place), redacted. `rows`: for a list showing only
    /// some of its rows, how many it has in all, by the list's order. `redact`: the vault's.
    static func make(_ nodes: [UINode], window: CGRect, title: String = "", find: String = "", rows: [Int: Int] = [:],
                     cap: Int = UIMap.cap, redact: (String) -> String = { $0 }) -> UIOutline {
        let tree = Tree(nodes)
        var maker = Maker(tree: tree, window: window, title: UIMap.tidy(title), find: UIMap.tidy(find).lowercased(), rows: rows)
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
        let rows: [Int: Int]
        var names: [Int: String] = [:]
        /// What a control shows as its value that Accessibility has only as words beside it (a stepper's number).
        var beside: [Int: String] = [:]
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
        }
        var lines: [Line] = []

        var nodes: [UINode] { tree.nodes }

        mutating func make(cap: Int, redact: (String) -> String) -> UIOutline {
            // A window's greyed out title bar buttons say nothing.
            let usable = nodes.indices.filter { UIMap.isActionable(nodes[$0]) && (nodes[$0].enabled || !windowButton(nodes[$0])) }
            name(usable)
            // The same choosing as ever (visible first, no repeats, a cap), by the names it's told under.
            let word = find
            let named = usable.map { at -> UINode in
                var node = nodes[at]
                node.title = names[at] ?? ""
                node.order = at
                return node
            }
            let picked = UIMap.select(named, window: window, find: word, cap: cap)
            let shown = Set(picked.shown.map(\.order))
            for top in tree.tops { walk(top, depth: 0, under: [], inside: nil, shown: shown) }

            var out = UIOutline()
            var kept = [Bool](repeating: false, count: lines.count)
            var told = 0, controlled = 0, textLeft = 0, controlsLeft = picked.left
            // Two budgets, what's visible first in each, so a long page's end never crowds out what's on the screen.
            for visible in [true, false] {
                for at in lines.indices where lines[at].visible == visible && lines[at].found {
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
                    said.append(String(repeating: "  ", count: step) + "▸ " + self.mark(mark) + ":")
                }
                var text = line.text
                if let control = line.control {
                    out.controls.append(Control(order: control, name: names[control] ?? ""))
                    text = "[e\(out.controls.count)] " + text
                }
                said.append(String(repeating: "  ", count: line.depth) + text)
            }
            // Which of them could be taken for another.
            var count: [String: Int] = [:]
            func key(_ control: Control) -> String { UIMap.kind(nodes[control.order]) + "|" + control.name.lowercased() }
            for control in out.controls { count[key(control), default: 0] += 1 }
            for at in out.controls.indices { out.controls[at].alone = count[key(out.controls[at])] == 1 }

            var left: [String] = []
            if controlsLeft > 0 { left.append("\(controlsLeft) more controls") }
            if textLeft > 0 { left.append("\(textLeft) more lines of text") }
            if !left.isEmpty { out.left = "Left out: " + left.joined(separator: " and ") + ". find (a word) gives only what has it." }
            let whole = said.joined(separator: "\n")
            out.text = redact(whole)
            return out
        }

        /// A sheet, page, menu or named box, as its line says it.
        func mark(_ at: Int) -> String {
            let node = nodes[at]
            let name = UIMap.name(node)
            let kind = UIOutline.marks[node.role] ?? (["AXDialog", "AXSystemDialog"].contains(node.subrole) ? "dialog" : "")
            if kind.isEmpty { return name }
            return kind + (name.isEmpty ? "" : " “\(name)”")
        }

        func isMark(_ at: Int) -> Bool {
            let node = nodes[at]
            if UIOutline.marks[node.role] != nil || (["AXDialog", "AXSystemDialog"].contains(node.subrole) && node.role != "AXWindow") { return true }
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
                if held(found.text) == nil { used.insert(found.text) }
                if let value = found.value {
                    beside[at] = tree.words(value)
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
                if !words.isEmpty { add("# " + UIMap.truncate(words, 300), at, depth: depth, under: under) }
                // A link in a heading still gets its id.
                for child in tree.children[at] { walk(child, depth: depth + 1, under: under, inside: at, shown: shown) }
                return
            } else if node.role == "AXStaticText" {
                let words = tree.words(at)
                // Told already in the row or button it's in, or as a control's name; and never the window's title again.
                if holder == nil, !used.contains(at), !words.isEmpty, !(words == title && node.frame.maxY <= window.minY + 60 && !node.web) {
                    piece(words, at, depth: depth, under: under)
                }
            } else if node.role == "AXImage", holder == nil, !UIMap.name(node).isEmpty {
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

        func matches(_ text: String) -> Bool { find.isEmpty || text.lowercased().contains(find) }
        func visible(_ at: Int) -> Bool { UIMap.isVisible(nodes[at], window: window) }

        mutating func add(_ text: String, _ at: Int, depth: Int, under: [Int]) {
            lastPiece = nil
            lines.append(Line(text: text, control: nil, depth: depth, visible: visible(at), under: under, found: matches(text)))
        }

        mutating func add(control at: Int, depth: Int, under: [Int]) {
            lastPiece = nil
            // `select` found it already (by its name, label or value).
            lines.append(Line(text: line(at), control: at, depth: depth, visible: visible(at), under: under, found: true))
        }

        func windowButton(_ node: UINode) -> Bool {
            ["AXCloseButton", "AXMinimizeButton", "AXZoomButton", "AXFullScreenButton"].contains(node.subrole)
        }

        /// One control: `text field "Email" = "ada@example.com" (focused)`.
        func line(_ at: Int) -> String {
            let node = nodes[at]
            let name = names[at] ?? ""
            var out = UIMap.kind(node)
            if !name.isEmpty { out += " \"" + name + "\"" }
            if node.role == "AXCheckBox" || node.role == "AXRadioButton" || node.subrole == "AXSwitch" || node.subrole == "AXToggle" {
                if let state = UIMap.value(node) { out += ": " + (state == "2" ? "mixed" : state) }
            } else if UIMap.isText(node), !UIMap.isSecure(node) {
                let value = UIMap.tidy(node.value)
                out += value.isEmpty ? " (empty)" : " = \"" + UIMap.truncate(value, 400) + "\""
                let hint = UIMap.tidy(node.placeholder)
                if value.isEmpty, !hint.isEmpty, hint != name { out += " (hint: \(UIMap.truncate(hint, 80)))" }
            } else if let value = beside[at] ?? UIMap.value(node) {
                out += " = \"" + UIMap.truncate(value, 200) + "\""
            }
            var notes: [String] = []
            if name.isEmpty, !windowButton(node), !UIMap.isSecure(node) { notes.append("no name, " + place(node.frame)) }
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
