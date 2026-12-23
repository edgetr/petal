import AppKit

/// The dock's words. What macOS's Dock says too ("Keep in Dock", "Show All Windows") is said in macOS's own words, read
/// from its Dock in the Mac's language; the rest is Petal's, from its own strings.
@MainActor
enum DockWords {
    /// macOS's Dock's strings, in the first of the person's languages it has.
    private static let dock: Bundle? = {
        guard let app = Bundle(path: "/System/Library/CoreServices/Dock.app") else { return nil }
        let languages = UserDefaults.standard.stringArray(forKey: "AppleLanguages") ?? ["en"]
        // (Asked for by name: a bundle that isn't the app's own is otherwise read in the app's language.)
        guard let language = Bundle.preferredLocalizations(from: app.localizations, forPreferences: Headless.on ? ["en"] : languages).first,
              let path = app.path(forResource: language, ofType: "lproj") else { return nil }
        return Bundle(path: path)
    }()

    /// One of macOS's Dock's own words; `plain`, in English, if a later macOS doesn't have it.
    private static func mac(_ key: String, _ plain: String, _ table: String = "DockMenus") -> String {
        guard let found = dock?.localizedString(forKey: key, value: "\u{0}", table: table), found != "\u{0}", !found.isEmpty else { return plain }
        return found
    }

    /// One of Petal's own, in the Mac's language where Petal has it.
    static func own(_ text: String) -> String { NSLocalizedString(text, comment: "") }
    static func own(_ format: String, _ values: any CVarArg...) -> String { String(format: own(format), arguments: values) }

    // MARK: Menus

    static var open: String { mac("OPEN", "Open") }
    static var quit: String { mac("QUIT", "Quit") }
    static var forceQuit: String { mac("FORCE_QUIT", "Force Quit") }
    static var notResponding: String { mac("APPLICATION_NOT_RESPONDING", "Application Not Responding") }
    static var hide: String { mac("HIDE", "Hide") }
    static var hideOthers: String { mac("HIDE_OTHERS", "Hide Others") }
    static var show: String { mac("SHOW", "Show") }
    static var showAllWindows: String { mac("SHOW_ALL_WINDOWS", "Show All Windows") }
    static var showInFinder: String { mac("SHOW_IN_FINDER", "Show in Finder") }
    static var openInFinder: String { mac("OPEN_IN_FINDER", "Open in Finder") }
    static var options: String { mac("OPTIONS", "Options") }
    static var keep: String { mac("KEEP_IN_DOCK", "Keep in Dock") }
    static var removeFromDock: String { mac("REMOVE_FROM_DOCK", "Remove from Dock") }
    static var emptyTrash: String { mac("EMPTY_TRASH", "Empty Trash") }
    static var eject: String { mac("EJECT", "Eject") }
    static func open(_ name: String) -> String { mac("OPEN_FILENAME", "Open “%@”").replacingOccurrences(of: "%@", with: name) }

    static var sortBy: String { mac("SORT_BY", "Sort by") }
    /// By FolderView.sort: 1 name, 2 date added, 3 date modified, 4 date created, 5 kind.
    static var sorts: [(Int, String)] {
        [(1, mac("NAME", "Name")), (2, mac("DATE_ADDED", "Date Added")), (3, mac("DATE_MODIFIED", "Date Modified")),
         (4, mac("DATE_CREATED", "Date Created")), (5, mac("KIND", "Kind"))]
    }
    static var displayAs: String { mac("DISPLAY_AS", "Display as") }
    static var displays: [(Int, String)] { [(1, mac("DISPLAY_AS_FOLDER", "Folder")), (0, mac("DISPLAY_AS_STACK", "Stack"))] }
    static var showAs: String { mac("SHOW_AS", "View content as") }
    static var views: [(Int, String)] { [(1, mac("FAN", "Fan")), (2, mac("GRID", "Grid")), (3, mac("LIST", "List")), (0, mac("AUTOMATIC", "Automatic"))] }

    // MARK: The dock's own menu

    static func hiding(_ on: Bool) -> String { on ? mac("TURN_HIDING_OFF", "Turn Hiding Off") : mac("TURN_HIDING_ON", "Turn Hiding On") }
    static func magnification(_ on: Bool) -> String { on ? mac("TURN_MAG_OFF", "Turn Magnification Off") : mac("TURN_MAG_ON", "Turn Magnification On") }
    static var position: String { mac("POSITION_ON_SCREEN", "Position on Screen") }
    static var positions: [(String, String)] { [("left", mac("LEFT", "Left")), ("bottom", mac("BOTTOM", "Bottom")), ("right", mac("RIGHT", "Right"))] }
    static var minimizeUsing: String { mac("MINIMIZE_USING", "Minimize Using") }
    static var effects: [(String, String)] { [("genie", mac("GENIE_EFFECT", "Genie Effect")), ("scale", mac("SCALE_EFFECT", "Scale Effect"))] }
    static var settings: String { mac("DOCK_SETTINGS", "Dock Settings…") }

    // MARK: Dragging

    /// Over an icon taken off the dock, and after.
    static var remove: String { mac("Remove", "Remove", "Localizable") }
    static func removed(_ name: String) -> String { own("%@ is off the dock", name) }
    static var putBack: String { own("Put Back") }

    // MARK: Folders

    static var noItems: String { mac("NO_ITEMS", "No items", "Localizable") }
    static func more(_ count: Int) -> String { mac("%@ MORE_IN_FINDER", "%@ More in Finder", "Localizable").replacingOccurrences(of: "%@", with: "\(count)") }

    // MARK: What each thing is called

    static var trash: String { mac("TrashName", "Trash", "Localizable") }
    static var finder: String { mac("FinderName", "Finder", "Localizable") }

    /// Over the icon, and to VoiceOver.
    static func name(_ slot: DockSlot) -> String {
        switch slot.kind {
        case .app(let item): item.id == DockUpgrade.finder ? finder : Apps.name(item.id)
        case .folder(let path), .file(let path): PetalApp.shared.paper.notebook(forStack: path)?.name ?? Stacks.name(path)
        case .window(let window): window.title.isEmpty ? Apps.name(NSRunningApplication(processIdentifier: window.pid).flatMap(AppKey.of) ?? "") : window.title
        case .handoff(let title, let path):
            path.map { mac("CONTINUE_WITH %@", "Continue with %@", "Localizable").replacingOccurrences(of: "%@", with: Apps.title(of: URL(fileURLWithPath: $0))) } ?? title
        case .trash: trash
        case .divider: ""
        }
    }

    /// How it is, for VoiceOver: open, its badge, how far an update is.
    static func state(_ slot: DockSlot, _ app: PetalApp) -> String {
        var said: [String] = []
        if let item = slot.item {
            if item.missing { said.append(own("Not on this Mac")) }
            if app.launching[item.id] != nil { said.append(own("Opening")) } else if item.running, item.id != DockUpgrade.finder { said.append(own("Open")) }
            if let badge = app.signals.badges[item.id], app.config.bool("badges") { said.append(own("Badge %@", badge)) }
            if app.signals.asking.contains(item.id) { said.append(own("Wants your attention")) }
            if let done = app.signals.installing[item.id] { said.append("\(Int((done * 100).rounded()))%") }
            if app.signals.limited.contains(item.id) { said.append(mac("SCREEN_TIME_BLOCKED", "Blocked", "Localizable")) }
        }
        switch slot.kind {
        case .folder: said.append(own("Folder"))
        case .window: said.append(own("Minimized window"))
        case .trash: said.append(app.signals.trashEmpty ? own("Empty") : own("Has items"))
        default: break
        }
        return said.joined(separator: ", ")
    }
}
