import AppKit
import Carbon.HIToolbox
import os
import CuttleCore
import ServiceManagement

/// "1 value", "3 values"
func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let settings = AppSettings.shared
    let vault = Vault()
    lazy var masker = Masker(vault: vault) { [settings] in settings.maskOptions }

    /// The ⌘V tap is running, which means Accessibility access is granted.
    @Published var tapActive = false
    /// Another app has Secure Input on while a target is in front, so the tap can't see ⌘V.
    @Published var secureInputBlocking = false
    /// Status line under the title. Every vault change also sets this, so the panel refreshes `vaultCount` too.
    @Published var lastResult = "Nothing masked yet"
    var vaultCount: Int { vault.count }
    @Published var lastExternalApp: NSRunningApplication?

    private var healthTimer: Timer?
    private var healthTicks = 0

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
            MainActor.assumeIsolated { self?.lastExternalApp = app }   // queue: .main
        }
        if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier != Bundle.main.bundleIdentifier {
            lastExternalApp = front
        }

        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        checkHealth()
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkHealth() }
        }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
        healthTimer = timer
        ClipboardWatcher.shared.start()
    }

    /// Every 2 s: start the tap once Accessibility is granted, drop it if access is revoked,
    /// and notice Secure Input (password fields, some terminals), which hides keystrokes from taps.
    private func checkHealth() {
        let interceptor = PasteInterceptor.shared
        healthTicks += 1
        if interceptor.isRunning {
            // Creating a test tap every 10 s catches a revoke that AXIsProcessTrusted() may not report yet.
            if !interceptor.isHealthy(probe: healthTicks % 5 == 0) {
                interceptor.stop()
                Logger.cuttle.notice("Accessibility access lost; waiting for it to be granted again")
            }
        } else {
            _ = interceptor.start()
        }
        if tapActive != interceptor.isRunning { tapActive = interceptor.isRunning }

        let blocked = IsSecureEventInputEnabled() && MaskingContext.frontmostCandidate() != nil
        if secureInputBlocking != blocked { secureInputBlocking = blocked }
    }

    func didMask(_ result: MaskResult, in location: String) {
        note("Last: \(result.summary) → \(location)")
        guard settings.showToast else { return }
        let shortcut = settings.rawPasteShortcut ? "  ·  ⌥⌘V pastes original" : ""
        Toast.shared.show(title: "Masked \(result.summary)", detail: "in \(location)\(shortcut)", actionTitle: "Undo") {
            PasteInterceptor.shared.undoLastPaste()
        }
    }

    func note(_ message: String) {
        lastResult = message
    }

    // MARK: Menu actions

    func unmaskClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        let (unmasked, n) = vault.unmask(text)
        ClipboardWatcher.shared.write(unmasked)
        note(n == 0 ? "No placeholders on the clipboard" : "Clipboard: unmasked \(plural(n, "value"))")
    }

    func resetVault() {
        vault.reset()
        note("Forgot all placeholders")
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Settings helpers

    func addLastAppAsTarget() {
        guard let id = lastExternalApp?.bundleIdentifier else { return }
        settings.addLine(id, to: \.targetAppsText)
    }

    /// Reports back through `done` (on the main thread) for the panel's status line.
    func addCurrentTabDomain(done: @escaping (String) -> Void) {
        guard let id = lastExternalApp?.bundleIdentifier, ContextDetector.isSupportedBrowser(id) else {
            return done("Switch to a tab in a supported browser first, then come back here.")
        }
        ContextDetector.currentURL(bundleID: id) { [settings] url in
            if let url, let host = settings.addSite(url) {
                done("Added \(host)")
            } else {
                done("Couldn't read the tab URL. Check System Settings → Privacy & Security → Automation.")
            }
        }
    }

    /// Asks each running supported browser for its tab URL, which also triggers macOS's Automation prompt.
    func requestBrowserAccess(done: @escaping (String) -> Void) {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            .filter(ContextDetector.isSupportedBrowser).sorted()
        guard !running.isEmpty else { return done("Open the browser(s) you use first.") }
        var lines: [String: String] = [:]
        let group = DispatchGroup()
        for id in running {
            group.enter()
            ContextDetector.currentURL(bundleID: id) { url in
                lines[id] = "\(id): \(url != nil ? "✓ access granted" : "✗ no access (or no window open)")"
                group.leave()
            }
        }
        group.notify(queue: .main) { done(running.compactMap { lines[$0] }.joined(separator: "\n")) }
    }

    struct AppInfo {
        let name: String
        let icon: NSImage?
    }

    private var appInfoCache: [String: AppInfo] = [:]

    func appInfo(_ bundleID: String) -> AppInfo {
        if let cached = appInfoCache[bundleID] { return cached }
        var info = AppInfo(name: bundleID, icon: nil)
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let name = FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
            info = AppInfo(name: name, icon: NSWorkspace.shared.icon(forFile: url.path))
        }
        appInfoCache[bundleID] = info
        return info
    }

    var lastAppIsBrowser: Bool {
        lastExternalApp?.bundleIdentifier.map(ContextDetector.isSupportedBrowser) ?? false
    }

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch {
                Logger.cuttle.error("Launch at login failed: \(error.localizedDescription, privacy: .public)")
            }
            objectWillChange.send()
        }
    }
}
