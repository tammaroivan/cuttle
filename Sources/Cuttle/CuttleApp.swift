import AppKit
import Combine
import SwiftUI

/// Plain AppKit entry point: a menu bar icon, its popover and a Settings window.
@main
@MainActor
enum CuttleApp {
    private static let delegate = AppDelegate()

    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        app.run()
    }
}

/// The menu bar icon and its popover. A popover (rather than SwiftUI's MenuBarExtra window) keeps
/// Cuttle's plain AppKit setup and stays attached to the icon when its height changes.
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var observers: Set<AnyCancellable> = []
    /// Closes the popover on clicks in other apps. `.transient` alone stops doing that after a menu
    /// inside the popover (Pause) has been used.
    private var outsideClicks: Any?

    override init() {
        super.init()
        let settings = AppSettings.shared, model = AppModel.shared
        let host = NSHostingController(rootView: PopoverView(openSettings: { [weak self] in self?.openSettings() })
            .environmentObject(settings)
            .environmentObject(model))
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
        popover.behavior = .transient
        popover.delegate = self

        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.setAccessibilityLabel("Cuttle")
        updateIcon()
        settings.objectWillChange
            .merge(with: model.$tapActive.map { _ in }, model.$secureInputBlocking.map { _ in },
                   UpdateChecker.shared.$available.map { _ in }, FrontmostTracker.shared.$place.map { _ in })
            .receive(on: RunLoop.main)   // these fire before the value changes
            .sink { [weak self] in self?.updateIcon() }
            .store(in: &observers)
    }

    /// The Cuttle mark: solid where a paste would be masked, faded where it wouldn't (not in the
    /// list, or paused). Warnings take over the icon while pastes can't be caught at all.
    private func updateIcon() {
        let model = AppModel.shared
        let button = item.button
        if !model.tapActive {
            button?.image = NSImage(systemSymbolName: "exclamationmark.shield", accessibilityDescription: "Cuttle needs Accessibility access")
        } else if model.secureInputBlocking {
            button?.image = NSImage(systemSymbolName: "lock.shield", accessibilityDescription: "Secure Input is on; pastes aren't masked")
        } else {
            let protection = FrontmostTracker.shared.protection()
            let image = CuttleIcon.image(active: protection.masks, dot: UpdateChecker.shared.available != nil)
            button?.image = image
            var description = switch protection {
            case .masking, .allWebsites, .unreadable(true): "Cuttle, masking pastes here"
            case .notInList, .unreadable(false): "Cuttle, not masking here"
            case .paused: "Cuttle, paused"
            }
            if UpdateChecker.shared.available != nil { description += ", update available" }
            button?.setAccessibilityValue(description)
            button?.toolTip = description
        }
    }

    @objc private func toggle() {
        guard let button = item.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            // The app in front stays the one the popover is about (AppModel ignores Cuttle activating).
            FrontmostTracker.shared.refresh()
            // So ⌘, and ⌘Q reach the popover.
            if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                self?.popover.performClose(nil)
            }
        }
    }

    func openSettings() {
        popover.performClose(nil)
        SettingsWindow.shared.show()
    }

    func popoverDidClose(_ notification: Notification) {
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private static let editActions: [String: Selector] = [
        "x": #selector(NSText.cut(_:)),
        "c": #selector(NSText.copy(_:)),
        "v": #selector(NSText.paste(_:)),
        "a": #selector(NSResponder.selectAll(_:)),
        "z": Selector(("undo:")),
        "w": #selector(NSWindow.performClose(_:)),
    ]

    private var statusItem: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppModel.shared.start()
        UpdateChecker.shared.start()
        statusItem = StatusItemController()

        // Menu-bar-only apps have no menus, so ⌘C/⌘V/⌘X/⌘A/⌘Z wouldn't reach text fields and ⌘W wouldn't
        // close Settings. Route them manually.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard let key = event.charactersIgnoringModifiers?.lowercased() else { return event }
            var action: Selector?
            if flags == .command { action = Self.editActions[key] }
            if flags == [.command, .shift], key == "z" { action = Selector(("redo:")) }
            if let action, NSApp.sendAction(action, to: nil, from: nil) { return nil }
            return event
        }
    }
}
