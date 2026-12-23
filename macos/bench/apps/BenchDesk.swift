import AppKit
import WebKit

// The made-up app macos/bench/apps.py gives a model tasks in: one window off every screen, never in front, with the
// kinds of controls that are hard to use without seeing them (rows whose words are in their cells, switches and
// fields named only by the words beside them, pop-up menus, a page, a window that keeps changing). What was done goes
// into a JSON file, which is how a task is judged: never by what the model says it did, except where the task asks for
// an answer. Everything in it is made up.
//
//   BenchDesk <scene> <state file>

let arguments = CommandLine.arguments
guard arguments.count == 3 else { print("BenchDesk <settings|mail|form|web|live> <state file>"); exit(2) }
let scene = arguments[1]

@MainActor final class State {
    static var values: [String: Any] = [:]
    static func set(_ key: String, _ value: Any) {
        values[key] = value
        try? JSONSerialization.data(withJSONObject: values, options: [.sortedKeys]).write(to: URL(fileURLWithPath: arguments[2]), options: .atomic)
    }
}

/// Stays where it's put: macOS would bring a window off every screen back onto one.
final class Window: NSWindow {
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class Flipped: NSView { override var isFlipped: Bool { true } }

@MainActor final class Handler: NSObject {
    let run: (Any?) -> Void
    init(_ run: @escaping (Any?) -> Void) { self.run = run }
    @objc func fire(_ sender: Any?) { run(sender) }
}

@MainActor class Scene: NSObject {
    let root = Flipped(frame: NSRect(x: 0, y: 0, width: 900, height: 620))
    var handlers: [Handler] = []
    var window: NSWindow!
    func build() {}

    @discardableResult func add<V: NSView>(_ view: V, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, in parent: NSView? = nil) -> V {
        view.frame = NSRect(x: x, y: y, width: w, height: h)
        (parent ?? root).addSubview(view)
        return view
    }
    @discardableResult func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 300, in parent: NSView? = nil) -> NSTextField {
        add(NSTextField(labelWithString: text), x, y, w, 20, in: parent)
    }
    func on(_ control: NSControl, _ run: @escaping (Any?) -> Void) {
        let handler = Handler(run)
        handlers.append(handler)
        control.target = handler
        control.action = #selector(Handler.fire(_:))
    }
    @discardableResult func button(_ title: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 110, in parent: NSView? = nil, _ run: @escaping () -> Void) -> NSButton {
        let made = NSButton(title: title, target: nil, action: nil)
        on(made) { _ in run() }
        return add(made, x, y, w, 28, in: parent)
    }
    @discardableResult func popup(_ items: [String], _ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 180, in parent: NSView? = nil, _ run: @escaping (String) -> Void) -> NSPopUpButton {
        let made = NSPopUpButton(frame: .zero, pullsDown: false)
        made.addItems(withTitles: items)
        on(made) { _ in run(made.titleOfSelectedItem ?? "") }
        return add(made, x, y, w, 26, in: parent)
    }
    @discardableResult func toggle(_ on: Bool, _ x: CGFloat, _ y: CGFloat, in parent: NSView? = nil, _ run: @escaping (Bool) -> Void) -> NSSwitch {
        let made = NSSwitch()
        made.state = on ? .on : .off
        self.on(made) { _ in run(made.state == .on) }
        return add(made, x, y, 40, 24, in: parent)
    }
}

/// A list whose rows say what they are only in their cells, as most apps' lists do.
@MainActor final class List: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var rows: [[String]]
    let table = NSTableView()
    let scroll = NSScrollView()
    var picked: (Int) -> Void = { _ in }
    init(_ rows: [[String]], widths: [CGFloat]) {
        self.rows = rows
        super.init()
        for (index, width) in widths.enumerated() {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("\(index)"))
            column.width = width
            table.addTableColumn(column)
        }
        table.headerView = nil
        table.rowHeight = 28
        table.dataSource = self
        table.delegate = self
        scroll.documentView = table
        scroll.hasVerticalScroller = true
    }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        let cell = NSTableCellView()
        let text = NSTextField(labelWithString: rows[row][Int(column?.identifier.rawValue ?? "0") ?? 0])
        text.frame = NSRect(x: 4, y: 4, width: (column?.width ?? 100) - 8, height: 18)
        cell.addSubview(text)
        cell.textField = text
        return cell
    }
    func tableViewSelectionDidChange(_ notification: Notification) { if table.selectedRow >= 0 { picked(table.selectedRow) } }
}

@MainActor final class SettingsScene: Scene {
    let panes = ["General", "Display", "Sound", "Storage", "Updates"]
    let pane = Flipped()
    lazy var list = List(panes.map { [$0] }, widths: [180])
    override func build() {
        window.title = "Desk Settings"
        add(list.scroll, 0, 0, 200, 620)
        add(pane, 210, 0, 690, 620)
        list.picked = { [unowned self] in show(panes[$0]) }
        list.table.selectRowIndexes([0], byExtendingSelection: false)
        show("General")
    }
    func show(_ name: String) {
        pane.subviews.forEach { $0.removeFromSuperview() }
        State.set("pane", name)
        label(name, 20, 14, in: pane).font = .boldSystemFont(ofSize: 16)
        switch name {
        case "General":
            label("Computer name", 20, 60, 160, in: pane)
            let field = add(NSTextField(string: "Desk 4"), 190, 58, 220, 24, in: pane)
            label("Language", 20, 100, 160, in: pane)
            popup(["English", "Türkçe", "Deutsch", "Français"], 190, 98, in: pane) { State.set("language", $0) }
            button("Apply", 190, 150, in: pane) { State.set("name", field.stringValue) }
            button("Revert", 310, 150, in: pane) { field.stringValue = "Desk 4" }
        case "Display":
            for (index, item) in [("True Tone", true), ("Automatic brightness", true), ("Night Shift", false)].enumerated() {
                label(item.0, 20, 60 + CGFloat(index) * 40, in: pane)
                toggle(item.1, 360, 58 + CGFloat(index) * 40, in: pane) { State.set(item.0, $0) }
            }
        case "Sound":
            label("Alert sound", 20, 60, 160, in: pane)
            popup(["Boop", "Breeze", "Glass", "Sonar"], 190, 58, in: pane) { State.set("alert", $0) }
            label("Output device", 20, 100, 160, in: pane)
            popup(["Built-in speakers", "Studio monitor"], 190, 98, in: pane) { State.set("output", $0) }
        case "Storage":
            label("212 GB of 494 GB used", 20, 60, in: pane)
            label("Documents: 61 GB", 20, 90, in: pane)
            label("Photos: 118 GB", 20, 120, in: pane)
            button("Manage…", 20, 160, in: pane) { State.set("manage", true) }
        default:
            for (index, item) in ["Check for updates", "Download new updates", "Install security fixes"].enumerated() {
                label(item, 20, 60 + CGFloat(index) * 40, in: pane)
                toggle(false, 360, 58 + CGFloat(index) * 40, in: pane) { State.set(item, $0) }
            }
        }
    }
}

@MainActor final class MailScene: Scene {
    var messages = [
        ["Ada Kaya", "Tomorrow", "Can we meet at the café at 10?"], ["Mira Holt", "Invoice 2207", "The total is $1,480, due on the 30th."],
        ["Mira Holt", "Invoice 2198", "The total is $920, paid. Thank you!"], ["Jonas Weber", "Old slides", "You can throw these away."],
        ["Skylark Air", "Flight change", "Your flight now leaves at 14:35."], ["The Weekly Leaf", "Newsletter", "Five plants for a dark room."],
        ["Jonas Berg", "Garden plan", "Here is the plan for the north bed."],
    ]
    lazy var list = List(messages.map { [$0[0], $0[1]] }, widths: [150, 200])
    let body = Flipped()
    var open: Int?
    override func build() {
        window.title = "Desk Mail"
        add(list.scroll, 0, 50, 370, 570)
        add(body, 380, 50, 520, 570)
        for (index, item) in [("archivebox", "Archive"), ("flag", "Flag"), ("trash", "Delete"), ("arrowshape.turn.up.left", "Reply")].enumerated() {
            let made = NSButton(image: NSImage(systemSymbolName: item.0, accessibilityDescription: item.1)!, target: nil, action: nil)
            on(made) { [unowned self] _ in act(item.1) }
            add(made, 380 + CGFloat(index) * 44, 10, 36, 28)
        }
        label("Move to", 580, 14, 60)
        popup(["Inbox", "Read later", "Receipts"], 645, 10) { [unowned self] folder in
            if let open { State.set("moved", [messages[open][1], folder]) }
        }
        label("7 messages, 3 unread", 10, 14, 200)
        list.picked = { [unowned self] in show($0) }
    }
    func show(_ index: Int) {
        open = index
        body.subviews.forEach { $0.removeFromSuperview() }
        label(messages[index][1], 10, 10, 400, in: body).font = .boldSystemFont(ofSize: 15)
        label("From " + messages[index][0], 10, 36, 400, in: body)
        label(messages[index][2], 10, 70, 480, in: body)
        State.set("open", messages[index][1])
    }
    func act(_ what: String) {
        guard let open else { return }
        if what == "Reply" {
            let scroll = NSScrollView()
            let text = NSTextView(frame: NSRect(x: 0, y: 0, width: 460, height: 140))
            scroll.documentView = text
            add(scroll, 10, 120, 480, 150, in: body)
            button("Send", 390, 285, 100, in: body) { [unowned self] in State.set("sent", [messages[open][0], text.string]) }
            return
        }
        let subject = messages[open][1]
        State.set(what, (State.values[what] as? [String] ?? []) + [subject])
        if what != "Flag" {
            messages.remove(at: open)
            list.rows.remove(at: open)
            self.open = nil
            body.subviews.forEach { $0.removeFromSuperview() }
            list.table.reloadData()
        }
    }
}

@MainActor final class FormScene: Scene {
    override func build() {
        window.title = "Workshop order"
        func field(_ name: String, _ y: CGFloat, _ start: String = "") -> NSTextField {
            label(name, 20, y + 2, 150)
            return add(NSTextField(string: start), 190, y, 240, 24)
        }
        let name = field("Full name", 20), email = field("Email", 56), count = field("Notebooks", 92, "1")
        label("Team", 20, 130, 150)
        let team = popup(["Choose…", "Design", "Engineering", "Sales"], 190, 128) { _ in }
        label("Guests", 20, 168, 150)
        let guests = label("2", 190, 168, 30)
        let stepper = add(NSStepper(), 225, 164, 20, 28)
        stepper.integerValue = 2
        stepper.maxValue = 8
        on(stepper) { _ in guests.stringValue = "\(stepper.integerValue)"; State.set("guests", stepper.integerValue) }
        let price = label("Delivery: free", 420, 206, 200)
        label("Shipping", 20, 206, 150)
        for (index, item) in [("Standard", "free"), ("Express", "€12.50"), ("Pickup", "€2")].enumerated() {
            let made = NSButton(radioButtonWithTitle: item.0, target: nil, action: nil)
            made.state = index == 0 ? .on : .off
            on(made) { _ in price.stringValue = "Delivery: " + item.1; State.set("shipping", item.0) }
            add(made, 190, 204 + CGFloat(index) * 26, 110, 22)
        }
        let terms = add(NSButton(checkboxWithTitle: "", target: nil, action: nil), 190, 292, 24, 22)
        label("I accept the workshop's terms", 216, 294, 260)
        let problem = label("", 190, 366, 500)
        button("Place order", 190, 330, 130) {
            let number = Int(count.stringValue) ?? 0
            if name.stringValue.isEmpty { problem.stringValue = "Enter your full name." }
            else if !email.stringValue.contains("@") { problem.stringValue = "Enter an email address." }
            else if team.indexOfSelectedItem == 0 { problem.stringValue = "Choose a team." }
            else if number < 1 || number > 12 { problem.stringValue = "You can order 12 notebooks at most." }
            else if terms.state != .on { problem.stringValue = "Accept the terms to go on." }
            else {
                problem.stringValue = "Thank you! Your order number is K-318."
                State.set("order", ["name": name.stringValue, "email": email.stringValue, "team": team.titleOfSelectedItem ?? "", "count": number])
            }
        }
    }
}

@MainActor final class WebScene: Scene, WKScriptMessageHandler {
    static let page = """
    <!doctype html><meta charset=utf-8><title>To-do</title><style>body{font:15px system-ui;padding:20px}li{margin:8px 0}.x{cursor:pointer}</style>
    <h1>To-do</h1><p>3 things left for today.</p><ul id=l></ul><input id=n placeholder="Add a thing"><button id=a>Add</button>
    <h2>Notes</h2><p>The plumber's number is 555 0142.</p>
    <script>
    let items=["Water the plants","Call plumber","Old receipt","Pack for Oslo"].map(t=>({t,d:false}))
    function save(){webkit.messageHandlers.state.postMessage(JSON.stringify(items))}
    function draw(){l.innerHTML="";items.forEach((i,k)=>{let r=document.createElement("li");r.innerHTML='<input type=checkbox '+(i.d?"checked":"")+'> <span></span> <button class=x>Delete</button>'
    r.children[1].textContent=i.t;r.children[0].onchange=e=>{i.d=e.target.checked;save();draw()};r.children[2].onclick=()=>{items.splice(k,1);save();draw()};l.append(r)})}
    a.onclick=()=>{if(n.value.trim()){items.push({t:n.value.trim(),d:false});n.value="";save();draw()}}
    draw();save()
    </script>
    """
    override func build() {
        window.title = "To-do"
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.add(self, name: "state")
        let web = add(WKWebView(frame: .zero, configuration: configuration), 0, 0, 900, 620)
        web.loadHTMLString(Self.page, baseURL: nil)
    }
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        if let data = (message.body as? String)?.data(using: .utf8), let items = try? JSONSerialization.jsonObject(with: data) { State.set("items", items) }
    }
}

/// A window that never holds still: its title counts, and new lines push the rest down.
@MainActor final class LiveScene: Scene {
    var count = 3
    override func build() {
        window.title = "(3) Team chat"
        let feed = add(Flipped(), 0, 60, 900, 450)
        label("Stand-up starts at 9:40 in room Birch", 20, 20, 400)
        button("Join call", 760, 16) { State.set("joined", true) }
        button("Mute", 640, 16) { State.set("muted", true) }
        var lines = ["Lena: the build is green", "Omar: lunch at 12?", "Lena: yes, the usual place"]
        let row = add(Flipped(), 0, 170, 900, 40, in: feed)
        let field = add(NSTextField(string: ""), 20, 4, 600, 24, in: row)
        field.placeholderString = "Message"
        // Sent with the button or Return, as in any chat: it shows there, and the field is empty again.
        func send() {
            guard !field.stringValue.isEmpty else { return }
            State.set("message", field.stringValue)
            lines.append("You: " + field.stringValue)
            field.stringValue = ""
            draw()
        }
        (field.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = false
        on(field) { _ in send() }
        button("Send", 640, 2, in: row) { send() }
        func draw() {
            feed.subviews.filter { $0 !== row }.forEach { $0.removeFromSuperview() }
            for (index, line) in lines.suffix(12).enumerated() { label(line, 20, CGFloat(index) * 26, 600, in: feed) }
            row.frame.origin.y = CGFloat(min(lines.count, 12)) * 26 + 20
        }
        draw()
        Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [unowned self] _ in
            MainActor.assumeIsolated {
                count += 1
                window.title = "(\(count)) Team chat"
                lines.append("Bot: check \(count) passed")
                draw()
            }
        }
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    // The editing keys, as any app has them in its menu.
    let menu = NSMenu(), edit = NSMenuItem(), items = NSMenu(title: "Edit")
    items.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    edit.submenu = items
    menu.addItem(NSMenuItem()); menu.addItem(edit)
    app.mainMenu = menu
    let made: Scene
    switch scene {
    case "settings": made = SettingsScene()
    case "mail": made = MailScene()
    case "form": made = FormScene()
    case "web": made = WebScene()
    case "live": made = LiveScene()
    default: print("no scene \(scene)"); exit(2)
    }
    let window = Window(contentRect: NSRect(x: -30_000, y: 2000, width: 900, height: 620), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    window.contentView = made.root
    made.window = window
    State.set("ready", true)
    made.build()
    window.orderFrontRegardless()
    // macOS puts a new window on a screen whatever it's told; moved after that, it stays.
    window.setFrameOrigin(NSPoint(x: -30_000, y: 2000))
    withExtendedLifetime((made, window)) { app.run() }
}
