import AppKit

/// The app or browser tab in front, as far as masking is concerned.
struct FrontmostPlace: Equatable {
    enum Kind: Equatable {
        case app
        case site(host: String, url: String)
        /// A browser whose tab address can't be read (no AppleScript, or no Automation access).
        case unreadableTab
    }

    let bundleID: String
    let appName: String
    let kind: Kind

    /// "claude.ai", "Slack", or the browser's name for a tab that can't be read.
    var name: String {
        if case .site(let host, _) = kind { return host }
        return appName
    }
}

/// What a ⌘V would do right now.
enum Protection: Equatable {
    case masking
    /// A browser set to mask all websites (it's in the app list), whatever the tab.
    case allWebsites
    case notInList
    case unreadable(maskAnyway: Bool)
    case paused(until: Date)

    var masks: Bool { self == .masking || self == .allWebsites || self == .unreadable(maskAnyway: true) }
}

/// Keeps track of the frontmost place for the menu bar icon and the popover header. Updated when apps
/// switch (AppModel calls `refresh`), when the popover opens and, while a browser is in front, every few seconds (tabs change
/// without telling anyone). Pastes don't rely on it: they check again themselves.
@MainActor
final class FrontmostTracker: ObservableObject {
    static let shared = FrontmostTracker()

    @Published private(set) var place: FrontmostPlace?
    private var pollTimer: Timer?
    private var generation = 0

    func protection() -> Protection { protection(settings: .shared) }

    func protection(settings: AppSettings) -> Protection {
        if let until = settings.pausedUntil { return .paused(until: until) }
        guard let place else { return .notInList }
        switch place.kind {
        case .app:
            return settings.targetApps.contains(place.bundleID) ? .masking : .notInList
        case .site(_, let url):
            if settings.targetApps.contains(place.bundleID) { return .allWebsites }
            return settings.matchesURL(url) ? .masking : .notInList
        case .unreadableTab:
            if settings.targetApps.contains(place.bundleID) { return .allWebsites }
            if settings.urlPatterns.isEmpty { return .notInList }
            // A supported browser whose lookup failed follows the setting; Firefox and co. paste normally.
            let maskAnyway = ContextDetector.isSupportedBrowser(place.bundleID) && settings.maskWhenURLUnknown
            return .unreadable(maskAnyway: maskAnyway)
        }
    }

    /// Re-reads the frontmost app (the last one that isn't Cuttle) and, for a browser, its tab.
    func refresh() {
        guard let app = AppModel.shared.lastExternalApp, let id = app.bundleIdentifier else {
            place = nil
            return
        }
        let name = app.localizedName ?? id
        generation += 1
        let current = generation
        if ContextDetector.isSupportedBrowser(id) {
            ContextDetector.currentURL(bundleID: id) { [weak self] url in
                guard let self, current == self.generation else { return }
                let host = url.flatMap { URL(string: $0)?.host }.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
                let kind: FrontmostPlace.Kind = if let url, let host { .site(host: host, url: url) } else { .unreadableTab }
                self.set(FrontmostPlace(bundleID: id, appName: name, kind: kind))
            }
        } else {
            set(FrontmostPlace(bundleID: id, appName: name,
                               kind: ContextDetector.isUnreadableBrowser(id) ? .unreadableTab : .app))
        }
        updatePolling(browserInFront: ContextDetector.isSupportedBrowser(id))
    }

    private func set(_ new: FrontmostPlace) {
        if place != new { place = new }
    }

    private func updatePolling(browserInFront: Bool) {
        let wanted = browserInFront && !AppSettings.shared.urlPatterns.isEmpty
        if wanted, pollTimer == nil {
            let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
            t.tolerance = 1
            RunLoop.main.add(t, forMode: .common)
            pollTimer = t
        } else if !wanted {
            pollTimer?.invalidate()
            pollTimer = nil
        }
    }
}
