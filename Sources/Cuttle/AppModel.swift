import AppKit
import Carbon.HIToolbox
import os
import CuttleCore
import NaturalLanguage
import ServiceManagement

/// "1 value", "3 values"
func plural(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }

@MainActor
final class AppModel: ObservableObject {
    static let shared = AppModel()

    let settings = AppSettings.shared
    let vault = Vault()
    /// The on-device name model (macOS 14+; about 1.5 MB, on top of the BERT embedding macOS ships),
    /// run when text is copied so ⌘V doesn't wait for it. Nil, or nil answers, mean NLTagger does names.
    let entities: EntityCache? = AppModel.loadNameModel()
    lazy var masker = Masker(vault: vault) { [settings, entities] in
        var options = settings.maskOptions
        options.detector.entityFinder = entities
        return options
    }

    /// How names are found right now, for Settings → Masking.
    enum NameDetection {
        case loading, model, downloading
        /// NLTagger: macOS 13, or the model can't run here.
        case basic
    }
    @Published private(set) var nameDetection: NameDetection = AppModel.hasNameModel ? .loading : .basic

    private static var hasNameModel: Bool {
        guard #available(macOS 14, *) else { return false }
        return Bundle.main.url(forResource: "NameTagger", withExtension: "mlmodelc") != nil
    }

    nonisolated private static func report(_ state: NameDetection) {
        DispatchQueue.main.async { MainActor.assumeIsolated { AppModel.shared.nameDetection = state } }
    }

    private static func loadNameModel() -> EntityCache? {
        DispatchQueue.global(qos: .utility).async { PIIDetector.warmUp() }
        guard #available(macOS 14, *),
              let url = Bundle.main.url(forResource: "NameTagger", withExtension: "mlmodelc") else { return nil }
        return EntityCache(loading: {
            do {
                let model = try NameModel(contentsOf: url)
                // Loading the embedding takes ~200 ms: do it now, not on the first paste.
                if model.warmUp() {
                    Logger.cuttle.info("Name model ready")
                    report(.model)
                } else if let embedding = NLContextualEmbedding(script: .latin), !embedding.hasAvailableAssets {
                    // The model sits on macOS's multilingual BERT embedding. Most Macs have it; if this one
                    // doesn't, macOS downloads it in the background and NLTagger finds names until then.
                    Logger.cuttle.info("Name model waiting for the BERT embedding download; using NLTagger meanwhile")
                    report(.downloading)
                    embedding.requestAssets { result, _ in
                        if result == .available, model.warmUp() {
                            Logger.cuttle.info("Name model ready (embedding downloaded)")
                            report(.model)
                        } else {
                            report(.basic)
                        }
                    }
                } else {
                    Logger.cuttle.info("Name model can't run; using NLTagger")
                    report(.basic)
                }
                return model
            } catch {
                Logger.cuttle.error("Name model failed to load: \(error.localizedDescription, privacy: .public)")
                report(.basic)
                return nil
            }
        })
    }

    /// The ⌘V tap is running, which means Accessibility access is granted.
    @Published var tapActive = false
    /// Another app has Secure Input on while a target is in front, so the tap can't see ⌘V.
    @Published var secureInputBlocking = false
    /// The last app in front that isn't Cuttle: what the popover is about.
    @Published var lastExternalApp: NSRunningApplication?

    /// When the vault got its first value since it was last cleared, and when it was last used.
    private var vaultStarted: Date?
    private var vaultLastUsed: Date?
    private var healthTimer: Timer?
    private var healthTicks = 0

    func start() {
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.bundleIdentifier != Bundle.main.bundleIdentifier else { return }
            MainActor.assumeIsolated {   // queue: .main
                self?.lastExternalApp = app
                FrontmostTracker.shared.refresh()
            }
        }
        if let front = NSWorkspace.shared.frontmostApplication, front.bundleIdentifier != Bundle.main.bundleIdentifier {
            lastExternalApp = front
        }
        FrontmostTracker.shared.refresh()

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

        // A pause that has run out ends quietly; clearing it refreshes the icon.
        if settings.pausedUntilStamp > 0, !settings.isPaused { settings.pausedUntil = nil }
        if healthTicks % 30 == 0 { forgetIfDue() }
    }

    // MARK: Pause

    enum PauseLength: CaseIterable {
        case fifteenMinutes, hour, untilTomorrow
        var title: String {
            switch self {
            case .fifteenMinutes: "For 15 minutes"
            case .hour: "For 1 hour"
            case .untilTomorrow: "Until tomorrow"
            }
        }
    }

    func pause(_ length: PauseLength) {
        let now = Date()
        settings.pausedUntil = switch length {
        case .fifteenMinutes: now.addingTimeInterval(15 * 60)
        case .hour: now.addingTimeInterval(60 * 60)
        case .untilTomorrow: Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now))
        }
        entities?.clear()
    }

    func resume() {
        settings.pausedUntil = nil
    }

    // MARK: Vault

    /// Called after each masked paste, for the forget policy.
    func didUseVault() {
        let now = Date()
        if vaultStarted == nil { vaultStarted = now }
        vaultLastUsed = now
    }

    /// Clears the placeholder map when the forget policy says so. Quitting always does.
    private func forgetIfDue() {
        guard vault.count > 0, let started = vaultStarted, let used = vaultLastUsed else { return }
        let now = Date()
        let due = switch settings.forgetPolicy {
        case .afterHour: now.timeIntervalSince(used) >= 60 * 60
        case .endOfDay: !Calendar.current.isDate(started, inSameDayAs: now)
        case .onQuit: false
        }
        guard due else { return }
        vault.reset()
        entities?.clear()
        PasteInterceptor.shared.forgetLastPaste()
        vaultStarted = nil
        vaultLastUsed = nil
    }

    // MARK: Menu actions

    func unmaskClipboard() {
        guard let text = NSPasteboard.general.string(forType: .string) else { return }
        let (unmasked, n) = vault.unmask(text)
        guard n > 0 else {
            return Banner.shared.showMessage("No placeholders on the clipboard", symbol: "clipboard")
        }
        ClipboardWatcher.shared.write(unmasked)
        Banner.shared.showMessage("Unmasked \(plural(n, "value")) on the clipboard", symbol: "checkmark")
    }

    func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: Settings helpers

    /// Adds or removes the frontmost place (the popover's switch).
    func setMasking(_ on: Bool, for place: FrontmostPlace) {
        switch place.kind {
        case .app where on && ContextDetector.isSupportedBrowser(place.bundleID):
            addBrowser(bundleID: place.bundleID)   // a browser not added yet: listed websites
        case .app:
            if on { settings.addLine(place.bundleID, to: \.targetAppsText) }
            else { settings.removeLine(place.bundleID, from: \.targetAppsText) }
        case .site(let host, let url):
            if on { settings.addSite(host) } else { settings.removeSites(matching: url) }
        case .unreadableTab:
            break
        }
    }

    /// Adds an app chosen in Settings (from the running apps or an .app bundle).
    func addApp(bundleID: String) {
        settings.addLine(bundleID, to: \.targetAppsText)
        FrontmostTracker.shared.refresh()
    }

    /// Adds a browser chosen in Settings. Browsers that can report the open site mask the listed
    /// websites; the others can only mask every paste, so they go in the app list.
    func addBrowser(bundleID: String) {
        setBrowser(bundleID: bundleID, allWebsites: !ContextDetector.isSupportedBrowser(bundleID))
    }

    /// Puts a browser in exactly one list: the app list (every website) or the browser list (listed websites).
    func setBrowser(bundleID: String, allWebsites: Bool) {
        settings.removeLine(bundleID, from: allWebsites ? \.targetBrowsersText : \.targetAppsText)
        settings.addLine(bundleID, to: allWebsites ? \.targetAppsText : \.targetBrowsersText)
        FrontmostTracker.shared.refresh()
    }

    func removeBrowser(bundleID: String) {
        settings.removeLine(bundleID, from: \.targetBrowsersText)
        settings.removeLine(bundleID, from: \.targetAppsText)
        FrontmostTracker.shared.refresh()
    }

    /// Asks each running added browser for its tab URL, which also triggers macOS's Automation prompt.
    func requestBrowserAccess(done: @escaping (String) -> Void) {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
            .filter(settings.targetBrowsers.contains).sorted()
        guard !running.isEmpty else { return done("Add your browsers under Apps & Sites and open them, then check again.") }
        var lines: [String: String] = [:]
        let group = DispatchGroup()
        for id in running {
            group.enter()
            ContextDetector.currentURL(bundleID: id) { [weak self] url in
                let name = self?.appInfo(id).name ?? id
                lines[id] = url != nil ? "\(name): can read tabs" : "\(name): no access, or no window open"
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

    /// Every installed browser: the known ones plus any app registered to open web links. Offered
    /// by the Browsers section's Add menu; a browser masks nothing until it's added.
    /// Ones Cuttle can read tabs from come first, then by name.
    var installedBrowsers: [String] {
        if let cachedBrowsers { return cachedBrowsers }
        var ids = Set<String>()
        if let probe = URL(string: "https://example.com") {
            for url in NSWorkspace.shared.urlsForApplications(toOpen: probe) where !Self.opensWebPagesOnTheSide(url) {
                if let id = Bundle(url: url)?.bundleIdentifier { ids.insert(id) }
            }
        }
        for id in ContextDetector.knownBrowsers where NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) != nil {
            ids.insert(id)
        }
        ids.remove(Bundle.main.bundleIdentifier ?? "")
        let sorted = ids.filter { appInfo($0).icon != nil }.sorted { a, b in
            let ra = ContextDetector.isSupportedBrowser(a), rb = ContextDetector.isSupportedBrowser(b)
            if ra != rb { return ra }
            return appInfo(a).name.localizedCaseInsensitiveCompare(appInfo(b).name) == .orderedAscending
        }
        cachedBrowsers = sorted
        return sorted
    }

    /// Apps that take web links but rank themselves only an "Alternate" viewer of web pages
    /// (editors and other apps with a built-in preview), not browsers.
    private static func opensWebPagesOnTheSide(_ app: URL) -> Bool {
        let types = Bundle(url: app)?.infoDictionary?["CFBundleDocumentTypes"] as? [[String: Any]] ?? []
        return types.contains { type in
            (type["LSItemContentTypes"] as? [String] ?? []).contains("public.html")
                && type["LSHandlerRank"] as? String == "Alternate"
        }
    }

    /// Cleared when Settings opens, to pick up browsers installed since.
    var cachedBrowsers: [String]?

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
