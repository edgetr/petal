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
                RoundButton(symbol: "xmark") { cancel() }.accessibilityLabel("Cancel")
            }
            if !request.detail.isEmpty {
                Text(request.detail).font(.system(size: TextSize.callout)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if [.apiKey, .address].contains(form.kind) {
                labelled("Name") { TextField(form.kind == .address ? "Home" : "OpenAI", text: $answer.title).accessibilityLabel("Name") }
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 10) {
                    ForEach(row, id: \.self) { field in labelled(field.label(form.kind)) { entry(field) } }
                }
            }
            if form.kind == .apiKey {
                labelled("Website it’s for") { TextField("platform.openai.com", text: $answer.site).accessibilityLabel("Website it’s for") }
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
                if showing.contains(field) { TextField("", text: binding(field)).accessibilityLabel(field.label(form.kind)).onSubmit(submit) }
                else { SecureField("", text: binding(field)).accessibilityLabel(field.label(form.kind)).onSubmit(submit) }
                Button {
                    if showing.contains(field) { showing.remove(field) } else { showing.insert(field) }
                } label: {
                    Image(systemName: showing.contains(field) ? "eye.slash" : "eye").frame(width: 22, height: 22)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel((showing.contains(field) ? "Hide " : "Show ") + field.label(form.kind).lowercased())
                .help(showing.contains(field) ? "Hide" : "Show")
            }
        } else {
            TextField(field == .relationship ? "girlfriend, mom, me…" : "", text: binding(field)).accessibilityLabel(field.label(form.kind)).onSubmit(submit)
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
    private enum Target: Hashable { case search, newItem, row(String) }
    @FocusState private var focus: Target?
    @AccessibilityFocusState private var reading: Target?
    @State private var origin: Target?
    @State private var editing: VaultItem?
    @State private var isNew = false
    @State private var sortingAs: VaultKind?
    @State private var imported: VaultModel.Imported?
    @State private var exported: String?
    @State private var dropping = false
    @State private var transferring = false
    @State private var transferProblem: String?

    var body: some View {
        let _ = BodyCount.hit("VaultSettings")
        VStack(alignment: .leading, spacing: SettingsLook.between) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search", text: $search).textFieldStyle(.plain)
                            .accessibilityLabel("Search vault")
                            .focused($focus, equals: .search).accessibilityFocused($reading, equals: .search)
                            .onSubmit {
                                guard model.loaded, !model.unreadable, !search.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                                let matches = filtered
                                if matches.count == 1 { edit(matches[0], from: .search) }
                            }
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
                    .focused($focus, equals: .newItem).accessibilityFocused($reading, equals: .newItem)
                }
                tabs
            }
            if tab == nil, model.loaded, !model.unreadable, !unsorted.isEmpty { sortGroup }
            SettingsGroup(footer: "Petal AI never sees a password, card number, security code or key.") {
                let shown = filtered
                if !model.loaded && !snapshotting {
                    ProgressView().controlSize(.small).accessibilityLabel("Loading vault")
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
                // Every row, not lazily: a lazy list on this page sets AppKit's constraint updates looping as the
                // page comes in (the window stops updating, or AppKit throws).
                ForEach(shown) { item in
                    rowButton(item)
                }
            }
            AgentsCard()
            transfer
        }
        .onAppear { if !snapshotting { model.load(); AgentGrants.shared.load() } }
        .modifier(DropExport(on: !snapshotting, dropping: $dropping, busy: $transferring) { url in
            transferring = false
            guard let url else {
                transferProblem = "Petal couldn’t open the dropped file. Choose it with Import instead."
                return
            }
            importFile(url)
        })
        // The item being edited, over the page wherever the person clicked: the page stays put, and another row can't
        // be clicked until this one is saved or cancelled, so nothing typed is dropped.
        .sheet(item: $editing, onDismiss: returnFocus) { item in
            VaultEditor(item: item, isNew: isNew, sortingAs: sortingAs) { editing = nil }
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
                    rowButton(item)
                    SortMenu { kind in edit(item, as: kind) }
                }
            }
        }
    }

    /// The kinds the vault holds; none while there's only one.
    @ViewBuilder private var tabs: some View {
        let held = Set(model.items.map(\.kind))
        let kinds = VaultKind.made.filter { held.contains($0) || $0 == tab }
        if model.loaded, !model.unreadable, kinds.count > 1 {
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
        guard model.loaded, !model.unreadable else { return [] }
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

    private func rowButton(_ item: VaultItem) -> some View {
        Button { edit(item) } label: { VaultRow(item: item) }
            .buttonStyle(.plain)
            .focusable()
            .focused($focus, equals: .row(item.id))
            .accessibilityFocused($reading, equals: .row(item.id))
            .onKeyPress(keys: [.return, .space], phases: .down) { key in
                guard key.modifiers.isEmpty else { return .ignored }
                edit(item)
                return .handled
            }
    }

    private func edit(_ item: VaultItem, as kind: VaultKind? = nil, from source: Target? = nil) {
        guard editing == nil, model.loaded, !model.unreadable,
              (item.kind == .unsorted ? tab == nil && unsorted.contains(item) : filtered.contains(item)) else { return }
        origin = source ?? .row(item.id)
        isNew = false
        sortingAs = kind
        editing = item
    }

    /// Wait for the sheet to leave. A deletion, edit or import can remove the original row from this filter.
    private func returnFocus() {
        guard var target = origin else { return }
        origin = nil
        if case let .row(id) = target, !filtered.contains(where: { $0.id == id }),
           !(tab == nil && model.loaded && !model.unreadable && unsorted.contains(where: { $0.id == id })) {
            target = .search
        }
        focus = target
        reading = target
    }

    private func start(_ kind: VaultKind) {
        origin = .newItem
        sortingAs = nil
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
            if let transferProblem { transferMessage(transferProblem) }
            SettingRow(title: "Export", help: "The file holds your secrets as plain text.") {
                Menu("Choose…") {
                    Button("Everything, as a Petal file") { export(.petal) }
                    Button("Logins, for Apple Passwords or Chrome") { export(.csv) }
                }
                .menuStyle(.button).buttonStyle(.glass).fixedSize()
            }
            if let exported { transferMessage(exported) }
            if transferring { ProgressView().controlSize(.small).accessibilityLabel("Working with vault file") }
        }
        .disabled(transferring)
    }

    private func transferMessage(_ message: String) -> some View {
        Text(message).font(.system(size: TextSize.callout)).fixedSize(horizontal: false, vertical: true)
            .onChange(of: message, initial: true) { _, value in
                if !Headless.on { AccessibilityNotification.Announcement(value).post() }
            }
    }

    @ViewBuilder private func importedRow(_ result: VaultModel.Imported) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let failed = result.failed {
                transferMessage(failed)
            } else {
                Text(Self.summary(result)).font(.system(size: TextSize.callout)).fixedSize(horizontal: false, vertical: true)
                if !result.conflicts.isEmpty {
                    HStack(spacing: 8) {
                        Text(result.usedImported ? Self.usedText(result.usedSkipped, of: result.conflicts.count) : Self.conflictText(result.conflicts, places: result.places))
                            .font(.system(size: TextSize.callout)).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if !result.usedImported {
                            Button("Use the imported ones") {
                                guard !transferring, imported == result else { return }
                                transferring = true
                                transferProblem = nil
                                model.useImported(result.conflicts, compared: result.compared) { failure, skipped in
                                    transferring = false
                                    if let failure { imported?.failed = failure }
                                    else { imported?.usedImported = true; imported?.usedSkipped = skipped }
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
                        guard !transferring, imported == result else { return }
                        transferring = true
                        transferProblem = nil
                        model.trash(result.file) { ok in
                            transferring = false
                            if ok { imported?.trashed = true }
                            else { transferProblem = "Petal couldn’t move the file to the Trash. Check its location in Finder." }
                        }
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
        guard !transferring else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .json, .zip, .plainText]
        panel.allowsMultipleSelection = false
        panel.message = "Choose the file your password app exported"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        importFile(url)
    }

    private func importFile(_ url: URL) {
        guard !transferring else { return }
        transferring = true
        transferProblem = nil
        imported = nil
        model.importFile(url) { imported = $0; transferring = false }
    }

    private func export(_ format: VaultModel.ExportFormat) {
        guard !transferring else { return }
        transferring = true
        exported = nil
        model.unlock("export your vault", fresh: true) { ok in
            guard ok else {
                transferring = false
                exported = "Nothing was exported. Confirm with Touch ID or your Mac password to export."
                return
            }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = format == .petal ? "Petal Vault.petalvault.json" : "Petal Logins.csv"
            panel.allowedContentTypes = [format == .petal ? .json : .commaSeparatedText]
            panel.message = "This file will hold your secrets as plain text."
            guard panel.runModal() == .OK, let url = panel.url else { transferring = false; return }
            model.export(format, to: url) { failed in
                transferring = false
                exported = failed ?? "Export saved. Move the file to the Trash once you’re done."
            }
        }
    }
}

/// An export dropped on the vault page is imported (not while snapshotting: the drop target draws as a placeholder).
struct DropExport: ViewModifier {
    let on: Bool
    @Binding var dropping: Bool
    @Binding var busy: Bool
    let dropped: (URL?) -> Void

    func body(content: Content) -> some View {
        if on {
            content.onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
                guard !busy, let provider = providers.first else { return false }
                busy = true
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    DispatchQueue.main.async { MainActor.assumeIsolated { dropped(url) } }
                }
                return true
            }
        } else {
            content
        }
    }
}

struct VaultRow: View {
    let item: VaultItem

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
    @State private var deleting = false
    /// The version of the item this editor opened on (`Vault.openedRevision`): Save writes only over that one.
    @State private var opened: Int?
    /// The item changed in the vault since this editor opened (an import, Petal AI): nothing was saved, and Reload
    /// shows it as it is now. What was typed stays until then.
    @State private var stale = false
    /// Delete was pressed: it asks first.
    @State private var confirmingDelete = false

    init(item: VaultItem, isNew: Bool, sortingAs: VaultKind? = nil, close: @escaping () -> Void) {
        _item = State(initialValue: sortingAs.map { Vault.sort(item, as: $0) } ?? item)
        _sites = State(initialValue: item.sites.joined(separator: ", "))
        _opened = State(initialValue: isNew ? nil : Vault.openedRevision(item))
        self.isNew = isNew
        self.close = close
    }

    var body: some View {
        SettingsGroup(title: isNew ? "New \(item.kind.name.lowercased())" : item.kind.name) {
            VStack(alignment: .leading, spacing: 10) {
                row(titleLabel) { TextField(titlePrompt, text: $item.title).accessibilityLabel(titleLabel) }
                if item.kind == .unsorted {
                    row("What is it?") {
                        SortMenu(label: "Choose…") { kind in item = Vault.sort(item, as: kind) }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                if item.kind == .login || item.kind == .apiKey {
                    row(item.kind == .login ? "Websites" : "Website it’s for") {
                        TextField(item.kind == .login ? "github.com, gist.github.com" : "platform.openai.com", text: $sites)
                            .accessibilityLabel(item.kind == .login ? "Websites" : "Website it’s for")
                    }
                }
                if item.kind == .login { apps }
                if item.kind == .address { contactPicker }
                ForEach(item.kind.fields, id: \.self) { field in
                    if field == .relationship {
                        row(field.label(item.kind)) {
                            HStack {
                                TextField("girlfriend, mom, friend…", text: binding(field)).accessibilityLabel(field.label(item.kind)).disabled(item.isMe)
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
                        Text(problem).font(.system(size: TextSize.callout))
                            .fixedSize(horizontal: false, vertical: true)
                            .onChange(of: problem, initial: true) { _, value in
                                if !Headless.on { AccessibilityNotification.Announcement(value).post() }
                            }
                        if stale { Button("Reload") { reload() }.buttonStyle(.glass) }
                    }
                }
                HStack(spacing: 8) {
                    if !isNew {
                        Button(deleting ? "Deleting…" : "Delete", role: .destructive) { confirmingDelete = true }.buttonStyle(.glass).disabled(stale)
                            .confirmationDialog("Delete “\(model.items.first { $0.id == item.id }?.title ?? item.title)”?", isPresented: $confirmingDelete) {
                                Button("Delete", role: .destructive) { remove() }
                                Button("Cancel", role: .cancel) {}
                            } message: {
                                Text("It can’t be brought back.")
                            }
                    }
                    Spacer()
                    Button("Cancel") { close() }.buttonStyle(.glass).keyboardShortcut(.cancelAction)
                    Button(saving ? "Saving…" : "Save") { save() }.buttonStyle(.glassProminent).tint(Color(nsColor: app.accent))
                        .disabled(stale)
                }
            }
        }
        .disabled(saving || deleting)
        .interactiveDismissDisabled(saving || deleting)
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
                            .accessibilityLabel("Remove \(Apps.cachedName(id) ?? id)")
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
            Picker("Contact", selection: Binding(get: { item[.contact] }, set: { item[.contact] = $0 })) {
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
                        .accessibilityLabel(field.label(item.kind))
                } else if field == .notes && !item[field].isEmpty {
                    Text("Hidden").font(.system(size: TextSize.callout)).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    SecureField("", text: binding(field)).accessibilityLabel(field.label(item.kind))
                }
                Button { reveal(field) } label: {
                    Image(systemName: showing.contains(field) ? "eye.slash" : "eye").frame(width: 22, height: 22)
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .accessibilityLabel((showing.contains(field) ? "Hide " : "Show ") + field.label(item.kind).lowercased())
                .help(showing.contains(field) ? "Hide" : "Show")
            }
        } else {
            TextField("", text: binding(field)).accessibilityLabel(field.label(item.kind))
        }
    }

    /// Showing what's saved asks for Touch ID or the Mac's password first (not for what's just been typed).
    private func reveal(_ field: VaultField) {
        if showing.contains(field) { showing.remove(field); return }
        // Saved as another kind (an unsorted secret being sorted): its secret moved fields, and still asks.
        let current = model.items.first { $0.id == item.id }
        let saved = !isNew && (Vault.editConflict(opened: opened, stored: current)
            || current?.kind != item.kind || current?[field].isEmpty != true)
        guard saved else { showing.insert(field); return }
        let revision = opened
        model.unlock("show your \(field.words)") { ok in
            if ok, revision == opened, !stale { showing.insert(field) }
        }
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

    private func changed(_ now: VaultItem?) {
        reloaded = now
        stale = true
        problem = now == nil ? "This item was deleted since you opened it." : "This item changed since you opened it. Reload to discard your edits."
    }

    private func remove() {
        guard let opened, !stale, !saving, !deleting else { return }
        deleting = true
        problem = nil
        model.remove(item.id, ifStill: opened) { outcome in
            deleting = false
            switch outcome {
            case .committed: close()
            case .failed: problem = "Petal couldn’t delete this item. Check that your Mac is unlocked and try again."
            case .changed(let now): changed(now)
            }
        }
    }

    private func save() {
        guard !stale, !saving, !deleting else { return }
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
            case .committed: break
            case .failed:
                // The Keychain refused it: nothing typed is lost, and Save tries again.
                problem = "Petal couldn't save this to your Keychain. Your changes are still here: try Save again."
                return
            case .changed(let now):
                // Saved meanwhile (an import): saving would write this editor's older copy over it. What was typed
                // stays on screen until Reload.
                changed(now)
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
