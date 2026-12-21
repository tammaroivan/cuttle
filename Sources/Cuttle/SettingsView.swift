import AppKit
import CuttleCore
import SwiftUI
import UniformTypeIdentifiers

/// The Settings window: the standard Mac layout, with a tab per page in the toolbar.
@MainActor
final class SettingsWindow: NSObject {
    static let shared = SettingsWindow()
    private var window: NSWindow?
    private var tabs: NSTabViewController?

    func show(_ tab: SettingsTab = .general) {
        AppModel.shared.cachedBrowsers = nil
        AppModel.shared.objectWillChange.send()
        let window = self.window ?? makeWindow()
        self.window = window
        tabs?.selectedTabViewItemIndex = SettingsTab.allCases.firstIndex(of: tab) ?? 0
        if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
        if !window.isVisible { window.center() }
        window.makeKeyAndOrderFront(nil)
    }

    private func makeWindow() -> NSWindow {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        tabs.transitionOptions = [.crossfade, .allowUserInteraction]
        for tab in SettingsTab.allCases {
            let host = NSHostingController(rootView: tab.view
                .environmentObject(AppSettings.shared)
                .environmentObject(AppModel.shared))
            host.preferredContentSize = NSSize(width: SettingsTab.width, height: tab.height)
            host.title = tab.title   // the window title follows the selected tab
            let item = NSTabViewItem(viewController: host)
            item.label = tab.title
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: tab.title)
            tabs.addTabViewItem(item)
        }
        self.tabs = tabs

        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        return window
    }
}

enum SettingsTab: CaseIterable {
    case general, places, masking, terms, advanced

    static let width: CGFloat = 500

    var title: String {
        switch self {
        case .general: "General"
        case .places: "Apps & Sites"
        case .masking: "Masking"
        case .terms: "Terms"
        case .advanced: "Advanced"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .places: "square.grid.2x2"
        case .masking: "eye.slash"
        case .terms: "text.badge.checkmark"
        case .advanced: "gearshape.2"
        }
    }

    /// Each tab's window height; the window animates between them.
    var height: CGFloat {
        switch self {
        case .general: 420
        case .places: 560
        case .masking: 640
        case .terms: 520
        case .advanced: 420
        }
    }

    @MainActor @ViewBuilder var view: some View {
        Group {
            switch self {
            case .general: GeneralTab()
            case .places: PlacesTab()
            case .masking: MaskingTab()
            case .terms: TermsTab()
            case .advanced: AdvancedTab()
            }
        }
        .formStyle(.grouped)
        .modifier(TightTopMargin())
    }
}

/// Grouped forms leave a wide band above the first section; under a toolbar it reads as a gap.
private struct TightTopMargin: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 14, *) {
            content.contentMargins(.top, 4, for: .scrollContent)
        } else {
            content
        }
    }
}

// MARK: - General

private struct GeneralTab: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var model: AppModel
    @ObservedObject private var updates = UpdateChecker.shared

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 44, height: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Cuttle").font(.system(size: 14, weight: .semibold))
                        HStack(spacing: 4) {
                            Button("Version \(UpdateChecker.currentVersion)" + (UpdateChecker.nightlyDate.map { " (nightly \($0))" } ?? "")) { NSWorkspace.shared.open(UpdateChecker.releaseNotes) }
                                .buttonStyle(.plain)
                                .help("What's new in this version")
                            if settings.checkForUpdates {
                                Text("·")
                                Text(updates.available.map { "\($0.version) available" } ?? "Up to date")
                            }
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let update = updates.available { UpdateButton(update: update) }
                }
            }

            if !model.tapActive {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        Text("Cuttle needs Accessibility access to catch ⌘V.")
                        Spacer()
                        Button("Open") { model.openAccessibilitySettings() }
                    }
                }
            }

            Section {
                Toggle(isOn: $settings.unmaskOnCopy) {
                    Text("Unmask on copy")
                    Text("Copying a reply restores the real values")
                }
                Toggle(isOn: $settings.restoreClipboard) {
                    Text("Restore clipboard after paste")
                    Text("Your clipboard keeps the real text")
                }
                Picker("Forget masked values", selection: Binding(get: { settings.forgetPolicy }, set: { settings.forgetPolicy = $0 })) {
                    ForEach(ForgetPolicy.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.menu)
            }

            Section {
                Toggle("Launch at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.launchAtLogin = $0 }))
                Toggle(isOn: $settings.checkForUpdates) {
                    Text("Check for updates")
                    Text("Asks GitHub once a day. Nothing else is sent.")
                }
                // Switching it on checks straight away.
                .onChange(of: settings.checkForUpdates) { on in updates.checkIfDue(force: on) }
                if settings.checkForUpdates {
                    Toggle(isOn: $settings.includeNightlies) {
                        Text("Include nightly builds")
                        Text("Builds of work in progress, for trying changes before they're released")
                    }
                    .onChange(of: settings.includeNightlies) { _ in updates.checkIfDue(force: true) }
                }
            }
        }
    }
}

// MARK: - Apps & Sites

private struct PlacesTab: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var model: AppModel
    @State private var addingSite = false
    @State private var newSite = ""
    @FocusState private var siteFieldFocused: Bool

    var body: some View {
        Form {
            Section {
                ForEach(listedApps, id: \.self) { id in
                    let app = model.appInfo(id)
                    PlaceRow(title: app.name, icon: { AppIcon(app: app) },
                             onRemove: { settings.removeLine(id, from: \.targetAppsText) })
                }
                if listedApps.isEmpty {
                    Text("No apps yet").foregroundStyle(.secondary)
                }
            } header: {
                SectionHeader("Apps") { addAppMenu }
            } footer: {
                Footnote("Every paste in these apps is masked.")
            }

            Section {
                ForEach(addedBrowsers, id: \.self) { id in
                    BrowserRow(id: id)
                }
                if addedBrowsers.isEmpty {
                    Text("No browsers yet").foregroundStyle(.secondary)
                }
            } header: {
                SectionHeader("Browsers") { addBrowserMenu }
            } footer: {
                if addedBrowsers.allSatisfy(ContextDetector.isSupportedBrowser) {
                    Footnote("Listed websites masks only the websites below. All websites masks every paste.")
                } else {
                    Footnote("Listed websites masks only the websites below. Some browsers don't tell Cuttle which site is open, so there every paste is masked.")
                }
            }

            Section {
                ForEach(settings.urlPatterns, id: \.self) { site in
                    PlaceRow(title: site, icon: { IconTile(symbol: "globe", color: .gray) },
                             onRemove: { settings.removeLine(site, from: \.urlPatternsText) })
                }
                if settings.urlPatterns.isEmpty && !addingSite {
                    Text("No websites yet").foregroundStyle(.secondary)
                }
                if addingSite {
                    InlineAddRow(prompt: "chatgpt.com", text: $newSite, focused: $siteFieldFocused,
                                 onAdd: addSite, onCancel: { addingSite = false; newSite = "" })
                }
            } header: {
                SectionHeader("Websites") {
                    // A menu with only a primary action, so it looks exactly like the Apps "Add".
                    Menu {
                    } label: {
                        Label("Add", systemImage: "plus")
                    } primaryAction: {
                        addingSite = true
                        DispatchQueue.main.async { siteFieldFocused = true }
                    }
                    .addMenuStyle()
                }
            } footer: {
                Footnote(websitesFootnote)
            }

        }
    }

    private var websitesFootnote: String {
        let names = model.installedBrowsers.filter(settings.targetBrowsers.contains).map { model.appInfo($0).name }
        guard !names.isEmpty else { return "No browser is set to Listed websites." }
        return "Masked in \(ListFormatter.localizedString(byJoining: names)). Includes subdomains."
    }

    private var addAppMenu: some View {
        Menu {
            ForEach(runningApps, id: \.bundleIdentifier) { app in
                Button(app.localizedName ?? app.bundleIdentifier ?? "") {
                    if let id = app.bundleIdentifier { model.addApp(bundleID: id) }
                }
            }
            if !runningApps.isEmpty { Divider() }
            Button("Choose from Applications…", action: chooseApp)
        } label: {
            Label("Add", systemImage: "plus")
        }
        .addMenuStyle()
    }

    private var addBrowserMenu: some View {
        Menu {
            ForEach(availableBrowsers, id: \.self) { id in
                Button(model.appInfo(id).name) { model.addBrowser(bundleID: id) }
            }
        } label: {
            Label("Add", systemImage: "plus")
        }
        .addMenuStyle()
        .disabled(availableBrowsers.isEmpty)
    }

    /// Installed browsers added by hand: set to listed websites, or to all websites (in the app list).
    private var addedBrowsers: [String] {
        model.installedBrowsers.filter(settings.isListed)
    }

    /// Installed browsers not added yet, for the Add menu.
    private var availableBrowsers: [String] {
        model.installedBrowsers.filter { !settings.isListed($0) }
    }

    /// Listed apps that aren't browsers (those are set in the Browsers section). Apps that aren't
    /// installed stay in the list, since they start working once installed, but aren't shown.
    private var listedApps: [String] {
        let browsers = Set(model.installedBrowsers)
        return settings.targetApps.filter { !browsers.contains($0) && model.appInfo($0).icon != nil }
    }

    private var runningApps: [NSRunningApplication] {
        let hidden = Set(settings.targetApps).union(model.installedBrowsers)
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { app in
                guard app.activationPolicy == .regular, let id = app.bundleIdentifier,
                      id != Bundle.main.bundleIdentifier, !hidden.contains(id) else { return false }
                return seen.insert(id).inserted
            }
            .sorted { ($0.localizedName ?? "").localizedCaseInsensitiveCompare($1.localizedName ?? "") == .orderedAscending }
    }

    private func addSite() {
        guard settings.addSite(newSite) != nil else { return }
        newSite = ""
        addingSite = false
        FrontmostTracker.shared.refresh()
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if let id = Bundle(url: url)?.bundleIdentifier { model.addApp(bundleID: id) }
        }
    }
}

// MARK: - Masking

/// What gets masked, laid out by where it shows up, with a live preview at the top so every switch
/// can be tried on real text.
private struct MaskingTab: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var model: AppModel

    var body: some View {
        Form {
            Section {
                MaskPreview()
            } header: {
                Text("Try it")
            } footer: {
                Footnote("Type or paste anything to see what an AI app would get, with your settings. Nothing here is saved or sent.")
            }

            Section {
                KindRow(.name, "Names", example: "Sarah Okafor, Dr. Chen") {
                    SubtypeRow(.firstName, "First names on their own", detail: "\"ask Sarah\". Full names and surnames are always masked.")
                }
                KindRow(.user, "Usernames", example: "@sage_dev, /Users/jsmith, \"user_id\": 4821") {
                    SubtypeRow(.handle, "@handles and chat speakers", detail: "@sage_dev, [19:03] sage_dev:")
                    SubtypeRow(.account, "Account names and IDs", detail: "Home folders, user fields, /users/4821")
                }
                KindRow(.email, "Emails", example: "sarah@example.com") {
                    Picker("Replace", selection: $settings.keepEmailDomain) {
                        Text("The whole address").tag(false)
                        Text("Only the name, keep @domain").tag(true)
                    }
                    .pickerStyle(.menu)
                    .padding(.leading, 20)
                }
                KindRow(.phone, "Phone numbers", example: "+1 415 555 0132, 0491 570 156")
                KindRow(.address, "Street addresses", example: "12 Rose St, Fitzroy VIC 3065")
                KindRow(.dob, "Birthdays", example: "\"dob\": \"1988-04-12\"")
            } header: {
                Text("People")
            } footer: {
                NameDetectionStatus(state: model.nameDetection)
            }

            Section("Numbers") {
                KindRow(.govID, "ID numbers", example: "SSN 123-45-6789, MRN-00482913") {
                    SubtypeRow(.governmentID, "Government IDs", detail: "Social security, tax file and Medicare numbers, passports")
                    SubtypeRow(.recordNumber, "Record and employee numbers", detail: "MRN-00482913, EMP204518")
                }
                KindRow(.card, "Payment cards", example: "4242 4242 4242 4242, checked with Luhn")
            }

            Section {
                KindRow(.secret, "Secrets and API keys", example: "sk-…, ghp_…, PASSWORD=…, Bearer tokens")
                KindRow(.ip, "IP addresses", example: "203.0.113.7") {
                    SubtypeRow(.privateIP, "Private network addresses", detail: "192.168.x, 10.x, 172.16–31.x")
                }
                Toggle(isOn: $settings.fieldMasking) {
                    Text("Read labels in code and logs")
                    Text("Masks a value by its key, like \"email\": or PASSWORD=, even when it doesn't look like one")
                }
            } header: {
                Text("Code and logs")
            }

            Section {
                KindRow(.org, "Organisations", example: "Northwind Traders")
                KindRow(.place, "Places", example: "Ballarat, Lake Tahoe")
            } header: {
                Text("Optional")
            } footer: {
                Footnote("Off by default: they often catch library and product names. For a client or project name, Always mask on the Terms tab works better.")
            }
        }
    }
}

/// A kind's switch, with an example of what it catches, and its parts underneath while it's on.
private struct KindRow<Parts: View>: View {
    @EnvironmentObject var settings: AppSettings
    let kind: PIIKind
    let title: String
    let example: String
    let parts: Parts

    init(_ kind: PIIKind, _ title: String, example: String, @ViewBuilder parts: () -> Parts) {
        self.kind = kind
        self.title = title
        self.example = example
        self.parts = parts()
    }

    var body: some View {
        let on = settings.enabledKinds.contains(kind)
        Toggle(isOn: Binding(
            get: { on },
            set: { if $0 { settings.enabledKinds.insert(kind) } else { settings.enabledKinds.remove(kind) } }
        )) {
            Text(title)
            Text(example)
        }
        if on { parts }
    }
}

extension KindRow where Parts == EmptyView {
    init(_ kind: PIIKind, _ title: String, example: String) {
        self.init(kind, title, example: example) { EmptyView() }
    }
}

/// A checkbox under a kind: checked means masked.
private struct SubtypeRow: View {
    @EnvironmentObject var settings: AppSettings
    let subtype: PIISubtype
    let title: String
    let detail: String

    init(_ subtype: PIISubtype, _ title: String, detail: String) {
        self.subtype = subtype
        self.title = title
        self.detail = detail
    }

    var body: some View {
        Toggle(isOn: Binding(
            get: { !settings.excludedSubtypes.contains(subtype) },
            set: { if $0 { settings.excludedSubtypes.remove(subtype) } else { settings.excludedSubtypes.insert(subtype) } }
        )) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.checkbox)
        .padding(.leading, 20)
    }
}

/// Which name finder is in use: the model is the one the accuracy numbers are for.
private struct NameDetectionStatus: View {
    let state: AppModel.NameDetection

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Circle().fill(color).frame(width: 7, height: 7)
            Footnote(text).padding(.horizontal, -10)
        }
        .padding(.horizontal, 10)
    }

    private var color: Color {
        switch state {
        case .model: .green
        case .loading, .downloading: .orange
        case .basic: .secondary
        }
    }

    private var text: String {
        switch state {
        case .model: "Names are found by the on-device name model."
        case .loading: "Loading the on-device name model…"
        case .downloading: "macOS is downloading the language model the name model needs. Until then, names are found by Apple's basic tagger, which misses more."
        case .basic:
            if #available(macOS 14, *) { "Names are found by Apple's basic tagger: the on-device name model can't run on this Mac." }
            else { "Names are found by Apple's basic tagger. The on-device name model, which catches more, needs macOS 14." }
        }
    }
}

/// Masks the text as a paste would, with a throwaway vault, and shows the result with each placeholder
/// highlighted. Runs off the main thread, a moment after the last change.
private struct MaskPreview: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var model: AppModel
    @State private var text = MaskPreview.sample
    @State private var result: AttributedString?
    @State private var summary = ""

    static let sample = """
        Hi Sarah, Dan Okafor (dan.okafor@example.com, +1 415 555 0132) says @sage_dev can deploy.
        Patient MRN-00482913 seen at 12 Rose St, Fitzroy VIC 3065. OPENAI_API_KEY=sk-proj-4fQ9xT2mLw8vZr6bNc3Hd
        curl -H "Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiI0ODIxIn0.c2lnbmF0dXJl" http://192.168.1.20:8080/users/4821
        """

    /// Everything that changes the result; a change reruns it.
    private struct Input: Equatable {
        let text: String, kinds: Set<PIIKind>, excluded: Set<PIISubtype>, keepDomain: Bool, fields: Bool, custom: [String], ignore: [String]
        let names: AppModel.NameDetection
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextEditor(text: $text)
                .font(.system(size: 12))
                .frame(height: 74)
                .scrollContentBackground(.hidden)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.primary.opacity(0.04)))
                .accessibilityLabel("Text to try")
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "arrow.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                Text(summary).font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                if text != Self.sample {
                    Button("Reset") { text = Self.sample }.buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            ScrollView {
                Text(result ?? AttributedString(text))
                    .font(.system(size: 12))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 74)
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
            .accessibilityLabel("What the AI app gets")
        }
        .task(id: input) { await run(input) }
    }

    private var input: Input {
        Input(text: text, kinds: settings.enabledKinds, excluded: settings.excludedSubtypes, keepDomain: settings.keepEmailDomain,
              fields: settings.fieldMasking, custom: settings.customTerms, ignore: settings.ignoreTerms, names: model.nameDetection)
    }

    private func run(_ input: Input) async {
        try? await Task.sleep(nanoseconds: 200_000_000)
        guard !Task.isCancelled else { return }
        var options = settings.maskOptions
        options.detector.entityFinder = model.entities
        let text = input.text
        let masked = await Task.detached(priority: .userInitiated) {
            Masker(vault: Vault()) { options }.mask(text)
        }.value
        guard !Task.isCancelled else { return }
        result = Self.highlight(masked)
        let counts = masked.counts
        summary = counts.isEmpty ? "Nothing to mask"
            : counts.map { "\($0.count) \(Self.noun($0.kind, $0.count))" }.joined(separator: ", ")
    }

    /// The masked text with every placeholder tinted.
    private static func highlight(_ r: MaskResult) -> AttributedString {
        var out = AttributedString(r.text)
        let placeholders = Set(r.items.map(\.placeholder))
        for p in placeholders.sorted(by: { $0.count > $1.count }) {
            var searchStart = out.startIndex
            while searchStart < out.endIndex, let range = out[searchStart...].range(of: p) {
                if out[range].backgroundColor == nil {
                    out[range].backgroundColor = Color.accentColor.opacity(0.18)
                    out[range].foregroundColor = Color.accentColor
                }
                searchStart = range.upperBound
            }
        }
        return out
    }

    private static func noun(_ kind: PIIKind, _ n: Int) -> String {
        let one: String = switch kind {
        case .name: "name"
        case .email: "email"
        case .phone: "phone number"
        case .address: "address"
        case .user: "username"
        case .dob: "birthday"
        case .card: "card"
        case .govID: "ID number"
        case .ip: "IP address"
        case .secret: "secret"
        case .org: "organisation"
        case .place: "place"
        case .custom: "term"
        }
        return n == 1 ? one : (one.hasSuffix("s") ? one + "es" : one + "s")
    }
}

// MARK: - Terms

private struct TermsTab: View {
    var body: some View {
        Form {
            TermsSection(title: "Never mask", prompt: "Your company name", keyPath: \.ignoreTermsText,
                         footer: "Left alone when a detected value matches exactly, ignoring case. Good for your company and product names. The paste banner's Never mask adds here too.")
            TermsSection(title: "Always mask", prompt: "Client name", keyPath: \.customTermsText,
                         footer: "Replaced wherever they appear as whole words, ignoring case, even when Cuttle wouldn't spot them. Good for client names. ⌥⌘M on selected text adds here too.")
        }
    }
}

private struct TermsSection: View {
    let title: String
    let prompt: String
    let keyPath: ReferenceWritableKeyPath<AppSettings, String>
    let footer: String
    @EnvironmentObject var settings: AppSettings
    @State private var adding = false
    @State private var newTerm = ""
    @FocusState private var fieldFocused: Bool

    private var terms: [String] { AppSettings.lines(settings[keyPath: keyPath]) }

    var body: some View {
        Section {
            ForEach(terms, id: \.self) { term in
                HStack(spacing: 9) {
                    Text(term).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    RemoveButton(label: term) { settings.removeLine(term, from: keyPath) }
                }
            }
            if adding {
                InlineAddRow(prompt: prompt, text: $newTerm, focused: $fieldFocused, onAdd: add,
                             onCancel: { adding = false; newTerm = "" })
            } else if terms.isEmpty {
                Text("No terms yet").foregroundStyle(.secondary)
            }
        } header: {
            HStack {
                Text(title)
                if !terms.isEmpty {
                    Text("\(terms.count)").foregroundStyle(.secondary).monospacedDigit()
                }
                Spacer()
                Button {
                    adding = true
                    DispatchQueue.main.async { fieldFocused = true }
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .opacity(adding ? 0.35 : 1)
                .disabled(adding)
            }
        } footer: {
            Footnote(footer)
        }
    }

    /// Adds the term and keeps the field open for the next one.
    private func add() {
        let value = newTerm.trimmingCharacters(in: .whitespaces)
        guard !value.isEmpty else { return }
        settings.addLine(value, to: keyPath)
        newTerm = ""
        fieldFocused = true
    }
}

// MARK: - Advanced

private struct AdvancedTab: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var model: AppModel
    @State private var accessReport = ""

    var body: some View {
        Form {
            Section {
                Picker("When a tab can't be read", selection: $settings.maskWhenURLUnknown) {
                    Text("Mask anyway").tag(true)
                    Text("Paste normally").tag(false)
                }
                .pickerStyle(.menu)
                HStack {
                    Text("Browser access")
                    Spacer()
                    Button("Check") { model.requestBrowserAccess { accessReport = $0 } }
                }
                if !accessReport.isEmpty {
                    Text(accessReport).font(.system(size: 11.5)).foregroundStyle(.secondary)
                }
            } header: {
                Text("Browsers")
            } footer: {
                Footnote("Cuttle reads the address of the active tab to know which site you're on. macOS asks once per browser (Privacy & Security → Automation).")
            }

            Section("Shortcuts") {
                Toggle(isOn: $settings.rawPasteShortcut) {
                    HStack { Text("Paste original"); Spacer(); KeyCaps("⌥⌘V") }
                    Text("Skips masking for one paste")
                }
                Toggle(isOn: $settings.alwaysMaskShortcut) {
                    HStack { Text("Always mask selection"); Spacer(); KeyCaps("⌥⌘M") }
                    Text("Adds the selected text to Always mask")
                }
            }
        }
    }
}

// MARK: - Components

/// A text field row with Cancel and Add, for adding to a list in place.
private struct InlineAddRow: View {
    let prompt: String
    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    let onAdd: () -> Void
    let onCancel: () -> Void

    var body: some View {
        let empty = text.trimmingCharacters(in: .whitespaces).isEmpty
        HStack(spacing: 9) {
            TextField(prompt, text: $text, prompt: Text(prompt))
                .textFieldStyle(.plain)
                .labelsHidden()
                .focused(focused)
                .onSubmit(onAdd)
                .onExitCommand(perform: onCancel)
            Button("Cancel", action: onCancel).buttonStyle(.plain).foregroundStyle(.secondary)
            Button("Add", action: onAdd)
                .buttonStyle(.plain)
                .fontWeight(.medium)
                .foregroundStyle(empty ? Color.secondary : Color.accentColor)
                .disabled(empty)
        }
    }
}

/// Section footer text, left-aligned and lined up with the section titles.
private struct Footnote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
    }
}

private struct KeyCaps: View {
    let keys: String
    init(_ keys: String) { self.keys = keys }

    var body: some View {
        Text(keys)
            .font(.system(size: 11, design: .monospaced))
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.08)))
    }
}

/// An added browser and what Cuttle does with pastes in it: only the listed websites (when it can read
/// the tab address) or all websites (the browser is in the app list).
private struct BrowserRow: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var model: AppModel
    let id: String

    private var readable: Bool { ContextDetector.isSupportedBrowser(id) }

    private var allWebsites: Binding<Bool> {
        Binding(get: { settings.targetApps.contains(id) },
                set: { model.setBrowser(bundleID: id, allWebsites: $0) })
    }

    private var status: String {
        if !readable { return "Can't see which site is open, so every paste is masked" }
        if allWebsites.wrappedValue { return "Every paste is masked" }
        let sites = settings.urlPatterns
        return sites.isEmpty ? "No websites listed yet" : "Only " + sites.joined(separator: ", ")
    }

    var body: some View {
        let app = model.appInfo(id)
        HStack(spacing: 9) {
            AppIcon(app: app).frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(app.name).lineLimit(1)
                Text(status).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if readable {
                Picker(app.name, selection: allWebsites) {
                    Text("Listed websites").tag(false)
                    Text("All websites").tag(true)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            RemoveButton(label: app.name) { model.removeBrowser(bundleID: id) }
        }
    }
}

private extension View {
    /// The look of every section's "Add" menu.
    func addMenuStyle() -> some View {
        menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().font(.system(size: 12))
    }
}

private struct AppIcon: View {
    let app: AppModel.AppInfo

    var body: some View {
        if let icon = app.icon { Image(nsImage: icon).resizable() }
    }
}

private struct SectionHeader<Trailing: View>: View {
    let title: String
    let trailing: Trailing

    init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            trailing
        }
    }
}

/// A list row with an icon, a name and a remove button. `onRemove: nil` shows no button.
private struct PlaceRow<Icon: View>: View {
    let title: String
    var warning: String?
    let icon: Icon
    let onRemove: (() -> Void)?

    init(title: String, warning: String? = nil, @ViewBuilder icon: () -> Icon, onRemove: (() -> Void)?) {
        self.title = title
        self.warning = warning
        self.icon = icon()
        self.onRemove = onRemove
    }

    var body: some View {
        HStack(spacing: 9) {
            icon.frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1).truncationMode(.middle)
                if let warning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                }
            }
            Spacer()
            if let onRemove { RemoveButton(label: title, action: onRemove) }
        }
    }
}

private struct RemoveButton: View {
    let label: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "minus.circle").foregroundStyle(.secondary)
        }
        .buttonStyle(.borderless)
        .help("Remove")
        .accessibilityLabel("Remove \(label)")
    }
}

private struct IconTile: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 22, height: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(color))
    }
}
