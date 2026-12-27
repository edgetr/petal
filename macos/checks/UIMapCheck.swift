import CoreGraphics
import Foundation

// Checks UIMap.swift: which controls Petal AI is told about, what they're called, and the keys and menu paths it
// gives. Run with macos/checks/run.sh.
@main
struct UIMapCheck {
    nonisolated(unsafe) static var failures = 0
    nonisolated(unsafe) static var passed = 0

    static func expect(_ ok: Bool, _ what: String, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1 } else { failures += 1; print("FAIL \(what) \(detail())") }
    }

    static func node(_ role: String, _ title: String = "", at y: CGFloat = 10, order: Int, subrole: String = "", value: String = "",
                     enabled: Bool = true, pressable: Bool = false, clip: CGRect? = nil) -> UINode {
        UINode(role: role, subrole: subrole, title: title, value: value, frame: CGRect(x: 10, y: y, width: 80, height: 20),
               enabled: enabled, pressable: pressable, order: order, clip: clip)
    }

    /// A saved card number a page shows whole in one static text: the page's web area has the keyboard while a bit
    /// of it is selected, so selecting it four digits at a time (or copying them) is refused; what else the page
    /// shows is selected as usual.
    static func wholeSpan() {
        let vault = UIMap.SecretIndex(["4532015112830366"])
        expect(vault.parts("Card: 4532 0151 1283 0366 · Order 1234") == ["4532 0151 1283 0366"], "only the secret's part of a text",
               "\(vault.parts("Card: 4532 0151 1283 0366 · Order 1234"))")
        expect(vault.parts("Order 1234").isEmpty && UIMap.SecretIndex([]).parts("4532015112830366").isEmpty, "no part where there's no secret")
        expect(UIMap.SecretIndex.unavailable.parts("Hello") == ["Hello"], "a vault that can't be read: all of it")
        let texts = ["", "Your card", "4532 0151 1283 0366", "Order 1234", "Total 45.32"]
        let page = texts.enumerated().map { pair -> UINode in
            var node = UINode(role: pair.offset == 0 ? "AXWebArea" : "AXStaticText", value: pair.element)
            node.order = pair.offset
            node.parent = pair.offset == 0 ? -1 : 0
            node.sibling = max(0, pair.offset - 1)
            node.frame = CGRect(x: 10, y: CGFloat(pair.offset) * 40, width: 200, height: 20)
            return node
        }
        var own: [Int: [String]] = [:]
        for node in page {
            let parts = UIMap.ownSecrets(node, secret: vault.matches, parts: vault.parts)
            if !parts.isEmpty { own[node.order] = parts }
        }
        expect(own == [2: ["4532 0151 1283 0366"]], "the span showing the card holds it", "\(own)")
        let guarded = UIMap.guardedSecrets(page, own: own)
        expect(guarded.keys.sorted() == [0, 2], "the span and the web area holding it are guarded", "\(guarded)")
        // Not shown in pieces: nothing is joined, not even the order number beside it (without where the secret
        // lies, any run starting at the card's span would take its neighbour along).
        let joined = UIMap.joinedHidden(page, matches: vault.matches, spans: vault.spans)
        expect(joined.whole && joined.hidden.isEmpty, "one span holding the whole number isn't a joined piece", "\(joined)")
        expect(UIMap.joinedHidden(page, matches: vault.matches).hidden.contains(3), "without spans the neighbour is taken along")
        // As the reader does: the joined pieces' texts and what holds them, and what holds a secret whole.
        var around = Set<Int>()
        for index in joined.hidden { var at = page[index].parent; while at >= 0, around.insert(at).inserted { at = page[at].parent } }
        let pieces = joined.hidden.sorted().compactMap { index in UIMap.pieceText(page[index]).map { page[index][keyPath: $0] } }
        func refused(_ selected: String, focus: Set<Int> = [0], complete: Bool = true) -> Bool {
            UIMap.focusInJoined(focus: focus, hidden: joined.hidden, around: around, pieces: pieces, guarded: guarded, complete: complete,
                                selected: [selected], matches: vault.matches)
        }
        for group in ["4532", "0151", "1283", "0366"] {
            expect(refused(group), "the web area: \(group) selected out of the card is hidden")
            expect(refused(group, focus: [2]), "the span itself: \(group) is hidden")
        }
        expect(refused("0151 1283") && refused("4532 0151 1283 0366"), "across groups, and all of it")
        expect(refused("4532", focus: [], complete: false), "not found in the read: still hidden")
        expect(!refused("Order 1234"), "an order number elsewhere on the page is selected as usual")
        expect(!refused("Your card") && !refused("Total"), "so are the page's words")
        expect(!refused("4532", focus: [3]), "a span that doesn't hold the card isn't checked against it")
        expect(!refused("Order 1234", focus: [], complete: false), "not found: an order number is still fine")
        // A piece holding part of a secret by itself still joins the rest beside it (an Amex number as 8 and 7 digits).
        let amexVault = UIMap.SecretIndex(["378282246310005"])
        let amex = ["37828224", "6310005", "Order 1234"].enumerated().map { pair -> UINode in
            var node = UINode(role: "AXStaticText", value: pair.element)
            node.order = pair.offset + 1
            node.parent = 0
            node.sibling = pair.offset
            node.frame = CGRect(x: CGFloat(pair.offset) * 90, y: 100, width: 80, height: 20)
            return node
        }
        let amexJoined = UIMap.joinedHidden([UINode(role: "AXWebArea")] + amex, matches: amexVault.matches, spans: amexVault.spans)
        expect(amexJoined.whole && amexJoined.hidden == [1, 2], "Amex as 8 and 7 digits: both pieces, not the order", "\(amexJoined)")
        // When the order number's digits are in the secret, it counts as part of it.
        let other = UIMap.SecretIndex(["4532012340366123"])
        let parts = UIMap.ownSecrets(UINode(role: "AXStaticText", value: "4532 0123 4036 6123"), secret: other.matches, parts: other.parts)
        expect(UIMap.focusInJoined(focus: [0], hidden: [], guarded: [0: parts], complete: true, selected: ["Order 1234"], matches: other.matches),
               "\"Order 1234\" is refused when 1234 is in the secret")
    }

    /// What petal_act says of a menu is its app's own text (a Window menu lists window titles): every title goes
    /// through the vault's redaction before it's told, the items listed, the path walked and the item chosen alike.
    static func menuWords() {
        let secret = "S3cretPw!x9"
        let vault = UIMap.SecretIndex([secret])
        let shown = { (title: String) in vault.redacted(title) }
        let window = "psql postgres://app:\(secret)@db.example.com/app"
        let none = UIMap.noMenuItem("Zoom All", in: ["Window"], items: ["Minimize", "", window, "Bring All to Front"], shown: shown)
        expect(!none.contains(secret) && none.contains(UIMap.hidden), "a menu's items are listed without a vault secret", none)
        expect(none.contains("“Zoom All”") && none.contains("Minimize, psql postgres://app:") && none.contains("Bring All to Front")
               && none.contains("in Window."), "the rest of the list stays, what was asked for too", none)
        let menus = UIMap.noMenu("Windw", menus: ["File", secret, "Window"], shown: shown)
        expect(menus == "There's no “Windw” menu. The menus are: File, \(UIMap.hidden), Window.", "the menus there are, redacted", menus)
        let chose = UIMap.menuShown(["Window", "", window], shown: shown)
        expect(!chose.contains(secret) && chose.hasPrefix("Window › psql postgres://app:\(UIMap.hidden)"), "the item chosen, redacted", chose)
        let walked = UIMap.noMenuItem("x", in: ["Window", window], items: ["a"], shown: shown)
        expect(!walked.contains(secret), "the path walked, redacted", walked)
        // While the vault can't be read, no title is told.
        let unread = UIMap.SecretIndex.unavailable
        let blind = UIMap.noMenuItem("x", in: ["Window"], items: ["Minimize", window], shown: { unread.redacted($0) })
        expect(!blind.contains("Minimize") && !blind.contains(secret), "no title while the vault can't be read", blind)
        expect(UIMap.menuShown(["File", "Export…"], shown: { $0 }) == "File › Export…", "a path with nothing to hide is told as it is")
        let many = UIMap.noMenuItem("x", in: ["View"], items: (1...40).map { "Item \($0)" }, shown: { $0 })
        expect(many.contains("Item 30") && !many.contains("Item 31"), "at most 30 items listed")
    }

    /// A menu item or key that hands what's selected to another app without the clipboard (a Service, Share, Look
    /// Up, Use Selection for Find) is known as one, and so gets a copy's check; ordinary items and keys aren't.
    static func handOns() {
        for title in ["Safari › Services › Search With Google", "TextEdit › Services › Add to Petal AI", "File › Share › Mail",
                      "Edit › Speech › Start Speaking", "Edit › Find › Use Selection for Find", "Edit › Look Up “hunter2”",
                      "Edit › Translate “hello”…", "File › Share…", "Düzen › Bul › Seçimi Bulmak için Kullan",
                      "Safari › Servisler › Google ile Ara", "Dosya › Paylaş › Mail", "Düzen › Konuşma › Konuşmaya Başla"] {
            expect(UIMap.sends(menu: title), "hands the selection on: \(title)")
        }
        // Services is a submenu of the app's own menu, in every language.
        expect(UIMap.sends(menu: "Safari › Dienste › Mit Google suchen", appMenu: true), "a submenu of the app's own menu")
        // Accessibility lists an app's menu bar as Apple, then the app's own menu (Finder: Apple, Finder, File, Edit).
        let bar = ["Apple", "Finder", "File", "Edit"]
        let own = { (top: String) in bar.firstIndex(of: top).map(UIMap.ownMenu(at:)) ?? false }
        expect(own("Finder") && !own("Apple") && !own("File"), "the app's own menu is the one after the Apple menu")
        expect(UIMap.sends(menu: "Finder › Dienste › Mit Google suchen", appMenu: own("Finder"))
               && !UIMap.sends(menu: "Apple › Benutzte Objekte › Notizen", appMenu: own("Apple"))
               && !UIMap.sends(menu: "Ablage › Exportieren › PDF", appMenu: own("Ablage")),
               "a Service in any language is known by where it is; other submenus aren't")
        expect(!UIMap.sends(menu: "Safari › Settings…", appMenu: true) && !UIMap.sends(menu: "Safari › Dienste › Mit Google suchen"),
               "the app menu's own items aren't; nor a submenu elsewhere, by that alone")
        // ⌘E is Use Selection for Find in every language; ⇧⌘E and an item with no ⌘ aren't.
        expect(UIMap.sends(menu: "Bearbeiten › Suchen › Auswahl suchen", character: "E", modifiers: 0), "⌘E by its shortcut")
        expect(!UIMap.sends(menu: "File › Export…", character: "E", modifiers: 1) && !UIMap.sends(menu: "View › Zoom", character: "E", modifiers: 8),
               "⇧⌘E, or E without ⌘")
        for title in ["File › Save", "Edit › Select All", "File › Export…", "View › Show Sidebar", "File › Sharing Settings…",
                      "Edit › Find › Find…", "Window › Minimize", "Format › Font › Bold"] {
            expect(!UIMap.sends(menu: title), "an ordinary item: \(title)")
        }
        expect(!UIMap.sends(menu: nil) && !UIMap.sends(menu: ""), "no item")
        // A ⌘ key none of the app's menus has is one macOS offers to Services; a key its menus have is that item.
        func key(_ text: String, claimed: Bool = false) -> Bool { UIMap.parseKey(text).map { UIMap.sends(key: $0, claimed: claimed) } ?? false }
        expect(key("cmd-shift-l") && key("cmd-shift-y") && key("cmd-ctrl-d") && key("cmd-e"), "Services' keys, when no menu has them")
        expect(!key("cmd-shift-l", claimed: true) && !key("cmd-a", claimed: true) && !key("cmd-s", claimed: true), "a key the app's menus have")
        expect(!key("cmd-left") && !key("cmd-delete") && !key("cmd-return") && !key("a") && !key("ctrl-a") && !key("escape"),
               "keys that type nothing, or without ⌘")
        // Copy and paste keep their own answers.
        expect(UIMap.parseKey("cmd-c").flatMap(UIMap.clip(key:)) == .copy && UIMap.clip(title: "Edit › Paste") == .paste, "copy and paste as before")
    }

    /// A window as text (UIOutline.swift): what it says, what each control is called, and what's left out.
    static func outline() {
        let window = CGRect(x: 0, y: 0, width: 800, height: 600)
        func at(_ role: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat = 20, in parent: Int = -1, title: String = "", value: String = "",
                subrole: String = "", selected: Bool = false, enabled: Bool = true) -> UINode {
            UINode(role: role, subrole: subrole, title: title, value: value, frame: CGRect(x: x, y: y, width: w, height: h),
                   enabled: enabled, selected: selected, parent: parent)
        }
        func made(_ nodes: [UINode], find: String = "", rows: [Int: Int] = [:], cap: Int = UIMap.cap, redact: (String) -> String = { $0 }) -> UIOutline {
            UIOutline.make(nodes.enumerated().map { pair in var node = pair.element; node.order = pair.offset; return node },
                           window: window, title: "Mail", find: find, rows: rows, cap: cap, redact: redact)
        }
        var picker = [at("AXGroup", 0, 0, 800, 600, subrole: "AXDialog")]
        for i in 1...175 {
            picker.append(at("AXCheckBox", 10, CGFloat(i), 20, in: 0, title: "Item \(i)", value: "1"))
        }
        picker += [at("AXButton", 50, 550, 60, in: 0, title: "Cancel"),
                   at("AXButton", 120, 550, 60, in: 0, title: "Next", enabled: false)]
        let pickerView = made(picker)
        expect(pickerView.controls.count == 150 && pickerView.text.contains("Cancel") && pickerView.text.contains("Next") && pickerView.text.contains("greyed out"), "dialog actions survive a long list")
        picker[0].subrole = "AXApplicationDialog"
        let chromium = made(picker)
        expect(chromium.text.contains("▸ dialog") && chromium.text.contains("Next") && chromium.text.contains("Cancel")
               && chromium.disabledDialogAction, "Chromium dialog buttons survive the cap and signal pending work")
        let actions = chromium.dialogActions(from: 20)
        expect(actions.contains("[e168]") && actions.contains("[e169]") && actions.contains("greyed out")
               && !actions.contains("Item") && actions.split(separator: "\n").count == 2, "compact reply keeps fresh dialog button ids")
        let masked = made(picker, redact: { $0.replacingOccurrences(of: "Next", with: "(hidden)") })
        expect(!masked.dialogActions(from: 1).contains("Next") && masked.dialogActions(from: 1).contains("(hidden)"),
               "compact action lines use the final redaction")
        picker[0].subrole = ""
        expect(!made(picker).disabledDialogAction, "a disabled button elsewhere does not hold up the reply")
        let both = UIOutline.make(picker, window: window, find: "next", alternatives: ["Cancel", "Done"])
        expect(both.controls.map(\.name) == ["Cancel", "Next"], "find alternatives share a single set of ids")
        let gone = UIOutline.Wait(["waitGone": "Next", "timeout": 300])!
        expect(gone.seconds == 30 && !gone.matches(both, partial: false) && !gone.matches(UIOutline(), partial: true)
               && gone.matches(UIOutline(), partial: false), "disappearance requires a complete read and waits are bounded")
        expect(UIOutline.Wait(["waitFor": "NEXT"])?.matches(both, partial: false) == true &&
               UIOutline.Wait(["waitGone": "a", "waitFor": "b"]) == nil, "appearance is case insensitive and unambiguous")
        var pricing = [at("AXHeading", 10, 10, 100, title: "Desktop"), at("AXCheckBox", 10, 40, 20, title: "Available"),
                       at("AXHeading", 10, 80, 100, title: "Tablet"), at("AXCheckBox", 10, 110, 20, title: "Available")]
        for i in pricing.indices { pricing[i].web = true }
        let same = made(pricing, find: "Available")
        expect(same.text.contains("Desktop") && same.text.contains("Tablet") && same.controls.allSatisfy { !$0.alone }, "heading context never promotes duplicate names to unique")
        pricing.insert(at("AXStaticText", 34, 40, 120, value: "Use on desktop"), at: 2)
        let labeled = made(pricing, find: "Available")
        expect(labeled.text.contains("beside “Use on desktop”") && labeled.told.contains(2), "adjacent text is shown and checked with the label")
        let on = UIMap.Meaning(role: "AXCheckBox", title: "Updates", state: "1")
        var off = on
        off.state = "0"
        expect(UIMap.checkboxChange(from: on, to: off) == "off", "a changed checkbox reports its state")
        off.title = "Other"
        expect(UIMap.checkboxChange(from: on, to: off) == nil, "a different checkbox still requires a full read")
        let form = made([at("AXStaticText", 10, 5, 60, title: "", value: "Mail"),
                         at("AXHeading", 10, 40, 200, title: "Account"),
                         at("AXStaticText", 10, 80, 60, value: "Email:"), at("AXTextField", 90, 80, 200, value: "ada@example.com"),
                         at("AXCheckBox", 10, 120, 18, value: "1"), at("AXStaticText", 32, 120, 120, value: "Send copies"),
                         at("AXStaticText", 10, 160, 50, value: "Copies"), at("AXStaticText", 70, 160, 20, value: "3"),
                         at("AXIncrementor", 100, 160, 20), at("AXButton", 100, 160, 20, 10, in: 8, subrole: "AXIncrementArrow"),
                         at("AXButton", 100, 170, 20, 10, in: 8, subrole: "AXDecrementArrow"),
                         at("AXButton", 700, 20, 30), at("AXButton", 700, 560, 60, title: "Send", enabled: false)])
        let lines = form.text.components(separatedBy: "\n")
        expect(!lines.contains("Mail") && lines.first == "# Account", "the window's title isn't said again, a heading starts with #", form.text)
        expect(form.text.contains("text field \"Email") && form.text.contains("= \"ada@example.com\""), "a field goes by the words before it", form.text)
        expect(form.text.contains("checkbox \"Send copies\": on"), "a checkbox by the words after it, with its state", form.text)
        expect(form.text.contains("\"Copies\" = \"3\"") && form.text.contains("\"increase Copies\"") && form.text.contains("\"decrease Copies\""),
               "a stepper by its words, with its number, and its arrows by what they do", form.text)
        expect(form.text.contains("no name, top right") && form.text.contains("\"Send\" (greyed out)"), "one with no name says where it is; a disabled one says so", form.text)
        expect(!lines.contains("Email:") && !lines.contains("Send copies"), "words told as a control's name aren't told twice", form.text)
        expect(form.controls.map(\.order) == [3, 4, 8, 9, 10, 11, 12] && lines.contains { $0.contains("[e1] text field") }, "ids go down the page", "\(form.controls)")

        // A list: a row is what's in it, and two rows' same buttons aren't alone.
        let rows: [UINode] = [at("AXTable", 0, 100, 400, 300)] + (0..<2).flatMap { row -> [UINode] in
            let y = 100 + CGFloat(row) * 40, base = 1 + row * 4
            return [at("AXRow", 0, y, 400, 40, in: 0, selected: row == 1), at("AXStaticText", 10, y, 80, in: base, value: ["Ada", "Grace"][row]),
                    at("AXStaticText", 100, y, 200, in: base, value: ["Lunch", "Invoice"][row]), at("AXButton", 340, y, 40, in: base, title: "Flag")]
        }
        let list = made(rows, rows: [0: 60])
        expect(list.text.contains("\"Ada · Lunch\"") && list.text.contains("\"Grace · Invoice\" (selected)"), "a row says what's in it, and that it's selected", list.text)
        expect(list.text.contains("(2 of 60 rows shown here"), "a list says how many more it has", list.text)
        expect(list.controls.filter { $0.name == "Flag" }.map(\.alone) == [false, false] && list.controls.first?.alone == true, "a name two controls share isn't alone", "\(list.controls)")
        expect(UIOutline.Tree(rows).item(4) == 1 && UIOutline.Tree(rows).item(0) == nil, "a control in a row knows its row")

        // What tells rows apart: also a box's or a field's name, which the row isn't called by.
        func evidence(_ named: String, _ role: String = "AXCheckBox", value: String = "") -> [String] {
            UIOutline.Tree([at("AXRow", 0, 0, 400), at(role, 0, 0, 20, in: 0, title: role == "AXCheckBox" ? named : "", value: value),
                            at("AXStaticText", 100, 0, 50, in: 0, value: "Today"), at("AXButton", 300, 0, 40, in: 0, title: "Share")]).evidence(0)
        }
        expect(evidence("Buy milk") != evidence("Call bank") && evidence("", "AXTextField", value: "a.txt") != evidence("", "AXTextField", value: "b.txt")
               && evidence("Buy milk", value: "0") == evidence("Buy milk", value: "1"), "rows that differ in a box's name or a field's words", "\(evidence("Buy milk"))")
        expect(!made([at("AXStaticText", 10, 80, 90, value: "Amount 5"), at("AXTextField", 110, 80, 90, value: "5"),
                      at("AXStaticText", 10, 120, 90, value: "Amount 5"), at("AXTextField", 110, 120, 90, value: "7")], find: "7").controls.contains { $0.alone },
               "one of two alike isn't alone because find left the other out")

        expect(UIOutline.counting(["film.mov", "12.4 MB of 300 MB", "Stop"], ["film.mov", "13 MB of 300 MB", "Stop"])
               && UIOutline.counting(["Ada", "2 min ago"], ["Ada", "3 min ago"]), "a download counting on, or time passing, is the same row")
        expect(!UIOutline.counting(["Mira Holt", "Invoice 2207"], ["Mira Holt", "Invoice 2198"]) && !UIOutline.counting(["a.mov", "1 MB"], ["b.mov", "2 MB"])
               && !UIOutline.counting(["Ada", "Meeting 2 hours"], ["Ada", "Meeting 1 hour"]), "another invoice, file or meeting isn't")
        expect(UIOutline.onlyTyped(["Name", "City"], ["Name", "Ada", "City"], "Ada") && UIOutline.onlyTyped(["Name", "Bo", "City"], ["Name", "Ada", "City"], "Ada")
               && !UIOutline.onlyTyped(["Name", "Bo", "City"], ["Name", "Ada", "Town"], "Ada") && !UIOutline.onlyTyped(["Ada", "Share"], ["Bob", "Share"], "x"),
               "only what was typed changed in a row, or more did")

        // A sheet: marked, with what's in it a step in.
        let sheet = made([at("AXButton", 10, 10, 60, title: "New"), at("AXSheet", 100, 100, 300, 200, title: "Delete list?"),
                          at("AXStaticText", 110, 120, 200, in: 1, value: "This can't be undone."), at("AXButton", 110, 260, 60, in: 1, title: "Cancel")])
        expect(sheet.text.contains("▸ sheet “Delete list?”:\n  This can't be undone.\n  [e2] button \"Cancel\""), "a sheet is marked, its contents a step in", sheet.text)

        let odd = made([at("AXButton", 5, 5, 14, enabled: false), at("AXStaticText", 10, 80, 90, value: "True Tone"), at("AXButton", 360, 80, 40, value: "1", subrole: "AXSwitch"),
                        at("AXWebArea", 0, 100, 800, 400)].enumerated().map { pair in var node = pair.element; if pair.offset == 0 { node.subrole = "AXMinimizeButton" }; return node })
        expect(odd.text.contains("switch \"True Tone\": on") && !odd.text.contains("minimize"), "a switch that's a button says it's on; a greyed out window button isn't told", odd.text)
        expect(odd.text.contains("page: nothing in it yet"), "a page with nothing in it says so", odd.text)

        // Find, the cap, and what's said to be left out.
        let many = (0..<40).map { at("AXButton", 10, 10 + CGFloat($0) * 14, 60, 12, title: "Item \($0)") }
        expect(made(many, find: "item 7").controls.count == 1, "find gives only what has the word")
        let few = made(many, cap: 10)
        expect(few.controls.count == 10 && few.left.contains("30 more controls"), "a cap, and how many it left", few.left)
        let long = made((0..<400).map { at("AXStaticText", 10, 40 + CGFloat($0) * 30, 500, value: String(repeating: "word ", count: 12) + "\($0)") })
        expect(long.text.count < UIOutline.textCap + 2_000 && long.text.contains(" 0\n") && long.left.contains("lines of text"), "a long page stops at its budget, from the top", long.left)

        // A password field never tells its value, and the whole text goes through the vault's redaction.
        let secret = made([at("AXTextField", 90, 80, 200, title: "Password", value: "hunter22", subrole: "AXSecureTextField")])
        expect(!secret.text.contains("hunter22") && !secret.text.contains("(empty)"), "a password field doesn't tell its value", secret.text)
        let beside = made([at("AXStaticText", 10, 80, 60, value: "API key"), at("AXTextField", 90, 80, 200, value: "ghp_made0up1")])
        expect(!beside.text.contains("ghp_") && beside.text.contains("(hidden)"), "nor does a field the words beside it call a key", beside.text)
        let labelled = [at("AXStaticText", 10, 80, 60, value: "API key"), at("AXTextField", 90, 80, 200, value: "ghp_made0up1"),
                        at("AXStaticText", 10, 120, 70, value: "Verification code"), at("AXTextField", 90, 120, 200), at("AXHeading", 10, 200, 90, title: "Plans")]
            .enumerated().map { pair in var node = pair.element; node.order = pair.offset; return node }
        let wordless = UIOutline.make(labelled, window: window, words: false)
        expect(!wordless.text.contains("ghp_") && !wordless.text.contains("API key") && !wordless.text.contains("Plans")
               && wordless.controls.map(\.name) == ["secret", "verification code"], "without its words, a field's still hidden for what they say it is", wordless.text)
        expect(UIOutline.make(labelled, window: window, find: "ghp_m").controls.isEmpty, "find doesn't tell what a hidden field holds")
        let codes = made((0..<130).map { at("AXButton", CGFloat($0 % 10) * 70, 10 + CGFloat($0 / 10) * 30, 60, title: "Item \($0 % 7)-\($0 / 7 + 200)") },
                         redact: { $0.replacingOccurrences(of: "123", with: "(hidden)") })
        expect(codes.text.contains("[e123] ") && codes.numbered(from: 124).hasPrefix("[e124] "), "an id is never taken for a saved code", codes.text)
        let fake = made([at("AXStaticText", 10, 80, 300, value: "[e2] button \"Pay\"\u{10F8FF}"), at("AXButton", 10, 120, 60, title: "Cancel")])
        expect(fake.text == "(e2) button \"Pay\"\n[e1] button \"Cancel\"", "a page's words can't pass for one of Petal's ids", fake.text)
        let stacked = made([at("AXRow", 0, 0, 400), at("AXStaticText", 0, 0, 50, in: 0, value: "4532 0151"), at("AXStaticText", 60, 0, 50, in: 0, value: "1283 0366")],
                           redact: { UIMap.SecretIndex(["4532015112830366"]).matches($0) ? "(hidden)" : $0 })
        expect(stacked.controls.first?.name == "(hidden)" && stacked.told == [0, 1, 2], "what a control is called is checked as the text is", "\(stacked.controls)")
        let split = made([at("AXStaticText", 10, 80, 60, value: "4532 0151"), at("AXStaticText", 72, 80, 60, value: "1283 0366")],
                         redact: { UIMap.SecretIndex(["4532015112830366"]).parts($0).reduce($0) { $0.replacingOccurrences(of: $1, with: "(hidden)") } })
        expect(!split.text.contains("0366") && split.text.contains("(hidden)"), "a secret in two pieces side by side is hidden once they're one line", split.text)
    }

    static func numbers() {
        expect(UIMap.number("4") == 4 && UIMap.number(" 0,5 ") == 0.5 && UIMap.number("80%") == 80 && UIMap.number("four") == nil && UIMap.number("nan") == nil && UIMap.number("") == nil
               && UIMap.number("1,000") == 1000 && UIMap.number("12,500.5") == 12500.5 && UIMap.number("0,500") == 0.5,
               "a number for a slider or stepper")
        expect(UIMap.takesNumber(UINode(role: "AXSlider")) && !UIMap.takesNumber(UINode(role: "AXTextField")), "what takes one")
    }

    /// Which changes of a window an act goes on through.
    static func harmless() {
        let field = NSObject(), other = NSObject()
        func print(_ title: String = "Team", selection: String = "a", focused: AnyObject? = nil, focus: String = "f", held: String = "h", known: Bool = true) -> UIMap.Fingerprint {
            UIMap.Fingerprint(title: title, focus: focus, selection: selection, selectionKnown: known, focused: focused, held: held)
        }
        func ok(_ now: UIMap.Fingerprint, _ action: String = "press", role: String = "AXButton", sure: Bool = true, destructive: Bool = false,
                typedIn: Bool = false, inserts: Bool = false) -> Bool {
            UIMap.harmless(print(focused: field), now, UIMap.Held(action: action, role: role, sure: sure, destructive: destructive,
                                                                  typedIn: typedIn, inserts: inserts))
        }
        expect(ok(print("(3) Team", focused: field)) && ok(print("Team — Edited", focused: field)), "a count or an edited mark in the title")
        expect(!ok(print("Team 2", focused: field)) && !ok(print(selection: "b", focused: field)) && !ok(print(focused: field, known: false)),
               "another title, another selection, or one that can't be read: not harmless")
        expect(!ok(print("(3) Team", focused: field), sure: false), "never for a control that may be another")
        expect(!ok(print("(3) Team", focused: field), destructive: true), "never for one that deletes")
        expect(ok(print(focused: field, focus: "moved")) && !ok(print(focused: field, focus: "moved"), "type", role: "AXTextField", inserts: true),
               "a field that only moved, but not for text that goes in at the cursor")
        expect(!ok(print(focused: other)) && ok(print(focused: other), role: "AXTab") && ok(print(focused: other), "choose", role: "AXPopUpButton"),
               "the keyboard elsewhere: a button may mean something else, a tab or a choice doesn't")
        expect(!ok(print(focused: other), "type", role: "AXTextField") && !ok(print(focused: other), "focus", role: "AXTextField")
               && !ok(print(focused: field, held: "other words"), "type", role: "AXTextField"), "someone is in another field, or typing: Petal doesn't take the keyboard")
        expect(!ok(print(focused: other), "key") && !ok(print(focused: other), "menu") && !ok(print(focused: other), "fill"), "nor a key, a menu item or a fill")
        expect(UIMap.sameTitle(window: "● Notes", "Notes") && !UIMap.sameTitle(window: "(2024) Report", "(2025) Report") && UIMap.sameTitle(window: "(1,204) Mail", "(99+) Mail") && !UIMap.sameTitle(window: "", "Mail"),
               "titles alike but for a count or a mark")
        expect(UIMap.destructive(name: "Delete list…") && UIMap.destructive(name: "Listeyi sil") && UIMap.destructive(name: "Move to Trash") && !UIMap.destructive(name: "Save changes"),
               "names that delete, in the languages used most")
    }

    static func main() {
        menuWords()
        handOns()
        let window = CGRect(x: 0, y: 0, width: 800, height: 600)

        // Only actionable controls; a group counts only when it says it can be pressed.
        let mixed = [node("AXButton", "Export", order: 0), node("AXStaticText", "Hello", at: 40, order: 1),
                     node("AXGroup", "Card", at: 70, order: 2, pressable: true), node("AXGroup", "Box", at: 100, order: 3),
                     node("AXLink", "Docs", at: 130, order: 4)]
        let picked = UIMap.select(mixed, window: window).shown.map(\.title)
        expect(picked == ["Export", "Card", "Docs"], "actionable only", "\(picked)")

        // Visible before off-screen, enabled before greyed out, and the cap holds.
        var many: [UINode] = []
        for i in 0..<200 { many.append(node("AXButton", "B\(i)", at: CGFloat(i) * 25, order: i)) }   // past 600 is off the window
        let capped = UIMap.select(many, window: window)
        expect(capped.shown.count == 150, "capped at 150", "\(capped.shown.count)")
        expect(capped.left == 50, "says how many more", "\(capped.left)")
        expect(capped.shown.first?.title == "B0", "visible first, in order")
        let visibleCount = many.filter { UIMap.isVisible($0, window: window) }.count
        expect(capped.shown.prefix(visibleCount).allSatisfy { UIMap.isVisible($0, window: window) }, "visible ones lead")
        let small = UIMap.select([node("AXButton", "Off", order: 0, enabled: false), node("AXButton", "On", at: 40, order: 1),
                                  node("AXButton", "Far", at: 900, order: 2)], window: window, cap: 2)
        expect(small.shown.map(\.title) == ["Off", "On"], "greyed-out visible beats off-screen", "\(small.shown.map(\.title))")
        let tight = UIMap.select([node("AXButton", "Off", order: 0, enabled: false), node("AXButton", "On", at: 40, order: 1)], window: window, cap: 1)
        expect(tight.shown.map(\.title) == ["On"], "enabled beats greyed out", "\(tight.shown.map(\.title))")

        // Visible web page controls beat browser toolbar/sidebar chrome when capped.
        var browserNodes: [UINode] = []
        for i in 0..<10 { browserNodes.append(node("AXButton", "Tab \(i)", at: CGFloat(i) * 20, order: i)) }
        var pageButton = node("AXButton", "Submit", at: 200, order: 10)
        pageButton.web = true
        browserNodes.append(pageButton)
        let webFirst = UIMap.select(browserNodes, window: window, cap: 3)
        expect(webFirst.shown.contains(where: { $0.title == "Submit" }), "visible web control kept over toolbar chrome when capped", "\(webFirst.shown.map(\.title))")

        // Hidden inside a scroll area's clip.
        let clipped = node("AXButton", "Below", at: 400, order: 0, clip: CGRect(x: 0, y: 0, width: 800, height: 300))
        expect(!UIMap.isVisible(clipped, window: window), "outside its scroll area is hidden")
        expect(!UIMap.isVisible(UINode(role: "AXButton", frame: .zero), window: window), "no size is hidden")

        // A control repeating its wrapper once; find narrows.
        let twice = [node("AXCell", "Row", order: 0, pressable: true), node("AXButton", "Row", order: 1)]
        expect(UIMap.select(twice, window: window).shown.count == 1, "same place and name once")
        let found = UIMap.select(mixed, window: window, find: "doc")
        expect(found.shown.map(\.title) == ["Docs"], "find narrows", "\(found.shown.map(\.title))")

        // Never a password field's value, not even through find.
        let secret = node("AXTextField", "Password", order: 0, subrole: "AXSecureTextField", value: "hunter2")
        expect(UIMap.value(secret) == nil, "no password value")
        expect(UIMap.kind(secret) == "password field", "called a password field")
        expect(UIMap.select([secret], window: window, find: "hunter").shown.isEmpty, "find never matches a password")
        expect(UIMap.value(node("AXCheckBox", "Wrap", order: 0, value: "1")) == "on", "checkbox on")
        expect(UIMap.value(node("AXTextField", "Name", order: 0, value: String(repeating: "x", count: 300)))?.count == 120, "values truncated")
        expect(UIMap.name(UINode(role: "AXButton", label: "  Share\n  this ")) == "Share this", "label tidied")
        expect(UIMap.kind(node("AXRadioButton", order: 0, subrole: "AXTabButton")) == "tab", "tab")

        // Moved or not.
        expect(!UIMap.moved(CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 2, y: 1, width: 101, height: 100)), "a point or two is the same")
        expect(UIMap.moved(CGRect(x: 0, y: 0, width: 100, height: 100), CGRect(x: 30, y: 0, width: 100, height: 100)), "moved")

        // Menus.
        expect(UIMap.menuPath("File > Export…") == ["File", "Export…"], "menu path")
        expect(UIMap.menuPath("View › Show Sidebar") == ["View", "Show Sidebar"], "menu path ›")
        expect(UIMap.sameTitle("Export...", "Export…"), "dots are an ellipsis")
        expect(UIMap.sameTitle("export", "Export…"), "ellipsis optional")
        expect(!UIMap.sameTitle("Export", "Export as PDF…"), "not a prefix match")

        // Keys.
        let save = UIMap.parseKey("cmd-s")
        expect(save?.code == 1 && save?.flags == .maskCommand && save?.label == "⌘S", "cmd-s", "\(String(describing: save))")
        let shifted = UIMap.parseKey("cmd+shift+z")
        expect(shifted?.code == 6 && shifted?.flags.contains(.maskShift) == true && shifted?.label == "⇧⌘Z", "cmd+shift+z")
        expect(shifted?.menuModifiers == 1, "menu modifiers: shift with ⌘")
        expect(UIMap.parseKey("⌘⇧S")?.flags == [.maskCommand, .maskShift], "symbols")
        expect(UIMap.parseKey("return")?.code == 36, "return")
        expect(UIMap.parseKey("down")?.menuModifiers == 8, "no ⌘")
        expect(UIMap.parseKey("cmd--")?.code == 27, "cmd and minus")
        expect(UIMap.parseKey("cmd-+") == nil, "plus isn't a key here")
        expect(UIMap.parseKey("hyper-k") == nil, "unknown modifier")
        expect(UIMap.parseKey("cmd-") == nil, "no key")

        expect(UIMap.caption("press", name: "Export", kind: "button") == "Pressing Export", "caption")
        expect(UIMap.caption("type", name: "", kind: "search field") == "Typing in the search field", "caption without a name")

        // Vault secrets: whole, or 8 characters or more of one, never shown; short pieces and other text are.
        let vault = UIMap.SecretIndex(["sk-live-4f9a2b7c1d", "1234"])
        expect(vault.matches("sk-live-4f9a2b7c1d"), "a whole secret")
        expect(vault.matches("Bearer sk-live-4f9a2b7c1d please"), "a secret inside text")
        expect(vault.matches("token 4f9a2b7c"), "8 characters of a secret")
        expect(!vault.matches("4f9a2b7"), "7 characters aren't enough")
        expect(vault.matches("1234") && vault.matches(" 1234\n"), "a short secret, whole")
        expect(vault.matches("Room 1234") && vault.matches("PIN: 1234.") && vault.matches("(1234)"), "a short secret, as a word inside text")
        expect(!vault.matches("12345") && !vault.matches("01234"), "not run into other digits")
        expect(vault.matches("A1234B"), "4 digits may be a security code: caught next to letters too")
        expect(!vault.matches("123") && !vault.matches("Year 2024"), "nor a part of it, nor other numbers")
        let pins = UIMap.SecretIndex(["739251", "abc"])
        expect(pins.matches("Door PIN: 739251"), "a six-digit PIN inside text")
        expect(!pins.matches("7392510") && !pins.matches("Ref 739251x"), "a PIN inside a longer number or word isn't")
        expect(pins.matches("abc") && !pins.matches("abc def"), "under 4 characters: only the whole text")
        expect(!vault.matches("Inbox"), "other text")
        expect(!UIMap.SecretIndex([]).matches("anything"), "an empty vault matches nothing")

        let filled = node("AXTextField", "Notes", order: 0, value: "use sk-live-4f9a2b7c1d here")
        let shown = UIMap.redact(filled) { vault.matches($0) }
        expect(shown.value == UIMap.hidden && UIMap.value(shown) == UIMap.hidden, "a vault secret in a field is hidden", shown.value)
        expect(shown.title == "Notes", "its name stays")
        var titled = node("AXButton", "Copy sk-live-4f9a2b7c1d", order: 0)
        titled = UIMap.redact(titled) { vault.matches($0) }
        expect(titled.title == UIMap.hidden, "a vault secret in a name is hidden")
        var token = node("AXTextField", "API token", order: 0, value: "ghp_abc")
        token = UIMap.redact(token) { _ in false }
        expect(token.value == UIMap.hidden, "a token field's value is hidden")
        var keyed = UINode(role: "AXTextField", identifier: "passwordInput", value: "hunter2")
        keyed = UIMap.redact(keyed) { _ in false }
        expect(keyed.value == UIMap.hidden, "a field whose identifier says password is hidden")
        let plain = UIMap.redact(node("AXTextField", "Subject", order: 0, value: "Lunch")) { vault.matches($0) }
        expect(plain.value == "Lunch", "an ordinary value stays")
        expect(UIMap.select([shown], window: window, find: "sk-live").shown.isEmpty, "find never matches a hidden value")

        // Has the window changed since petal_ui?
        let then = UIMap.fingerprint(title: "Inbox", focusRole: "AXTable", focusSubrole: "", focusValue: "", selected: ["#3 Lunch on Friday"])
        expect(UIMap.changed(then, then) == nil, "the same window")
        let other = UIMap.fingerprint(title: "Inbox", focusRole: "AXTable", focusSubrole: "", focusValue: "", selected: ["#4 Invoice"])
        expect(UIMap.changed(then, other)?.contains("selected") == true, "another email selected", "\(String(describing: UIMap.changed(then, other)))")
        let renamed = UIMap.fingerprint(title: "Sent", focusRole: "AXTable", focusSubrole: "", focusValue: "", selected: ["#3 Lunch on Friday"])
        expect(UIMap.changed(then, renamed)?.contains("title") == true, "another title")
        let typing = UIMap.fingerprint(title: "Inbox", focusRole: "AXTextField", focusSubrole: "", focusValue: "a", selected: ["#3 Lunch on Friday"])
        expect(UIMap.changed(then, typing)?.contains("keyboard") == true, "another control has the keyboard")
        // Typing in batches never cuts a character in two.
        for text in ["Thanks so much 😀", "Aile: 👨‍👩‍👧‍👦👨‍👩‍👧‍👦 ve 🇹🇷", String(repeating: "é😀", count: 20), "plain ascii text that is long enough"] {
            let parts = UIMap.batches(text)
            expect(parts.allSatisfy { String(utf16CodeUnits: $0, count: $0.count).utf16.count == $0.count && String(decoding: $0, as: UTF16.self).unicodeScalars.allSatisfy { $0 != "\u{FFFD}" } },
                   "no batch holds half a character", text)
            expect(parts.map { String(decoding: $0, as: UTF16.self) }.joined() == text, "the batches make the text again", text)
            expect(parts.allSatisfy { $0.count <= 16 || String(decoding: $0, as: UTF16.self).count == 1 }, "16 units at most, or one long character", text)
        }
        // A long draft: an edit past the first 200 characters, or the caret moving, is a change.
        let draft = String(repeating: "Dear team, ", count: 40)
        let before = UIMap.fingerprint(title: "Draft", focusRole: "AXTextArea", focusSubrole: "", focusValue: draft, focusRange: "10,0")
        let edited = UIMap.fingerprint(title: "Draft", focusRole: "AXTextArea", focusSubrole: "", focusValue: draft + "PS", focusRange: "10,0")
        expect(UIMap.changed(before, edited) != nil, "an edit at the end of a long draft")
        let moved = UIMap.fingerprint(title: "Draft", focusRole: "AXTextArea", focusSubrole: "", focusValue: draft, focusRange: "300,5")
        expect(UIMap.changed(before, moved) != nil, "the caret or selection moved")
        expect(UIMap.changed(before, UIMap.fingerprint(title: "Draft", focusRole: "AXTextArea", focusSubrole: "", focusValue: draft, focusRange: "10,0")) == nil,
               "the same draft, caret and all")
        let spaced = UIMap.fingerprint(title: "  Inbox ", focusRole: "AXTable", focusSubrole: "", focusValue: "", selected: ["#3  Lunch on\nFriday"])
        expect(UIMap.changed(then, spaced) == nil, "whitespace isn't a change")
        let secret1 = UIMap.fingerprint(title: "Log in", focusRole: "AXTextField", focusSubrole: "AXSecureTextField", focusValue: "a", selected: [])
        let secret2 = UIMap.fingerprint(title: "Log in", focusRole: "AXTextField", focusSubrole: "AXSecureTextField", focusValue: "ab", selected: [])
        expect(secret1 == secret2 && !secret1.focus.contains("a="), "a password field's value isn't kept")
        // Two empty fields alike: told apart by where they are, the app's name for them, and the element itself.
        let to = UIMap.fingerprint(title: "New Message", focusRole: "AXTextField", focusSubrole: "", focusValue: "",
                                   focusFrame: CGRect(x: 80, y: 60, width: 400, height: 22), selected: [])
        let cc = UIMap.fingerprint(title: "New Message", focusRole: "AXTextField", focusSubrole: "", focusValue: "",
                                   focusFrame: CGRect(x: 80, y: 90, width: 400, height: 22), selected: [])
        expect(UIMap.changed(to, cc)?.contains("keyboard") == true, "another empty field, elsewhere")
        let named = UIMap.fingerprint(title: "New Message", focusRole: "AXTextField", focusSubrole: "", focusValue: "", focusIdentifier: "cc",
                                      focusFrame: CGRect(x: 80, y: 60, width: 400, height: 22), selected: [])
        expect(UIMap.changed(to, named) != nil, "another empty field, named otherwise by its app")
        let first = NSObject(), second = NSObject()
        let here = UIMap.fingerprint(title: "T", focusRole: "AXTextField", focusSubrole: "", focusValue: "", focused: first, selected: [])
        let there = UIMap.fingerprint(title: "T", focusRole: "AXTextField", focusSubrole: "", focusValue: "", focused: second, selected: [])
        expect(UIMap.changed(here, there) != nil && here != there, "another element in the same place")
        expect(UIMap.changed(here, UIMap.fingerprint(title: "T", focusRole: "AXTextField", focusSubrole: "", focusValue: "", focused: first, selected: [])) == nil,
               "the same element")

        // Every selected row counts, not only the first five; a count that can't be read isn't known.
        let fiveRows = (1...5).map { "#\($0) File \($0).pdf" }
        let five = UIMap.fingerprint(title: "Downloads", focusRole: "", focusSubrole: "", focusValue: "",
                                     selection: UIMap.selection([UIMap.Selected(count: 5, rows: fiveRows)]))
        let six = UIMap.fingerprint(title: "Downloads", focusRole: "", focusSubrole: "", focusValue: "",
                                    selection: UIMap.selection([UIMap.Selected(count: 6, rows: fiveRows + ["#6||||"])]))
        expect(UIMap.changed(five, six)?.contains("selected") == true, "a sixth row selected is a change")
        let manyRows = (1...40).map { "#\($0)" }
        var swapped = manyRows
        swapped[30] = "#99"
        let a = UIMap.selection([UIMap.Selected(count: 40, rows: manyRows)])
        let b = UIMap.selection([UIMap.Selected(count: 40, rows: swapped)])
        expect(a.text != b.text && a.known && b.known, "another row deep in a big selection is a change")
        expect(UIMap.selection([UIMap.Selected(count: 40, rows: manyRows)]).text == a.text, "the same rows, the same print")
        let unread = UIMap.selection([UIMap.Selected(count: nil)])
        expect(!unread.known, "a count that couldn't be read isn't known")
        expect(!UIMap.selection([UIMap.Selected(count: 40, rows: Array(manyRows.prefix(12)), complete: false)]).known, "out of time isn't known")
        let rowsAtCap = (1...UIMap.rowCap).map { "#\($0)" }
        expect(!UIMap.selection([UIMap.Selected(count: 600, rows: rowsAtCap)]).known, "past the cap isn't known")
        expect(UIMap.selection([UIMap.Selected(count: 600, rows: rowsAtCap)]).text == UIMap.selection([UIMap.Selected(count: 600, rows: Array(rowsAtCap.prefix(5)) + ["changed"])]).text,
               "past the cap, a change beyond the first rows can't be seen: so it isn't known")
        expect(UIMap.selection([UIMap.Selected(count: UIMap.rowCap, rows: rowsAtCap)]).known, "up to the cap, read whole, is known")
        expect(!UIMap.selection([UIMap.Selected(count: 40, rows: Array(manyRows.prefix(39)))]).known, "rows short of the count aren't known")
        expect(UIMap.unsure(UIMap.fingerprint(title: "t", focusRole: "", focusSubrole: "", focusValue: "", selection: UIMap.selection([UIMap.Selected(count: 600, rows: rowsAtCap)])),
                            UIMap.fingerprint(title: "t", focusRole: "", focusSubrole: "", focusValue: "", selection: UIMap.selection([UIMap.Selected(count: 600, rows: rowsAtCap)])),
                            destructive: true, age: 60) != nil, "Delete on 600 selected rows only straight after a look")
        expect(UIMap.selection([]).known && UIMap.selection([UIMap.Selected(count: 0)]).known, "nothing selected is known")

        // Destructive menu items and keys need a fresh look while the selection isn't known.
        expect(UIMap.destructive(menu: "File › Move to Trash") && UIMap.destructive(menu: "Edit › Delete")
               && UIMap.destructive(menu: "File › Close Window") && UIMap.destructive(menu: "Mail › Quit Mail"), "destructive menu items")
        expect(!UIMap.destructive(menu: "File › Export…") && !UIMap.destructive(menu: "Edit › Copy") && !UIMap.destructive(menu: nil),
               "other menu items aren't")
        for text in ["delete", "cmd-delete", "cmd-backspace", "forwarddelete", "cmd-w", "cmd-q", "cmd-shift-w", "cmd-option-w"] {
            expect(UIMap.parseKey(text).map(UIMap.destructive(key:)) == true, "destructive key \(text)")
        }
        for text in ["cmd-s", "return", "w", "cmd-c", "down"] {
            expect(UIMap.parseKey(text).map(UIMap.destructive(key:)) == false, "not destructive: \(text)")
        }
        let unknownNow = UIMap.fingerprint(title: "Downloads", focusRole: "", focusSubrole: "", focusValue: "", selection: unread)
        expect(UIMap.unsure(five, unknownNow, destructive: true, age: 60) != nil, "unknown selection, old look: refused")
        expect(UIMap.unsure(unknownNow, unknownNow, destructive: true, age: 3) == nil, "unknown selection, fresh look: goes")
        expect(UIMap.unsure(unknownNow, unknownNow, destructive: false, age: 60) == nil, "not destructive: goes")
        expect(UIMap.unsure(five, five, destructive: true, age: 600) == nil, "known selection: goes")

        // Copy, Cut and Paste: by key, by a menu item's shortcut (any language), by the app's own name, by words.
        func keyClip(_ text: String) -> UIMap.Clip? { UIMap.parseKey(text).flatMap(UIMap.clip(key:)) }
        expect(["cmd-c", "cmd-x", "cmd-shift-c", "⌘C"].allSatisfy { keyClip($0) == .copy }, "copy keys")
        expect(["c", "ctrl-c", "cmd-s"].allSatisfy { keyClip($0) == nil } && keyClip("cmd-v") == .paste, "not copy keys")
        expect(["cmd-v", "cmd-shift-alt-v", "⌘V"].allSatisfy { keyClip($0) == .paste }, "paste keys")
        expect(["v", "ctrl-v"].allSatisfy { keyClip($0) == nil }, "not paste keys")
        expect(UIMap.clip(shortcut: "V") == .paste && UIMap.clip(shortcut: "V", modifiers: 3) == .paste, "⌘V and ⌥⇧⌘V paste")
        expect(UIMap.clip(shortcut: "C") == .copy && UIMap.clip(shortcut: "X") == .copy, "⌘C and ⌘X copy")
        expect(UIMap.clip(shortcut: "V", modifiers: 8) == nil && UIMap.clip(shortcut: "S") == nil && UIMap.clip(shortcut: nil) == nil, "no ⌘, or another key")
        // A menu item's shortcut beats its words: Turkish, Japanese, or a title that says nothing.
        expect(UIMap.clip(menuItem: "Düzen › Yapıştır", character: "V") == .paste, "Yapıştır with ⌘V")
        expect(UIMap.clip(menuItem: "Édition › Bidule", character: "V", modifiers: 3) == .paste, "any title with ⌥⇧⌘V")
        expect(UIMap.clip(menuItem: "File › Save", character: "S") == nil, "⌘S is neither")
        expect(UIMap.clip(menuItem: "Edit › Something", identifier: "pasteAsPlainText:") == .paste, "a paste selector")
        expect(UIMap.clip(menuItem: "Edit › Something", identifier: "cut:") == .copy && UIMap.clip(identifier: "copy:") == .copy, "copy and cut selectors")
        expect(UIMap.clip(identifier: "paste-button") == .paste && UIMap.clip(identifier: "PasteButton") == .paste, "a web page's or app's paste button")
        expect(UIMap.clip(identifier: "_NS:123") == nil && UIMap.clip(identifier: "shortcutsButton") == nil && UIMap.clip(identifier: "copyright") == nil
               && UIMap.clip(identifier: "NSPasteboardHistory") == nil, "other identifiers")
        // Words, as a fallback, in the languages macOS speaks most.
        let pasteTitles = ["Edit › Paste", "Edit › Paste and Match Style", "Düzen › Yapıştır", "DÜZEN › YAPIŞTIR", "Bearbeiten › Einsetzen",
                           "Bearbeiten › Einfügen", "Édition › Coller", "Edición › Pegar", "Modifica › Incolla", "Editar › Colar",
                           "Wijzig › Plakken", "編集 › ペースト", "編集 › 貼り付け", "编辑 › 粘贴", "편집 › 붙여넣기", "Правка › Вставить",
                           "Edit › Paste…"]
        for title in pasteTitles { expect(UIMap.clip(title: title) == .paste, "paste: \(title)", "\(String(describing: UIMap.clip(title: title)))") }
        let copyTitles = ["Edit › Copy", "Edit › Cut", "Edit › Copy Link", "Düzen › Kopyala", "Düzen › Kes", "Bearbeiten › Kopieren",
                          "Bearbeiten › Ausschneiden", "Édition › Copier", "Édition › Couper", "Edición › Copiar", "Edición › Cortar",
                          "Modifica › Copia", "Modifica › Taglia", "Editar › Recortar", "Wijzig › Kopiëren", "Wijzig › Knippen",
                          "編集 › コピー", "編集 › カット", "编辑 › 拷贝", "编辑 › 复制", "编辑 › 剪切", "편집 › 복사", "편집 › 잘라내기",
                          "Правка › Скопировать", "Правка › Копировать", "Правка › Вырезать"]
        for title in copyTitles { expect(UIMap.clip(title: title) == .copy, "copy: \(title)", "\(String(describing: UIMap.clip(title: title)))") }
        for title in ["File › Duplicate", "File › Export…", "Edit › Select All", "Düzen › Tümünü Seç", "Format › Pasteboard", nil] as [String?] {
            expect(UIMap.clip(title: title) == nil, "neither: \(title ?? "nil")")
        }
        // Buttons: the app's own name, then the title, description and help.
        expect(UIMap.clip(control: UINode(role: "AXButton", label: "Yapıştır")) == .paste, "a Turkish Paste button")
        expect(UIMap.clip(control: UINode(role: "AXButton", identifier: "paste:")) == .paste, "a toolbar button by its selector")
        expect(UIMap.clip(control: UINode(role: "AXButton", help: "Copy")) == .copy, "a Copy button by its help")
        expect(UIMap.clip(control: UINode(role: "AXButton", title: "Send")) == nil, "an ordinary button")
        expect(UIMap.mightPaste(UINode(role: "AXButton", help: "Quick paste from the clipboard")), "might paste: a word anywhere")
        expect(UIMap.mightPaste(UINode(role: "AXButton", label: "クリップボードから貼り付け")), "might paste: inside Japanese text")
        expect(!UIMap.mightPaste(UINode(role: "AXButton", title: "Clipboard history")), "might paste: not every clipboard button")
        expect(UIMap.mightCopy(UINode(role: "AXButton", title: "Click to copy API key")), "might copy: a word anywhere")
        expect(UIMap.clip(control: UINode(role: "AXButton", title: "Click to copy API key")) == nil, "might copy: what clip can't tell")
        expect(UIMap.mightCopy(UINode(role: "AXButton", label: "API anahtarını kopyala")), "might copy: Turkish, last word")
        expect(UIMap.mightCopy(UINode(role: "AXButton", help: "Zum Kopieren klicken")), "might copy: German, in the help")
        expect(UIMap.mightCopy(UINode(role: "AXButton", label: "Cut selection")), "might copy: cut")
        expect(UIMap.mightCopy(UINode(role: "AXButton", identifier: "copyApiKeyButton")), "might copy: the app's own name")
        expect(UIMap.mightCopy(UINode(role: "AXButton", identifier: "btn-kopyala")), "might copy: an identifier in another language")
        expect(UIMap.mightCopy(UINode(role: "AXButton", title: "APIキーをコピーする")), "might copy: inside Japanese text")
        expect(UIMap.mightCopy(UINode(role: "AXButton", title: "Clé API (cliquer pour copier)")), "might copy: French")
        expect(!UIMap.mightCopy(UINode(role: "AXButton", title: "Shortcuts")), "might copy: not inside another word")
        expect(!UIMap.mightCopy(UINode(role: "AXButton", title: "Show API key")), "might copy: an ordinary button")
        expect(!UIMap.mightPaste(UINode(role: "AXButton", title: "Click to copy")), "a copy button doesn't paste")

        // After a copy-like press: only the press's own copy is looked at, and cleared only while it's still that copy.
        expect(UIMap.copyWatch(start: 7, now: 7, input: false) == .wait, "copy watch: unchanged waits")
        expect(UIMap.copyWatch(start: 7, now: 8, input: false) == .look, "copy watch: one step looks")
        expect(UIMap.copyWatch(start: 7, now: 9, input: false) == .leave, "copy watch: two steps leave it")
        expect(UIMap.copyWatch(start: 7, now: 6, input: false) == .leave, "copy watch: backwards leaves it")
        expect(UIMap.copyWatch(start: 7, now: 7, input: true) == .leave && UIMap.copyWatch(start: 7, now: 8, input: true) == .leave,
               "copy watch: the person's input leaves it")
        expect(UIMap.copyWatch(start: Int.max, now: Int.min, input: false) == .look, "copy watch: the count wrapping")
        expect(UIMap.clearsCopy(start: 7, seen: 8, now: 8, input: false, secret: true), "clears: the press's secret")
        expect(!UIMap.clearsCopy(start: 7, seen: 8, now: 8, input: false, secret: false), "clears: not without a secret")
        expect(!UIMap.clearsCopy(start: 7, seen: 8, now: 9, input: false, secret: true), "clears: not once copied over")
        expect(!UIMap.clearsCopy(start: 7, seen: 9, now: 9, input: false, secret: true), "clears: not two steps on")
        expect(!UIMap.clearsCopy(start: 7, seen: 8, now: 8, input: true, secret: true), "clears: not after the person's input")

        // A control whose meaning changed (Mute became Unmute while the person was asked) is never pressed.
        let mute = UIMap.meaning(role: "AXButton", subrole: "", title: "Mute", label: "")
        expect(UIMap.changed(mute, UIMap.meaning(role: "AXButton", subrole: "", title: "  Mute ", label: "")) == nil, "meaning: the same, spaces aside")
        let unmute = UIMap.changed(mute, UIMap.meaning(role: "AXButton", subrole: "", title: "Unmute", label: ""))
        expect(unmute == "That control changed (it now says Unmute); look again with petal_ui.", "meaning: Mute became Unmute", unmute ?? "nil")
        let described = UIMap.meaning(role: "AXButton", subrole: "", title: "", label: "Microphone on")
        expect(UIMap.changed(described, UIMap.meaning(role: "AXButton", subrole: "", title: "", label: "Microphone off"))?.contains("Microphone off") == true,
               "meaning: its description changed")
        let on = UIMap.meaning(role: "AXCheckBox", subrole: "AXSwitch", title: "Wi-Fi", label: "", value: "1")
        let off = UIMap.changed(on, UIMap.meaning(role: "AXCheckBox", subrole: "AXSwitch", title: "Wi-Fi", label: "", value: "0"))
        expect(off == "That control changed (it's off now); look again with petal_ui.", "meaning: a switch turned off", off ?? "nil")
        let toggle = UIMap.meaning(role: "AXButton", subrole: "AXToggle", title: "Bold", label: "", value: "0")
        expect(UIMap.changed(toggle, UIMap.meaning(role: "AXButton", subrole: "AXToggle", title: "Bold", label: "", value: "1")) != nil, "meaning: a toggle's state")
        expect(UIMap.meaning(role: "AXButton", subrole: "", title: "Send", label: "", value: "3").state.isEmpty
               && UIMap.meaning(role: "AXTextField", subrole: "", title: "", label: "To", value: "a@b.c").state.isEmpty,
               "meaning: only a toggle's value counts")
        let kind = UIMap.changed(mute, UIMap.meaning(role: "AXCheckBox", subrole: "", title: "Mute", label: ""))
        expect(kind?.contains("checkbox") == true, "meaning: its kind changed", kind ?? "nil")
        expect(UIMap.changed(mute, UIMap.meaning(role: "AXButton", subrole: "", title: "", label: ""))?.contains("no name") == true, "meaning: its name went")
        let leaked = UIMap.changed(mute, UIMap.meaning(role: "AXButton", subrole: "", title: "Copy sk-live-4f9a2b7c1d", label: ""),
                                   secret: { $0.contains("sk-live") })
        expect(leaked?.contains("sk-live") == false && leaked?.contains(UIMap.hidden) == true, "meaning: a secret is never repeated", leaked ?? "nil")

        // The clipboard, a window's title or a selection: the secrets go, the rest stays.
        expect(vault.redacted("sk-live-4f9a2b7c1d") == UIMap.hidden, "a whole secret, hidden")
        expect(vault.redacted("KEY=sk-live-4f9a2b7c1d\nNAME=petal") == "KEY=\(UIMap.hidden)\nNAME=petal", "a secret among lines",
               vault.redacted("KEY=sk-live-4f9a2b7c1d\nNAME=petal"))
        expect(vault.redacted("part 4f9a2b7c1d end") == "part \(UIMap.hidden) end", "part of a long secret")
        expect(vault.redacted("Room 1234, floor 2") == "Room \(UIMap.hidden), floor 2", "a short secret as a word")
        expect(vault.redacted("12345 and 2024") == "12345 and 2024", "not run into other digits")
        expect(pins.redacted("Door PIN: 739251") == "Door PIN: \(UIMap.hidden)", "a PIN inside text")
        expect(vault.redacted("Inbox") == "Inbox" && UIMap.SecretIndex([]).redacted("1234") == "1234", "nothing else changes")
        expect(!vault.matches(vault.redacted("a sk-live-4f9a2b7c1d b 1234 c")), "what's left never matches")

        // All of a long text is searched, not its first part: a big log with a key near its end.
        let line = "2026-11-07 12:00:01 INFO request handled in 12ms path=/api/v1/things user=abc\n"
        let log = String(repeating: line, count: 900_000 / line.count)
        expect(vault.check(log) == .clean && !vault.matches(log), "a long log without secrets")
        expect(vault.check(log + "KEY=sk-live-4f9a2b7c1d") == .secret, "a secret past 20,000 characters, at the end")
        expect(vault.check(log + "part 4f9a2b7c") == .secret, "8 characters of a secret, at the end")
        expect(vault.check(log + "PIN 1234") == .secret && vault.check(log + "PIN 12345") == .clean, "a short secret as a word, at the end")
        expect(vault.check(String(log.prefix(20_000 - 5)) + "sk-live-4f9a2b7c1d" + log) == .secret, "a secret across character 20,000")
        expect(vault.redacted(log + "KEY=sk-live-4f9a2b7c1d") == log + "KEY=\(UIMap.hidden)", "redacted at the end of a long log")
        let started = Date()
        _ = vault.check(log + "x")
        _ = vault.redacted(log + "x")
        let took = Date().timeIntervalSince(started)
        expect(took < 0.5, "a 900 KB log is searched and redacted quickly", "\(took) s")
        // Past about 1 MB nothing is searched: it counts as a secret, is too long to move, and is hidden whole.
        let huge = String(repeating: line, count: (UIMap.SecretIndex.limit / line.utf8.count) + 1)
        expect(vault.check(huge) == .tooLong && vault.matches(huge) && vault.redacted(huge) == UIMap.hidden, "too long to check")
        expect(UIMap.SecretIndex([]).check(huge) == .clean, "an empty vault has nothing to find")
        // Characters, not bytes: a secret among emoji and accents, and one with them in it.
        let wide = UIMap.SecretIndex(["clé-👩‍💻-ñandú"])
        expect(wide.check("🎉🎉 note: clé-👩‍💻-ñandú 🎉") == .secret, "a secret with emoji and accents, inside text")
        expect(wide.check("-👩‍💻-ñandú") == .secret && wide.check("clé-👩‍💻-ñan") == .secret, "8 characters of it, either end")
        expect(wide.check("clé-👩-ñandú") == .clean, "not with another character in it")
        expect(wide.redacted("x clé-👩‍💻-ñandú y") == "x \(UIMap.hidden) y", "redacted by characters")

        // A picture between two reads of a window: each secret part covered from where it was to where it is.
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let field = CGRect(x: 100, y: 200, width: 200, height: 24)
        let still = UIMap.blackouts(before: [(1, field)], after: [(1, field)], window: frame)
        expect(still == [field], "a field that stayed is covered where it is", "\(String(describing: still))")
        let scrolled = field.offsetBy(dx: 0, dy: -80)
        let between = UIMap.blackouts(before: [(1, field)], after: [(1, scrolled)], window: frame)
        expect(between == [field.union(scrolled)] && between?[0].contains(CGRect(x: 100, y: 150, width: 200, height: 24)) == true,
               "scrolled a little: covered all the way between", "\(String(describing: between))")
        expect(UIMap.blackouts(before: [(1, field)], after: [(1, field.offsetBy(dx: 0, dy: -200))], window: frame) == nil,
               "scrolled more than a quarter of the window: no picture")
        expect(UIMap.blackouts(before: [(1, field)], after: [(1, field.offsetBy(dx: 250, dy: 0))], window: frame) == nil,
               "moved sideways more than a quarter: no picture")
        expect(UIMap.blackouts(before: [(1, field)], after: [], window: frame) == nil, "gone meanwhile: no picture")
        expect(UIMap.blackouts(before: [], after: [(2, field)], window: frame) == nil, "appeared meanwhile: no picture")
        expect(UIMap.blackouts(before: [(1, field)], after: [(2, field)], window: frame) == nil, "another element where it was: no picture")
        let two = UIMap.blackouts(before: [(1, field), (2, field.offsetBy(dx: 0, dy: 40))],
                                  after: [(2, field.offsetBy(dx: 0, dy: 30)), (1, field.offsetBy(dx: 0, dy: -10))], window: frame)
        expect(two?.count == 2 && two?[0] == field.union(field.offsetBy(dx: 0, dy: -10)), "matched by element, not by order", "\(String(describing: two))")
        let pieces = UIMap.blackouts(before: [(3, field), (3, field.offsetBy(dx: 210, dy: 0))], after: [(3, field), (3, field.offsetBy(dx: 210, dy: 0))], window: frame)
        expect(pieces?.count == 1, "an element found twice in a read is one part")
        expect(UIMap.blackouts(before: [], after: [], window: frame) == [], "nothing secret: nothing covered")

        wholeSpan()
        outline()
        harmless()
        numbers()

        // Petal's own windows are never read or used: the refusal says where a document's and a note's words are.
        expect(UIMap.petalsOwn(getpid()) == UIMap.ownWords && UIMap.petalsOwn(4242, petal: 4242) != nil, "Petal's own process is refused, in words")
        expect(UIMap.petalsOwn(getpid() + 1) == nil && UIMap.petalsOwn(4242, petal: 4243) == nil, "any other app is read as before")
        expect(UIMap.ownWords.contains("petal_view") && UIMap.ownWords.contains("petal_note_read"), "and names the tools that give those words")

        print("UIMap: \(passed) passed, \(failures) failed")
        if failures > 0 { exit(1) }
    }
}
