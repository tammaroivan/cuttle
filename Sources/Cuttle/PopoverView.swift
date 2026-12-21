import AppKit
import SwiftUI

/// The menu bar popover. It answers "what happens if I paste here?" for the app or tab in front,
/// and holds the few things you'd reach for in passing. Everything set-once lives in Settings.
struct PopoverView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var model: AppModel
    @ObservedObject var tracker = FrontmostTracker.shared
    @ObservedObject private var updates = UpdateChecker.shared
    /// Closes the popover and opens Settings (owned by StatusItemController).
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !model.tapActive {
                notice(icon: "exclamationmark.triangle.fill",
                       text: "Cuttle needs Accessibility access to catch ⌘V. If it's already on there, remove Cuttle from the list and add it again.") {
                    Button("Open") { model.openAccessibilitySettings() }.controlSize(.small)
                }
            } else if model.secureInputBlocking {
                notice(icon: "lock.fill",
                       text: "Another app has Secure Input on (a password field or a terminal setting), so pastes aren't masked until it lets go.") {
                    EmptyView()
                }
            }
            if let update = updates.available { updateNotice(update) }
            if let place = tracker.place { header(place) }

            if settings.isPaused {
                MenuRow(title: "Resume", symbol: "play.fill") { model.resume() }
            } else {
                MenuRow(title: "Pause", symbol: "pause.fill", trailing: .chevron) { showPauseMenu() }
            }
            MenuRow(title: "Unmask clipboard", symbol: "doc.on.clipboard") { model.unmaskClipboard() }
                .help("Put the real values back in place of [NAME_1]-style placeholders on the clipboard")
            Divider().padding(.horizontal, 9).padding(.vertical, 4)
            MenuRow(title: "Settings…", symbol: "gearshape", trailing: .shortcut("⌘,"), action: openSettings)
                .keyboardShortcut(",", modifiers: .command)
            MenuRow(title: "Quit Cuttle", symbol: "power", trailing: .shortcut("⌘Q")) { NSApp.terminate(nil) }
                .keyboardShortcut("q", modifiers: .command)
        }
        .padding(6)
        .frame(width: 280)
    }

    // MARK: Context header

    private func header(_ place: FrontmostPlace) -> some View {
        let protection = tracker.protection(settings: settings)
        let (dot, status) = Self.status(protection)
        let showSwitch: Bool = {
            if case .paused = protection { return false }
            if protection == .allWebsites { return false }   // set per browser in Settings
            return place.kind != .unreadableTab
        }()
        return HStack(spacing: 10) {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let icon = model.appInfo(place.bundleID).icon {
                        Image(nsImage: icon).resizable()
                    } else {
                        Image(systemName: "app.dashed").resizable().foregroundStyle(.secondary)
                    }
                }
                .frame(width: 32, height: 32)
                Circle()
                    .fill(dot)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                    .offset(x: 3, y: 3)
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(place.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Text(status).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 6)
            if showSwitch {
                Toggle("Mask pastes in \(place.name)", isOn: Binding(
                    get: { protection == .masking },
                    set: { model.setMasking($0, for: place) }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .controlSize(.small)
                .help("Mask pastes in \(place.name)")
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.primary.opacity(0.06)))
        .padding(.bottom, 4)
    }

    private static let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()

    static func status(_ protection: Protection) -> (Color, String) {
        switch protection {
        case .masking: return (.green, "Pastes are masked")
        case .allWebsites: return (.green, "Masked on all websites")
        case .notInList: return (.gray, "Pastes go through as-is")
        case .unreadable(true): return (.orange, "Can't read tab · masking anyway")
        case .unreadable(false): return (.orange, "Can't read tab · not masking")
        case .paused(let until):
            let calendar = Calendar.current
            if until > Date().addingTimeInterval(400 * 24 * 60 * 60) { return (.gray, "Paused") }
            if calendar.isDateInToday(until) { return (.gray, "Paused until \(timeFormat.string(from: until))") }
            if calendar.isDateInTomorrow(until), until == calendar.startOfDay(for: until) { return (.gray, "Paused until tomorrow") }
            return (.gray, "Paused until tomorrow, \(timeFormat.string(from: until))")
        }
    }

    // MARK: Pause

    private func showPauseMenu() {
        let menu = NSMenu()
        for length in AppModel.PauseLength.allCases {
            menu.addItem(ClosureMenuItem(title: length.title) { model.pause(length) })
        }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    // MARK: Notices

    private func updateNotice(_ update: UpdateChecker.Release) -> some View {
        notice(icon: "arrow.down.circle.fill", tint: .accentColor,
               text: updates.installedWithHomebrew && !update.isNightly
                   ? "Cuttle \(update.version) is available. Copy the update command and paste it into Terminal."
                   : "Cuttle \(update.version) is available.") {
            UpdateButton(update: update)
        }
    }

    private func notice(icon: String, tint: Color = .orange, text: String, @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon).foregroundStyle(tint)
            Text(text)
                .font(.system(size: 11.5))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            action()
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(tint.opacity(0.12)))
        .padding(.bottom, 4)
    }
}

/// "Copy" (the brew command) for Homebrew installs, "Download" otherwise.
struct UpdateButton: View {
    let update: UpdateChecker.Release
    @ObservedObject private var updates = UpdateChecker.shared

    var body: some View {
        if updates.installedWithHomebrew && !update.isNightly {   // the cask only has releases
            Button("Copy") {
                ClipboardWatcher.shared.write(UpdateChecker.brewCommand)
                Banner.shared.showMessage("Copied the update command", symbol: "doc.on.clipboard")
            }
            .controlSize(.small)
            .help(UpdateChecker.brewCommand)
        } else {
            Button("Download") { NSWorkspace.shared.open(update.page) }.controlSize(.small)
        }
    }
}

/// A row that looks and highlights like a menu item.
private struct MenuRow: View {
    enum Trailing { case none, chevron, shortcut(String) }

    let title: String
    let symbol: String
    var trailing: Trailing = .none
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13))
                    .frame(width: 16)
                    .foregroundStyle(hovered ? Color.white : Color.secondary)
                Text(title).font(.system(size: 13))
                Spacer(minLength: 4)
                switch trailing {
                case .none: EmptyView()
                case .chevron:
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(hovered ? Color.white : Color.secondary)
                case .shortcut(let keys):
                    Text(keys).font(.system(size: 12)).foregroundStyle(hovered ? Color.white.opacity(0.85) : Color.secondary)
                }
            }
            .foregroundStyle(hovered ? Color.white : Color.primary)
            .padding(.horizontal, 9)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovered ? Color.accentColor : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// An NSMenuItem that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    @objc private func run() { handler() }
}
