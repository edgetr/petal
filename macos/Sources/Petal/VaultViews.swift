import AppKit
import LocalAuthentication
import SwiftUI
import UniformTypeIdentifiers

// MARK: - The card that asks for something

/// What Petal's card asks the person to type for the vault (Assist.Request.form): a login (with "Save to your vault"
/// when Submit also fills the page), contact info, an address, payment info or an API key. What they type goes to
/// Petal only; the AI hears "saved", "filled" or "the person closed it".
struct VaultForm: Equatable {
    var kind: VaultKind
    /// The site (or app) Petal read the fields are on, never one the AI named.
    var place = ""
    /// Submit fills the page's fields too.
    var fills = false
    var title = ""
    var username = ""
    /// An API key's service, Petal's reading of the page to start with.
    var site = ""

    var heading: String {
        switch kind {
        case .login: "Add a login to your vault"
        case .contact: "Add contact info"
        case .address: "Add an address"
        case .card: "Add payment info"
        case .apiKey: "Add an API key"
        case .unsorted: "Add a secret"
        }
    }

    var footnote: String {
        switch kind {
        case .login: place.isEmpty ? "Petal AI never sees it." : "Petal AI never sees it. Only filled on \(place)."
        case .card: "Petal AI never sees the card number or security code. Petal asks you before it pays."
        case .apiKey, .unsorted: "Petal AI never sees it."
        case .contact, .address: "Petal AI sees this, so it can fill it in for you."
        }
    }

    static func placeName(_ place: Vault.Place) -> String { place.where_ }

    struct Answer: Equatable {
        var values: [VaultField: String] = [:]
        var save = true
        var title = ""
        var site = ""
    }

    /// Enough to keep: a login's password, a card's number, an API key, an address's first line, a contact's name,
    /// email or phone.
    func complete(_ answer: Answer) -> Bool {
        func has(_ field: VaultField) -> Bool { !(answer.values[field] ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
        switch kind {
        case .login: return has(.password)
        case .card: return has(.number)
        case .apiKey: return has(.value) && !answer.title.trimmingCharacters(in: .whitespaces).isEmpty
        case .address: return has(.street)
        case .contact: return has(.name) || has(.email) || has(.phone)
        case .unsorted: return false
        }
    }
}

/// The card's form, in Petal's glass: a heading with ×, labelled fields (a password with an eye), "Save to your
/// vault" on by default when Submit also fills the page, the footnote, and Submit.
struct VaultFormView: View {
    @Environment(PetalApp.self) private var app
    let request: Assist.Request
    let form: VaultForm
    /// On a note: the room its fields get on this screen (they scroll past it); Submit always stays below them.
    var room: CGFloat? = nil
    @State private var answer = VaultForm.Answer()
    @State private var showing: Set<VaultField> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let room { BoundedScroll(maxHeight: room) { fields } } else { fields }
            actions.background(GeometryReader { Color.clear.preference(key: FormActionsHeight.self, value: $0.size.height) })
        }
        .onAppear {
            answer = VaultForm.Answer()
            showing = []
            answer.title = form.title
            answer.site = form.site
            if !form.username.isEmpty { answer.values[.username] = form.username }
        }
        .onDisappear {
            answer = VaultForm.Answer()
            showing = []
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(request.title).font(.system(size: TextSize.body, weight: .semibold))
                Spacer(minLength: 8)
                RoundButton(symbol: "xmark") { cancel() }
            }
            if !request.detail.isEmpty {
                Text(request.detail).font(.system(size: TextSize.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if [.apiKey, .address].contains(form.kind) {
                labelled("Name") { TextField(form.kind == .address ? "Home" : "OpenAI", text: $answer.title) }
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 10) {
                    ForEach(row, id: \.self) { field in labelled(field.label(form.kind)) { entry(field) } }
                }
            }
            if form.kind == .apiKey {
                labelled("Website it’s for") { TextField("platform.openai.com", text: $answer.site) }
            }
            if form.fills && form.kind == .login {
                Toggle("Save to your vault", isOn: $answer.save).toggleStyle(.checkbox).font(.system(size: TextSize.body))
            }
        }
    }

    /// Cancel and Submit (or Save): never inside the scroll.
    private var actions: some View {
            HStack(alignment: .center, spacing: 8) {
                Text(form.footnote).font(.system(size: TextSize.small)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button("Cancel") { cancel() }.buttonStyle(.glass)
                Button(form.fills ? "Fill it in" : "Save") { submit() }
                    .buttonStyle(.glassProminent).tint(Color(nsColor: app.accent))
                    .disabled(!form.complete(answer))
            }
    }

    /// The fields, two to a line where they're short (city and postal code, region and country, expiry and code).
    private var rows: [[VaultField]] {
        switch form.kind {
        case .address: [[.name], [.street], [.street2], [.city, .postalCode], [.region, .country], [.phone]]
        case .card: [[.name], [.number], [.expiry, .securityCode]]
        case .contact: [[.name, .relationship], [.email], [.phone]]
        default: form.kind.fields.map { [$0] }
        }
    }

    private func cancel() {
        answer = VaultForm.Answer()
        showing = []
        app.assist.choose(.no, for: request.id)
    }

    private func submit() {
        guard form.complete(answer) else { return }
        var typed = answer
        if !form.fills || form.kind != .login { typed.save = true }
        answer = VaultForm.Answer()
        showing = []
        app.assist.choose(.once, typed: typed, for: request.id)
    }

    private func labelled<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.system(size: TextSize.callout)).foregroundStyle(.secondary)
            content().textFieldStyle(.roundedBorder).controlSize(.large)
        }
    }

    private func binding(_ field: VaultField) -> Binding<String> {
        Binding(get: { answer.values[field] ?? "" }, set: { answer.values[field] = $0 })
    }

    @ViewBuilder private func entry(_ field: VaultField) -> some View {
        if field.isSecret {
            HStack(spacing: 6) {
                if showing.contains(field) { TextField("", text: binding(field)).onSubmit(submit) }
                else { SecureField("", text: binding(field)).onSubmit(submit) }
                Button {
                    if showing.contains(field) { showing.remove(field) } else { showing.insert(field) }
                } label: {
                    Image(systemName: showing.contains(field) ? "eye.slash" : "eye").frame(width: 22, height: 22)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help(showing.contains(field) ? "Hide" : "Show")
            }
        } else {
            TextField(field == .relationship ? "girlfriend, mom, me…" : "", text: binding(field)).onSubmit(submit)
        }
    }
}

// MARK: - Settings › Vault

/// Every item in the vault: tabs by kind, search, a new item of each kind, each editable; showing a
/// password, card number, security code or key asks for Touch ID or the Mac's password first. Secrets from before
/// kinds wait under All to be sorted (what each one is), and fill only after asking until then. Import (Apple
/// Passwords, Chrome, Proton Pass, Petal) by button or drop, and export (Petal's file, or logins as CSV) after Touch ID.
struct VaultSettings: View {
    @Environment(PetalApp.self) private var app
    @Environment(\.snapshotting) private var snapshotting
    private var model: VaultModel { VaultModel.shared }
    @State private var tab: VaultKind?
    @State private var search = ""
    @State private var editing: VaultItem?
    @State private var isNew = false
    @State private var imported: VaultModel.Imported?
    @State private var exported: String?
    @State private var dropping = false

    var body: some View {
        let _ = BodyCount.hit("VaultSettings")
        VStack(alignment: .leading, spacing: SettingsLook.between) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search", text: $search).textFieldStyle(.plain)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 6)
                    .glassEffect(.clear.interactive(), in: .capsule)
                    Menu {
                        ForEach(VaultKind.made) { kind in
                            Button { start(kind) } label: { Label(kind.name, systemImage: kind.symbol) }
                        }
                    } label: {
                        Label("New item", systemImage: "plus")
                    }
                    .menuStyle(.button).buttonStyle(.glass).fixedSize()
                }
                tabs
            }
            if tab == nil, model.loaded, !model.unreadable, !unsorted.isEmpty { sortGroup }
            SettingsGroup(footer: "Petal AI never sees a password, card number, security code or key.") {
                let shown = filtered
                if !model.loaded && !snapshotting {
                    ProgressView().controlSize(.small)
                } else if model.unreadable {
                    HStack {
                        Text("Your vault can't be read right now. The Keychain didn't answer, or the Mac is locked.")
                            .font(.system(size: TextSize.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("Try again") { model.load() }.buttonStyle(.glass)
                    }
                } else if shown.isEmpty {
                    Text(model.items.isEmpty ? "Your vault is empty." : "No items match.")
                        .font(.system(size: TextSize.callout)).foregroundStyle(.secondary)
                }
                VaultRows(items: shown) { item in isNew = false; editing = item }
            }
            AgentsCard()
            transfer
        }
        .onAppear { if !snapshotting { model.load(); AgentGrants.shared.load() } }
        .modifier(DropExport(on: !snapshotting, dropping: $dropping) { importFile($0) })
        // The item being edited, over the page wherever the person clicked: the page stays put, and another row can't
        // be clicked until this one is saved or cancelled, so nothing typed is dropped.
        .sheet(item: $editing) { item in
            VaultEditor(item: item, isNew: isNew) { editing = nil }
                .environment(app)
                .padding(20)
                .frame(width: 600)
        }
    }

    /// Secrets from before kinds, under All: what each one is decides where it fills by itself.
    private var unsorted: [VaultItem] {
        model.items.filter { $0.kind == .unsorted }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    private var sortGroup: some View {
        SettingsGroup(title: "Unsorted", footer: "Petal asks before filling these until you say what each one is.") {
            ForEach(unsorted) { item in
                HStack(spacing: 8) {
                    Button { isNew = false; editing = item } label: { VaultRow(item: item) }
                        .buttonStyle(.plain)
                    SortMenu { kind in isNew = false; editing = Vault.sort(item, as: kind) }
                }
            }
        }
    }

    /// The kinds the vault holds; none while there's only one.
    @ViewBuilder private var tabs: some View {
        let held = Set(model.items.map(\.kind))
        let kinds = VaultKind.made.filter { held.contains($0) || $0 == tab }
        if kinds.count > 1 {
            HStack(spacing: 6) {
                tabButton(nil, "All")
                ForEach(kinds) { kind in tabButton(kind, kind.plural) }
            }
        }
    }

    /// A kind: the one showing is clear glass of its own, the others only their words.
    private func tabButton(_ kind: VaultKind?, _ title: String) -> some View {
        Button { tab = kind } label: {
            Text(title).font(.system(size: TextSize.callout, weight: .medium))
                .padding(.horizontal, 9).padding(.vertical, 5)
                .contentShape(.capsule)
                .glassEffect(tab == kind ? .clear.interactive() : .identity, in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(tab == kind ? .isSelected : [])
    }

    private var filtered: [VaultItem] {
        let words = search.trimmingCharacters(in: .whitespaces).lowercased()
        return model.items.filter { item in
            // Unsorted ones have their own card above.
            guard item.kind != .unsorted, tab == nil || item.kind == tab else { return false }
            guard !words.isEmpty else { return true }
            let public_ = [item.title, Vault.subtitle(item)] + item.sites + item.kind.fields.filter { !$0.isSecret }.map { item[$0] }
            return public_.contains { $0.lowercased().contains(words) }
        }.sorted { a, b in a.kind != b.kind && tab == nil ? VaultKind.allCases.firstIndex(of: a.kind)! < VaultKind.allCases.firstIndex(of: b.kind)!
            : a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending }
    }

    private func start(_ kind: VaultKind) {
        isNew = true
        editing = VaultItem(kind: kind, title: "")
    }

    // MARK: Import and export

    private var transfer: some View {
        SettingsGroup(title: "Import and export") {
            SettingRow(title: "Import", tip: "A file from Apple Passwords, Chrome, Proton Pass or Petal. You can also drop it on this page.") {
                if dropping { Text("Drop to import").font(.system(size: TextSize.small)).foregroundStyle(.secondary) }
                Button("Choose…") { chooseImport() }.buttonStyle(.glass)
            }
            if let imported { importedRow(imported) }
            SettingRow(title: "Export", help: "The file holds your secrets as plain text.") {
                Menu("Choose…") {
                    Button("Everything, as a Petal file") { export(.petal) }
                    Button("Logins, for Apple Passwords or Chrome") { export(.csv) }
                }
                .menuStyle(.button).buttonStyle(.glass).fixedSize()
            }
            if let exported { Text(exported).font(.system(size: TextSize.callout)).fixedSize(horizontal: false, vertical: true) }
        }
    }

    @ViewBuilder private func importedRow(_ result: VaultModel.Imported) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let failed = result.failed {
                Text(failed).font(.system(size: TextSize.callout)).foregroundStyle(.secondary)
            } else {
                Text(Self.summary(result)).font(.system(size: TextSize.callout)).fixedSize(horizontal: false, vertical: true)
                if !result.conflicts.isEmpty {
                    HStack(spacing: 8) {
                        Text(result.usedImported ? Self.usedText(result.usedSkipped, of: result.conflicts.count) : Self.conflictText(result.conflicts, places: result.places))
                            .font(.system(size: TextSize.callout)).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if !result.usedImported {
                            Button("Use the imported ones") {
                                model.useImported(result.conflicts, compared: result.compared) { ok, skipped in
                                    if ok { imported?.usedImported = true; imported?.usedSkipped = skipped }
                                }
                            }
                            .buttonStyle(.glass).controlSize(.small)
                        }
                    }
                }
            }
            if result.trashed {
                Label("The export is in the Trash.", systemImage: "trash").font(.system(size: TextSize.callout)).foregroundStyle(.secondary)
            } else if result.failed == nil {
                HStack(spacing: 8) {
                    Text("The file still holds every password as plain text.").font(.system(size: TextSize.small)).foregroundStyle(.secondary)
                    Spacer()
                    Button("Move it to the Trash") {
                        model.trash(result.file) { ok in if ok { imported?.trashed = true } }
                    }
                    .buttonStyle(.glass).controlSize(.small)
                }
            }
        }
    }

    static func summary(_ result: VaultModel.Imported) -> String {
        var parts = ["Added \(result.added) item\(result.added == 1 ? "" : "s")."]
        if result.same > 0 { parts.append("\(result.same) \(result.same == 1 ? "was" : "were") already here.") }
        if !result.updated.isEmpty {
            let names = result.updated.prefix(5).joined(separator: ", ") + (result.updated.count > 5 ? ", …" : "")
            parts.append("\(result.updated.count) had something newer, which Petal kept: \(names).")
        }
        if result.widened > 0 { parts.append("Added sites to \(result.widened) login\(result.widened == 1 ? "" : "s").") }
        if result.older > 0 { parts.append("\(result.older) \(result.older == 1 ? "was" : "were") older in the file than here: Petal kept yours.") }
        if result.skipped > 0 { parts.append("\(result.skipped) had nothing to keep (notes and the like).") }
        if !result.unreadable.isEmpty {
            let names = result.unreadable.prefix(5).joined(separator: ", ") + (result.unreadable.count > 5 ? ", …" : "")
            parts.append("Petal couldn't read \(result.unreadable.count): \(names).")
        }
        return parts.joined(separator: " ")
    }

    /// "2 logins differ, kept yours: GitHub, Figma."
    /// After "Use the imported ones" (`of` of them): what changed, and what was left because it was changed or
    /// deleted since the import.
    static func usedText(_ skipped: Int, of count: Int) -> String {
        guard skipped > 0 else { return "Petal now uses the file's." }
        let left = skipped == 1 ? "1 was changed or deleted since the import, so it stays as it is"
            : "\(skipped) were changed or deleted since the import, so they stay as they are"
        return skipped >= count ? "Nothing was replaced: \(left)." : "Petal now uses the file's, except: \(left)."
    }

    static func conflictText(_ items: [VaultItem], places: [String: [String]] = [:]) -> String {
        let kinds = Set(items.map(\.kind))
        let noun = kinds == [.login] ? (items.count == 1 ? "login differs" : "logins differ")
            : items.count == 1 ? "item differs" : "items differ"
        let names = items.prefix(5).map { Vault.conflictName($0, adds: places[$0.id]) }.joined(separator: ", ") + (items.count > 5 ? ", …" : "")
        return "\(items.count) \(noun) from what's saved, so Petal kept yours: \(names)."
    }

    private func chooseImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .json, .zip, .plainText]
        panel.allowsMultipleSelection = false
        panel.message = "Choose the file your password app exported"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importFile(url)
    }

    private func importFile(_ url: URL) {
        imported = nil
        model.importFile(url) { imported = $0 }
    }

    private func export(_ format: VaultModel.ExportFormat) {
        exported = nil
        model.unlock("export your vault", fresh: true) { ok in
            guard ok else { return }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = format == .petal ? "Petal Vault.petalvault.json" : "Petal Logins.csv"
            panel.allowedContentTypes = [format == .petal ? .json : .commaSeparatedText]
            panel.message = "This file will hold your secrets as plain text."
            guard panel.runModal() == .OK, let url = panel.url else { return }
            model.export(format, to: url) { failed in
                exported = failed ?? "Saved to \(url.lastPathComponent). Move it to the Trash once you're done."
            }
        }
    }
}

/// An export dropped on the vault page is imported (not while snapshotting: the drop target draws as a placeholder).
struct DropExport: ViewModifier {
    let on: Bool
    @Binding var dropping: Bool
    let dropped: (URL) -> Void

    func body(content: Content) -> some View {
        if on {
            content.onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
                guard let provider = providers.first else { return false }
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    DispatchQueue.main.async { MainActor.assumeIsolated { dropped(url) } }
                }
                return true
            }
        } else {
            content
        }
    }
}

/// The vault's rows. A few are all made; of a longer list only those in sight and a few either side are, so a vault of
/// hundreds comes in and is searched about as quickly as a small one. Not a lazy stack: one on this page sets AppKit's
/// constraint updates looping as the page comes in (the window stops updating, or AppKit throws).
struct VaultRows: View {
    @Environment(\.snapshotting) private var snapshotting
    let items: [VaultItem]
    let open: (VaultItem) -> Void

    /// The longest list with every row made (more than the window shows as it opens).
    static let few = 40

    var body: some View {
        if items.count <= Self.few || snapshotting {
            ForEach(items) { item in VaultRowButton(item: item, open: open) }
        } else {
            VaultLongList(items: items, open: open)
                .padding(.vertical, -SettingsLook.around)   // one view to the group: its rows have their own room
        }
    }
}

private struct VaultRowButton: View, Equatable {
    let item: VaultItem
    let open: (VaultItem) -> Void

    nonisolated static func == (a: Self, b: Self) -> Bool { a.item == b.item }

    var body: some View {
        Button { open(item) } label: { VaultRow(item: item) }.buttonStyle(.plain)
    }
}

/// A long list's rows (`VaultRows`), each put where it goes. A row scrolled out of those made hands its view to the
/// one scrolling in, as a table reuses its cells: making a new one costs more than a frame.
private struct VaultLongList: View {
    let items: [VaultItem]
    let open: (VaultItem) -> Void
    @State private var sight = Sight()
    /// How tall a row turned out when it isn't what `VaultRow.height` says (a long title wraps), by its item.
    @State private var measured: [String: CGFloat] = [:]

    /// The rows made: `count` of them from `first`.
    struct Sight: Equatable {
        var first = 0, count = 24
    }

    struct Row: Identifiable {
        let item: VaultItem
        let index: Int
        let y: CGFloat, height: CGFloat
        /// Which of the views made shows it.
        let id: Int
    }

    /// A row as it was laid out.
    struct Laid: Equatable {
        var item: String
        var height: CGFloat
    }

    /// Rows made beyond what shows, above and below: there before they scroll in.
    static let ahead = 3

    /// Where each row starts, and after the last one where the list ends.
    private var tops: [CGFloat] {
        var tops: [CGFloat] = [0]
        tops.reserveCapacity(items.count + 1)
        for item in items { tops.append(tops[tops.count - 1] + (measured[item.id] ?? VaultRow.height(item))) }
        return tops
    }

    /// The rows to make for the part of the list a scroll view shows: the same number wherever it's scrolled to (so
    /// their views can be reused), in steps of eight as the window's height changes.
    static func sight(_ tops: [CGFloat], showing visible: CGRect?) -> Sight {
        guard let visible, visible.height > 0 else { return Sight(first: 0, count: tops.count - 1) }
        let count = (Int((visible.height / VaultRow.least).rounded(.up)) + 1 + 2 * ahead + 7) / 8 * 8
        let first = (tops.firstIndex { $0 > visible.minY } ?? tops.count) - 1 - ahead
        return Sight(first: max(0, min(first, tops.count - 1 - count)), count: count)
    }

    var body: some View {
        let tops = self.tops
        // (A search may have left fewer than were scrolled past.)
        let first = max(0, min(sight.first, items.count - sight.count))
        let rows = (first..<min(first + sight.count, items.count)).map { index in
            Row(item: items[index], index: index, y: tops[index], height: tops[index + 1] - tops[index], id: index % sight.count)
        }
        VaultSlots(height: tops[tops.count - 1]) {
            ForEach(rows) { row in
                VaultRowButton(item: row.item, open: open).equatable()
                    .modifier(SettingsGroupRow(line: row.index > 0))   // the group draws the first one's
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: Laid.self) { Laid(item: row.item.id, height: $0.size.height) } action: { laid in
                        if abs((measured[laid.item] ?? VaultRow.height(row.item)) - laid.height) > 0.5 { measured[laid.item] = laid.height }
                    }
                    .layoutValue(key: VaultSlots.Top.self, value: row.y)
            }
        }
        .onGeometryChange(for: Sight.self) { geometry in
            Self.sight(tops, showing: geometry.bounds(of: .scrollView(axis: .vertical)))
        } action: { sight = $0 }
    }
}

/// Puts each row at its own height down the list, which is as tall as all of them, made or not.
private struct VaultSlots: Layout {
    struct Top: LayoutValueKey {
        static let defaultValue: CGFloat = 0
    }
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? SettingsLook.column, height: height)
    }

    func explicitAlignment(of guide: HorizontalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? { nil }
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGFloat? { nil }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            subview.place(at: CGPoint(x: bounds.minX, y: bounds.minY + subview[Top.self]), anchor: .topLeading, proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}

struct VaultRow: View {
    let item: VaultItem

    /// How tall a row is in the page's group: a title alone, or one over a line about it. One whose title wraps is
    /// taller.
    static let least: CGFloat = 38
    static func height(_ item: VaultItem) -> CGFloat { Vault.subtitle(item).isEmpty ? least : 44 }

    var body: some View {
        let _ = BodyCount.hit("VaultRow")
        HStack(spacing: 10) {
            Image(systemName: item.kind.symbol).font(.system(size: TextSize.small, weight: .semibold))
                .foregroundStyle(Part.vault.onColor)
                .frame(width: 24, height: 24).background(Part.vault.color, in: .rect(cornerRadius: Radius.control))
                .help(item.kind.name)
                .accessibilityLabel(item.kind.name)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.title.isEmpty ? item.kind.name : item.title).font(.system(size: TextSize.body))
                let subtitle = Vault.subtitle(item)
                if !subtitle.isEmpty { Text(subtitle).font(.system(size: TextSize.small)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.right").font(.system(size: TextSize.caption, weight: .semibold)).foregroundStyle(.tertiary)
        }
        .contentShape(.rect)
        .padding(.vertical, 2)
    }
}

/// "What is it?": the kinds an unsorted secret can be sorted into.
struct SortMenu: View {
    var label = "What is it?"
    let picked: (VaultKind) -> Void

    var body: some View {
        Menu(label) {
            ForEach(VaultKind.sortable) { kind in
                Button { picked(kind) } label: { Label(sortName(kind), systemImage: kind.symbol) }
            }
        }
        .menuStyle(.button).buttonStyle(.glass).controlSize(.small).fixedSize()
    }

    private func sortName(_ kind: VaultKind) -> String {
        switch kind {
        case .login: "A login (a password for a website or app)"
        case .apiKey: "An API key (for a service)"
        case .card: "A card number"
        default: kind.name
        }
    }
}

/// One item, editable. Its secrets show as dots until Touch ID or the Mac's password (for an item already saved).
struct VaultEditor: View {
    @Environment(PetalApp.self) private var app
    private var model: VaultModel { VaultModel.shared }
    @State var item: VaultItem
    let isNew: Bool
    let close: () -> Void
    @State private var showing: Set<VaultField> = []
    @State private var sites = ""
    @State private var problem: String?
    /// A save on its way to the Keychain: the editor stays open, with what was typed, until it's there.
    @State private var saving = false
    /// The version of the item this editor opened on (`Vault.openedRevision`): Save writes only over that one.
    @State private var opened: Int?
    /// The item changed in the vault since this editor opened (an import, Petal AI): nothing was saved, and Reload
    /// shows it as it is now. What was typed stays until then.
    @State private var stale = false
    /// Delete was pressed: it asks first.
    @State private var confirmingDelete = false

    init(item: VaultItem, isNew: Bool, close: @escaping () -> Void) {
        _item = State(initialValue: item)
        _sites = State(initialValue: item.sites.joined(separator: ", "))
        _opened = State(initialValue: isNew ? nil : Vault.openedRevision(VaultModel.shared.items.first { $0.id == item.id } ?? item))
        self.isNew = isNew
        self.close = close
    }

    var body: some View {
        SettingsGroup(title: isNew ? "New \(item.kind.name.lowercased())" : item.kind.name) {
            VStack(alignment: .leading, spacing: 10) {
                row(titleLabel) { TextField(titlePrompt, text: $item.title) }
                if item.kind == .unsorted {
                    row("What is it?") {
                        SortMenu(label: "Choose…") { kind in item = Vault.sort(item, as: kind) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if item.kind == .login || item.kind == .apiKey {
                    row(item.kind == .login ? "Websites" : "Website it’s for") {
                        TextField(item.kind == .login ? "github.com, gist.github.com" : "platform.openai.com", text: $sites)
                    }
                }
                if item.kind == .login { apps }
                if item.kind == .address { contactPicker }
                ForEach(item.kind.fields, id: \.self) { field in
                    if field == .relationship {
                        row(field.label(item.kind)) {
                            HStack {
                                TextField("girlfriend, mom, friend…", text: binding(field)).disabled(item.isMe)
                                Toggle("This is me", isOn: Binding(get: { item.isMe }, set: { item[.relationship] = $0 ? "me" : "" }))
                                    .toggleStyle(.checkbox).fixedSize()
                            }
                        }
                    } else {
                        row(field.label(item.kind)) { entry(field) }
                    }
                }
                row("Notes") { entry(.notes) }
                if let problem {
                    HStack(spacing: 8) {
                        Text(problem).font(.system(size: TextSize.callout)).foregroundStyle(.secondary)
                        if stale { Button("Reload") { reload() }.buttonStyle(.glass) }
                    }
                }
                HStack(spacing: 8) {
                    if !isNew {
                        Button("Delete", role: .destructive) { confirmingDelete = true }.buttonStyle(.glass).disabled(saving)
                            .confirmationDialog("Delete “\(model.items.first { $0.id == item.id }?.title ?? item.title)”?", isPresented: $confirmingDelete) {
                                Button("Delete", role: .destructive) { model.remove(item.id); close() }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text("It can’t be brought back.")
                            }
                    }
                    Spacer()
                    Button("Cancel") { close() }.buttonStyle(.glass).disabled(saving)
                    Button(saving ? "Saving…" : "Save") { save() }.buttonStyle(.glassProminent).tint(Color(nsColor: app.accent))
                        .disabled(saving || stale)
                }
            }
        }
    }

    private var titleLabel: String {
        switch item.kind {
        case .contact: "Name in your vault"
        default: "Name"
        }
    }

    private var titlePrompt: String {
        switch item.kind {
        case .login: "GitHub"
        case .contact: "Deniz"
        case .address: "Home"
        case .card: "Visa"
        case .apiKey: "OpenAI"
        case .unsorted: "GitHub password"
        }
    }

    private var apps: some View {
        row("Apps") {
            HStack(spacing: 6) {
                ForEach(item.apps, id: \.self) { id in
                    HStack(spacing: 4) {
                        LinkedApp(id: id)
                        Button {
                            item.apps.removeAll { $0 == id }
                            item.appSigners[id] = nil
                        } label: { Image(systemName: "xmark").font(.system(size: TextSize.micro, weight: .bold)) }
                            .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .glassEffect(.clear, in: .capsule)
                }
                Menu("Add an app") {
                    ForEach(NSWorkspace.shared.personsDockApplications.filter { !item.apps.contains($0.bundleIdentifier ?? "") }
                        .compactMap { app in app.bundleIdentifier.map { ($0, app.localizedName ?? $0, app.processIdentifier) } }.sorted { $0.1 < $1.1 }, id: \.0) { id, name, pid in
                        Button(name) {
                            item.apps.append(id)
                            // Who signed the app running now: the login fills by itself only into a copy signed the same.
                            VaultReader.loadSigner(pid: pid, bundle: id) { team in
                                if let team, item.apps.contains(id) { item.appSigners[id] = team }
                            }
                        }
                    }
                    Divider()
                    // An app that isn't open: added without knowing who made it, so Petal asks before filling there.
                    Button("Other…") {
                        if let id = AppChooser.choose(), !item.apps.contains(id) { item.apps.append(id) }
                    }
                }
                .fixedSize()
            }
        }
    }

    private var contactPicker: some View {
        row("Contact") {
            Picker("", selection: Binding(get: { item[.contact] }, set: { item[.contact] = $0 })) {
                Text("None").tag("")
                ForEach(model.items.filter { $0.kind == .contact }) { contact in
                    Text(contact.isMe ? "\(contact.title) (me)" : contact.title).tag(contact.id)
                }
            }
            .labelsHidden()
        }
    }

    private func row<Content: View>(_ label: String, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).font(.system(size: TextSize.callout)).foregroundStyle(.secondary).frame(width: SettingsLook.label, alignment: .trailing)
            content().textFieldStyle(.roundedBorder)
        }
    }

    private func binding(_ field: VaultField) -> Binding<String> {
        Binding(get: { item[field] }, set: { item[field] = $0 })
    }

    @ViewBuilder private func entry(_ field: VaultField) -> some View {
        if field.isSecret {
            HStack(spacing: 6) {
                if showing.contains(field) {
                    TextField("", text: binding(field), axis: field == .notes ? .vertical : .horizontal).lineLimit(field == .notes ? 1...6 : 1...1)
                } else if field == .notes && !item[field].isEmpty {
                    Text("Hidden").font(.system(size: TextSize.callout)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    SecureField("", text: binding(field))
                }
                Button { reveal(field) } label: {
                    Image(systemName: showing.contains(field) ? "eye.slash" : "eye").frame(width: 22, height: 22)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help(showing.contains(field) ? "Hide" : "Show")
            }
        } else {
            TextField("", text: binding(field))
        }
    }

    /// Showing what's saved asks for Touch ID or the Mac's password first (not for what's just been typed).
    private func reveal(_ field: VaultField) {
        if showing.contains(field) { showing.remove(field); return }
        // Saved as another kind (an unsorted secret being sorted): its secret moved fields, and still asks.
        let saved = model.items.first { $0.id == item.id }.map { !$0[field].isEmpty || $0.kind != item.kind } ?? false
        guard saved else { showing.insert(field); return }
        model.unlock("show your \(field.words)") { ok in if ok { showing.insert(field) } }
    }

    /// The item as the vault has it now, from the save that found it changed.
    @State private var reloaded: VaultItem?

    /// Shows the item as it is now (what was typed is let go), and Save writes over that version. A deleted item closes.
    private func reload() {
        guard let now = reloaded else { return close() }
        item = now
        sites = now.sites.joined(separator: ", ")
        showing = []
        opened = Vault.openedRevision(now)
        reloaded = nil
        stale = false
        problem = nil
    }

    private func save() {
        var item = item
        item.title = item.title.trimmingCharacters(in: .whitespaces)
        let typed = sites.split(whereSeparator: { $0 == "," || $0 == " " }).compactMap { VaultSite.site(String($0)) }
        if !sites.trimmingCharacters(in: .whitespaces).isEmpty, typed.isEmpty { problem = "Those don't look like websites (like github.com)."; return }
        item.sites = typed
        if item.title.isEmpty {
            item.title = item.kind == .contact ? (item[.name].isEmpty ? "Contact info" : item[.name]) : item.kind == .address ? "Home"
                : item.kind == .card ? (Vault.brand(item[.number].filter(\.isNumber)) ?? "Card") : item.sites.first ?? item.kind.name
        }
        problem = nil
        saving = true
        model.save(item, ifStill: opened) { outcome in
            saving = false
            switch outcome {
            case .saved: break
            case .failed:
                // The Keychain refused it: nothing typed is lost, and Save tries again.
                problem = "Petal couldn't save this to your Keychain. Your changes are still here: try Save again."
                return
            case .changed(let now):
                // Saved meanwhile (an import): saving would write this editor's older copy over it. What was typed
                // stays on screen until Reload.
                reloaded = now
                stale = true
                problem = now == nil ? "This item was deleted since you opened it." : "This item changed since you opened it."
                return
            }
            // One contact is the person themselves (only once this one is saved as them).
            if item.isMe {
                for var other in model.items where other.isMe && other.id != item.id {
                    other[.relationship] = ""
                    model.save(other)
                }
            }
            close()
        }
    }
}

// MARK: - Touch ID

extension VaultModel {
    /// Touch ID or the Mac's password, kept for a minute; `fresh` always asks (an export).
    func unlock(_ reason: String, fresh: Bool = false, done: @escaping @MainActor (Bool) -> Void) {
        if !fresh, Date() < unlockedUntil { return done(true) }
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return done(false) }
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { ok, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if ok { self.unlockedUntil = Date().addingTimeInterval(60) }
                    done(ok)
                }
            }
        }
    }
}

/// An app tied to a login: its icon and name as Petal has them, read off the main thread the first time.
private struct LinkedApp: View {
    let id: String
    @State private var name: String?
    @State private var icon: NSImage?

    var body: some View {
        HStack(spacing: 4) {
            if let icon = icon ?? Apps.cachedIcon(id) {
                Image(nsImage: icon).resizable().frame(width: 16, height: 16)
            } else {
                Image(systemName: "app").frame(width: 16, height: 16)
            }
            Text(name ?? Apps.cachedName(id) ?? id).font(.system(size: TextSize.callout))
        }
        .task(id: id) {
            Apps.loadName(id) { name = $0 }
            Apps.loadIcon(id) { icon = $0 }
        }
    }
}
