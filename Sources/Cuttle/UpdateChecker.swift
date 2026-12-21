import AppKit
import CuttleCore
import os

/// Once a day, asks GitHub whether a newer release exists. This is the only network request Cuttle
/// makes: it carries nothing about the user or the clipboard (only "Cuttle/<version>" as the
/// User-Agent), and turning off "Check for updates" stops it. With "Include nightly builds" on,
/// the same request also finds nightlies (see UpdateChoice for which one is offered).
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    struct Release: Equatable {
        /// "0.3.4", or "nightly 20261221" for a nightly.
        let version: String
        let page: URL
        let isNightly: Bool
    }

    /// A release newer than this build, if the last check found one.
    @Published private(set) var available: Release?

    static let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    private static let buildNumber = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    /// Nightly builds (.github/workflows/nightly.yml) set the build number to the date, "20261221.0300".
    static let nightlyTag = UpdateChoice.nightlyTag(build: buildNumber)
    static let nightlyBuild = nightlyTag.map { _ in buildNumber }
    /// "20261221", for showing next to the version.
    static let nightlyDate = nightlyBuild.map { String($0.prefix(8)) }
    static let releaseNotes = URL(string: "https://github.com/tammaroivan/cuttle/releases/tag/\(nightlyTag ?? "v\(currentVersion)")")!
    /// The cask this copy was installed with ("cuttle" or "cuttle@nightly"), if any: updates should then
    /// go through brew to keep its records right.
    let homebrewCask: String? = ["cuttle@nightly", "cuttle"].first { cask in
        ["/opt/homebrew/Caskroom/", "/usr/local/Caskroom/"].contains { FileManager.default.fileExists(atPath: $0 + cask) }
    }

    /// The command that installs `release`, when the cask this copy came from carries it: releases come
    /// through `cuttle`, nightlies through `cuttle@nightly`. `brew update` first: brew refreshes taps only
    /// about once a day on its own, so without it `brew upgrade` can still think nothing is newer.
    func brewCommand(for release: Release) -> String? {
        guard let cask = homebrewCask, (cask == "cuttle@nightly") == release.isNightly else { return nil }
        return "brew update && brew upgrade --cask \(cask)"
    }

    /// The newest releases and nightlies (nightlies keep only five, so 30 always reaches the latest release).
    private static let endpoint = URL(string: "https://api.github.com/repos/tammaroivan/cuttle/releases?per_page=30")!
    private static let pagePrefix = "https://github.com/tammaroivan/cuttle/releases/"
    private static let interval: TimeInterval = 24 * 60 * 60
    /// What the last check found, and for which build and setting, so an update or a toggle rechecks.
    private enum Key {
        static let lastCheck = "updateLastCheck", tag = "updateOfferTag", page = "updateOfferPage", checkedFor = "updateCheckedFor"
    }
    private static var checkedFor: String {
        "\(currentVersion)+\(buildNumber)" + (AppSettings.shared.includeNightlies ? "+nightlies" : "")
    }

    private let defaults = UserDefaults.standard
    private let session = URLSession(configuration: .ephemeral)   // no cookies or cache on disk
    private var timer: Timer?
    private var checking = false

    func start() {
        guard timer == nil else { return }
        for old in ["updateLatestVersion", "updateLatestPage"] { defaults.removeObject(forKey: old) }
        restoreLastResult()
        checkIfDue()
        // Hourly wake-ups catch a Mac that slept through the daily check; the check itself runs once a day.
        let timer = Timer(timeInterval: 60 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        timer.tolerance = 5 * 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Runs a check if the setting is on and the last successful one was over a day ago, was for
    /// another build or setting, or `force`.
    func checkIfDue(force: Bool = false) {
        guard AppSettings.shared.checkForUpdates else {
            available = nil
            return
        }
        let last = defaults.object(forKey: Key.lastCheck) as? Date ?? .distantPast
        let stale = defaults.string(forKey: Key.checkedFor) != Self.checkedFor
        guard force || stale || Date().timeIntervalSince(last) >= Self.interval, !checking else {
            restoreLastResult()
            return
        }
        checking = true
        Task {
            defer { checking = false }
            do {
                var request = URLRequest(url: Self.endpoint, timeoutInterval: 20)
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                request.setValue("Cuttle/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await session.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { return }
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let releases = try decoder.decode([GitHubRelease].self, from: data)
                    .filter { !$0.draft && $0.publishedAt != nil && $0.htmlURL.absoluteString.hasPrefix(Self.pagePrefix) }
                    .map { UpdateChoice.Release(tag: $0.tagName, page: $0.htmlURL, prerelease: $0.prerelease, published: $0.publishedAt!) }
                let offer = UpdateChoice.pick(from: releases, version: Self.currentVersion, nightlyBuild: Self.nightlyBuild,
                                              includeNightlies: AppSettings.shared.includeNightlies)
                defaults.set(Date(), forKey: Key.lastCheck)
                defaults.set(Self.checkedFor, forKey: Key.checkedFor)
                defaults.set(offer?.tag, forKey: Key.tag)
                defaults.set(offer?.page.absoluteString, forKey: Key.page)
                restoreLastResult()
            } catch {
                Logger.cuttle.info("Update check failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Shows what the last check offered, if it was for this build and setting.
    private func restoreLastResult() {
        var release: Release?
        if AppSettings.shared.checkForUpdates,
           defaults.string(forKey: Key.checkedFor) == Self.checkedFor,
           let tag = defaults.string(forKey: Key.tag),
           let page = defaults.string(forKey: Key.page).flatMap(URL.init(string:)),
           // Only ever open this project's release pages, whatever the response said.
           page.absoluteString.hasPrefix(Self.pagePrefix) {
            if let build = UpdateChoice.nightlyBuild(tag: tag) {
                release = Release(version: "nightly \(build.prefix(8))", page: page, isNightly: true)
            } else if tag.hasPrefix("v") {
                release = Release(version: String(tag.dropFirst()), page: page, isNightly: false)
            }
        }
        if available != release { available = release }
    }

    private struct GitHubRelease: Decodable {
        let tagName: String
        let htmlURL: URL
        let draft: Bool
        let prerelease: Bool
        let publishedAt: Date?

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name", htmlURL = "html_url", draft, prerelease, publishedAt = "published_at"
        }
    }
}
