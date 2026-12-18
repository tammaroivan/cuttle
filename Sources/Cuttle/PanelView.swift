import AppKit
import CuttleCore
import SwiftUI

/// Transient UI state for the panel. Shared so StatusItemController can size and reset it.
@MainActor
final class PanelState: ObservableObject {
    static let shared = PanelState()
    /// The one open section, if any. One at a time keeps the panel short.
    @Published var expanded: String?
    /// Measured height of the scrolling part, so the popover can size to it (a ScrollView has no natural height).
    @Published var contentHeight: CGFloat = 300
    /// Visible height of the screen the menu bar icon is on, set each time the panel opens.
    @Published var screenHeight: CGFloat = 800
    @Published var newSite = ""
    @Published var newAlways = ""
    @Published var newNever = ""
    @Published var message = ""

    /// Called when the panel closes.
    func reset() {
        expanded = nil
        message = ""
    }
}

/// Which row the mouse is over. Separate from PanelState so hovering only redraws rows.
final class HoverState: ObservableObject {
    static let shared = HoverState()
    @Published var id: String?
}

struct PanelView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var model: AppModel
    @ObservedObject var ui: PanelState
    @ObservedObject private var updates = UpdateChecker.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if !model.tapActive {
                banner(icon: "exclamationmark.triangle.fill",
                       text: "Needs Accessibility access to catch ⌘V. If Cuttle is already switched on there, remove it from the list and add it again.") {
                    Button("Open") { model.openAccessibilitySettings() }.controlSize(.small)
                }
            } else if model.secureInputBlocking {
                banner(icon: "lock.shield.fill",
                       text: "Another app has Secure Input on (a password field or a terminal setting), so pastes aren't masked until it lets go.") {
                    EmptyView()
                }
            }
            if let update = updates.available { updateBanner(update) }
            // Header and footer stay put; the middle scrolls once it's taller than the screen allows.
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    card { activeIn }
                    card { maskKinds }
                    card {
                        VStack(spacing: 0) {
                            Collapsible(title: "Options", id: "options", expanded: $ui.expanded) { options }
                            Divider().padding(.vertical, 8)
                            Collapsible(title: "Custom terms", id: "terms", expanded: $ui.expanded) { terms }
                        }
                    }
                }
                .background(GeometryReader { Color.clear.preference(key: ContentHeight.self, value: $0.size.height) })
            }
            .frame(height: min(ui.contentHeight, maxScrollHeight))
            .onPreferenceChange(ContentHeight.self) { ui.contentHeight = $0 }
            footer
        }
        .padding(14)
        .frame(width: 340)
    }

    /// Screen height minus the header, footer, padding and (when shown) a warning banner.
    private var maxScrollHeight: CGFloat {
        let warning = !model.tapActive || model.secureInputBlocking
        return ui.screenHeight - 160 - (warning ? 60 : 0) - (updates.available != nil ? 55 : 0)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(settings.enabled ? Color.accentColor : Color.secondary.opacity(0.35))
                    .frame(width: 30, height: 30)
                Image(nsImage: CuttleIcon.image(active: true))
                    .renderingMode(.template)
                    .foregroundStyle(.white)
            }
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("Cuttle").font(.system(size: 13, weight: .semibold))
                    Button(UpdateChecker.currentVersion) { NSWorkspace.shared.open(UpdateChecker.releaseNotes) }
                        .buttonStyle(.plain)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .help("What's new in this version")
                }
                Text(settings.enabled ? model.lastResult : "Paused")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $settings.enabled)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
        }
    }

    private func updateBanner(_ update: UpdateChecker.Release) -> some View {
        banner(icon: "arrow.down.circle.fill", tint: .accentColor,
               text: updates.installedWithHomebrew
                   ? "Cuttle \(update.version) is available. Copy the update command and paste it into Terminal."
                   : "Cuttle \(update.version) is available.") {
            if updates.installedWithHomebrew {
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(UpdateChecker.brewCommand, forType: .string)
                    model.note("Copied: \(UpdateChecker.brewCommand)")
                }
                .controlSize(.small)
                .help(UpdateChecker.brewCommand)
            } else {
                Button("Download") { NSWorkspace.shared.open(update.page) }.controlSize(.small)
            }
        }
    }

    private func banner(icon: String, tint: Color = .orange, text: String, @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text)
                .font(.system(size: 11.5))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            action()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint.opacity(0.12)))
    }

    // MARK: Active in

    private var activeIn: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(title: "Active in")
            VStack(spacing: 1) {
                ForEach(installedTargetApps, id: \.self) { id in
                    let app = model.appInfo(id)
                    Row(id: "app:" + id, onRemove: { settings.removeLine(id, from: \.targetAppsText) }) {
                        if let icon = app.icon {
                            Image(nsImage: icon).resizable().frame(width: 16, height: 16)
                        } else {
                            Image(systemName: "app.dashed").frame(width: 16)
                        }
                        Text(app.name).lineLimit(1)
                    }
                }
                ForEach(settings.urlPatterns, id: \.self) { pattern in
                    Row(id: "url:" + pattern, onRemove: { settings.removeLine(pattern, from: \.urlPatternsText) }) {
                        Image(systemName: "globe").foregroundStyle(.secondary).frame(width: 16)
                        Text(pattern).lineLimit(1)
                    }
                }
                if installedTargetApps.isEmpty && settings.urlPatterns.isEmpty {
                    Text("Nothing yet. Add an app or site below.")
                        .font(.system(size: 11.5)).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                }
            }
            HStack(spacing: 6) {
                TextField("Add a site, e.g. claude.ai", text: $ui.newSite)
                    .textFieldStyle(.roundedBorder)
                    .controlSize(.small)
                    .onSubmit(addSite)
                Menu {
                    if let app = model.lastExternalApp, let id = app.bundleIdentifier {
                        Button("Add app: \(app.localizedName ?? id)") {
                            model.addLastAppAsTarget()
                            ui.message = ""
                        }
                        .disabled(settings.targetApps.contains(id))
                    }
                    if model.lastAppIsBrowser {
                        Button("Add current tab's site") { model.addCurrentTabDomain { ui.message = $0 } }
                    }
                    Divider()
                    Button("Check browser access") { model.requestBrowserAccess { ui.message = $0 } }
                } label: {
                    Image(systemName: "plus")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Add the app or browser tab you were just using")
            }
            if !ui.message.isEmpty {
                Text(ui.message)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Apps in the list that aren't installed stay listed (they start working once installed) but aren't shown.
    private var installedTargetApps: [String] {
        settings.targetApps.filter { model.appInfo($0).icon != nil }
    }

    private func addSite() {
        guard settings.addSite(ui.newSite) != nil else { return }
        ui.newSite = ""
    }

    // MARK: Mask kinds

    private var maskKinds: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionLabel(title: "Mask")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 6)], alignment: .leading, spacing: 6) {
                ForEach(PIIKind.configurable) { kind in
                    Chip(title: kind.shortName, isOn: settings.enabledKinds.contains(kind)) {
                        settings.enabledKinds.formSymmetricDifference([kind])
                    }
                    .help(kind.displayName)
                }
            }
        }
    }

    // MARK: Collapsibles

    private var terms: some View {
        VStack(alignment: .leading, spacing: 12) {
            termList(title: "Always mask", placeholder: "Client or colleague name…",
                     items: settings.customTerms, text: $ui.newAlways, keyPath: \.customTermsText)
            termList(title: "Never mask", placeholder: "e.g. your company name",
                     items: settings.ignoreTerms, text: $ui.newNever, keyPath: \.ignoreTermsText)
        }
    }

    private func termList(title: String, placeholder: String, items: [String], text: Binding<String>,
                          keyPath: ReferenceWritableKeyPath<AppSettings, String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            ForEach(items, id: \.self) { item in
                Row(id: title + ":" + item, onRemove: { settings.removeLine(item, from: keyPath) }) {
                    Text(item).lineLimit(1)
                }
            }
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .onSubmit {
                    let value = text.wrappedValue.trimmingCharacters(in: .whitespaces)
                    guard !value.isEmpty else { return }
                    settings.addLine(value, to: keyPath)
                    text.wrappedValue = ""
                }
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingRow(title: "Understand code and logs", subtitle: "Masks values by their label, like \"email\": or PASSWORD=", isOn: $settings.fieldMasking)
            SettingRow(title: "Keep email domains",
                       subtitle: settings.keepEmailDomain ? "[EMAIL_1]@gmail.com" : "[EMAIL_1]",
                       monoSubtitle: true,
                       isOn: $settings.keepEmailDomain)
            SettingRow(title: "Show what got masked", subtitle: "A note at the top of the screen, with Undo", isOn: $settings.showToast)
            SettingRow(title: "⌥⌘V pastes the original", subtitle: "Skips masking for one paste", isOn: $settings.rawPasteShortcut)
            SettingRow(title: "Unmask on copy", subtitle: "Copying a reply restores the real values", isOn: $settings.unmaskOnCopy)
            SettingRow(title: "Restore clipboard after paste", subtitle: "Your clipboard keeps the real text", isOn: $settings.restoreClipboard)
            SettingRow(title: "Mask when a tab can't be checked", subtitle: "If Cuttle can't read the browser tab's address", isOn: $settings.maskWhenURLUnknown)
            SettingRow(title: "Check for updates", subtitle: "Asks GitHub once a day. Nothing else is sent", isOn: $settings.checkForUpdates)
                // Switching it on checks straight away.
                .onChange(of: settings.checkForUpdates) { on in updates.checkIfDue(force: on) }
            SettingRow(title: "Launch at login", subtitle: nil,
                       isOn: Binding(get: { model.launchAtLogin }, set: { model.launchAtLogin = $0 }))
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 14) {
            Button("Unmask clipboard") { model.unmaskClipboard() }
                .help("Put the real details back in place of the [NAME_1]-style placeholders on your clipboard")
            Button(model.vaultCount == 0 ? "Nothing masked yet" : "Forget \(model.vaultCount) placeholders") { model.resetVault() }
                .disabled(model.vaultCount == 0)
                .help("Forget which real value each placeholder stands for. Quitting does this too.")
            Spacer()
            Button("Quit") { NSApp.terminate(nil) }
        }
        .buttonStyle(.plain)
        .font(.system(size: 11.5))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
    }

    private func card<C: View>(@ViewBuilder _ content: () -> C) -> some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045)))
    }
}

// MARK: - Components

private struct ContentHeight: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct SectionLabel: View {
    let title: String
    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(.secondary)
    }
}

private struct Row<Content: View>: View {
    let id: String
    let onRemove: () -> Void
    @ViewBuilder let content: Content
    @ObservedObject private var hover = HoverState.shared

    private var isHovered: Bool { hover.id == id }

    var body: some View {
        HStack(spacing: 8) {
            content
            Spacer(minLength: 4)
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .opacity(isHovered ? 1 : 0)
            .help("Remove")
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(isHovered ? Color.primary.opacity(0.06) : .clear))
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hover.id = id } else if hover.id == id { hover.id = nil }
        }
    }
}

private struct Chip: View {
    let title: String
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: isOn ? "checkmark" : "plus")
                    .font(.system(size: 8.5, weight: .bold))
                Text(title)
            }
            .font(.system(size: 11.5, weight: .medium))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
            .background(Capsule().fill(isOn ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.05)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

private struct SettingRow: View {
    let title: String
    let subtitle: String?
    var monoSubtitle = false
    @Binding var isOn: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 12.5))
                if let subtitle {
                    Text(subtitle)
                        .font(monoSubtitle ? .system(size: 10.5, design: .monospaced) : .system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.mini)
        }
    }
}

private struct Collapsible<Content: View>: View {
    let title: String
    let id: String
    @Binding var expanded: String?
    /// Built only while open.
    @ViewBuilder let content: () -> Content

    private var isOpen: Bool { expanded == id }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) {
                    expanded = isOpen ? nil : id
                }
            } label: {
                HStack {
                    Text(title).font(.system(size: 12.5, weight: .medium))
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isOpen { content() }
        }
    }
}
