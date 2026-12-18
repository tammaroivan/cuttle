import AppKit
import Combine
import SwiftUI

/// Plain AppKit entry point: Cuttle has no windows, only a menu bar icon and its popover.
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

/// The menu bar icon and its popover. A popover (rather than SwiftUI's MenuBarExtra window) stays
/// attached to the icon when its height changes, so sections can open and close and the panel can scroll.
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let popover = NSPopover()
    private var observers: Set<AnyCancellable> = []
    /// Closes the popover on clicks in other apps. `.transient` alone stops doing that after a menu
    /// inside the panel (the "+") has been used.
    private var outsideClicks: Any?

    override init() {
        super.init()
        let settings = AppSettings.shared, model = AppModel.shared
        let host = NSHostingController(rootView: PanelView(ui: PanelState.shared)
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
        // Only `enabled` (in settings), `tapActive`, `secureInputBlocking` and an available update change the icon.
        settings.objectWillChange
            .merge(with: model.$tapActive.map { _ in }, model.$secureInputBlocking.map { _ in },
                   UpdateChecker.shared.$available.map { _ in })
            .receive(on: RunLoop.main)   // both fire before the value changes
            .sink { [weak self] in self?.updateIcon() }
            .store(in: &observers)
    }

    private func updateIcon() {
        let model = AppModel.shared
        item.button?.image =
            if !model.tapActive {
                NSImage(systemSymbolName: "exclamationmark.shield", accessibilityDescription: "Cuttle needs Accessibility access")
            } else if model.secureInputBlocking {
                NSImage(systemSymbolName: "lock.shield", accessibilityDescription: "Secure Input is on; pastes aren't masked")
            } else {
                CuttleIcon.image(active: AppSettings.shared.enabled, dot: UpdateChecker.shared.available != nil)
            }
    }

    @objc private func toggle() {
        guard let button = item.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            PanelState.shared.screenHeight = button.window?.screen?.visibleFrame.height ?? 800
            // So the panel's text fields take typing.
            if #available(macOS 14, *) { NSApp.activate() } else { NSApp.activate(ignoringOtherApps: true) }
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
            outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                self?.popover.performClose(nil)
            }
        }
    }

    func popoverDidClose(_ notification: Notification) {
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
        PanelState.shared.reset()   // every opening starts with sections folded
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
    ]

    private var statusItem: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppModel.shared.start()
        UpdateChecker.shared.start()
        statusItem = StatusItemController()

        // Menu-bar-only apps have no Edit menu, so ⌘C/⌘V/⌘X/⌘A/⌘Z wouldn't reach text fields. Route them manually.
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
