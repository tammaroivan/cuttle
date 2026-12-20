import AppKit
import os

/// Once a day, asks GitHub whether a newer release exists. This is the only network request Cuttle
/// makes: it carries nothing about the user or the clipboard (only "Cuttle/<version>" as the
/// User-Agent), and turning off "Check for updates" stops it.
@MainActor
final class UpdateChecker: ObservableObject {
    static let shared = UpdateChecker()

    struct Release: Equatable {
        let version: String
        let page: URL
    }

    /// A release newer than this build, if the last check found one.
    @Published private(set) var available: Release?

    static let currentVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    /// Nightly builds (.github/workflows/nightly.yml) set the build number to the date, "20261221.0300".
    static let nightlyBuild: String? = {
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.count >= 8 && build.contains(".") ? String(build.prefix(8)) : nil
    }()
    static let releaseNotes = URL(string: "https://github.com/tammaroivan/cuttle/releases/tag/v\(currentVersion)")!
    /// Installed with `brew install --cask`, so updates should go through brew to keep its records right.
    let installedWithHomebrew = ["/opt/homebrew/Caskroom/cuttle", "/usr/local/Caskroom/cuttle"]
        .contains { FileManager.default.fileExists(atPath: $0) }
    /// `brew update` first: brew refreshes taps only about once a day on its own, so without it
    /// `brew upgrade` can still think the installed version is the latest.
    static let brewCommand = "brew update && brew upgrade --cask cuttle"

    private static let endpoint = URL(string: "https://api.github.com/repos/tammaroivan/cuttle/releases/latest")!
    private static let interval: TimeInterval = 24 * 60 * 60
    private enum Key {
        static let lastCheck = "updateLastCheck", version = "updateLatestVersion", page = "updateLatestPage"
    }

    private let defaults = UserDefaults.standard
    private let session = URLSession(configuration: .ephemeral)   // no cookies or cache on disk
    private var timer: Timer?
    private var checking = false

    func start() {
        guard timer == nil else { return }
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

    /// Runs a check if the setting is on and the last successful one was over a day ago (or `force`).
    func checkIfDue(force: Bool = false) {
        guard AppSettings.shared.checkForUpdates else {
            available = nil
            return
        }
        let last = defaults.object(forKey: Key.lastCheck) as? Date ?? .distantPast
        guard force || Date().timeIntervalSince(last) >= Self.interval, !checking else {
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
                let release = try JSONDecoder().decode(GitHubRelease.self, from: data)
                defaults.set(Date(), forKey: Key.lastCheck)
                defaults.set(release.version, forKey: Key.version)
                defaults.set(release.htmlURL.absoluteString, forKey: Key.page)
                restoreLastResult()
            } catch {
                Logger.cuttle.info("Update check failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Shows the newest release seen so far, if it's newer than this build.
    private func restoreLastResult() {
        guard AppSettings.shared.checkForUpdates,
              let version = defaults.string(forKey: Key.version),
              let page = defaults.string(forKey: Key.page).flatMap(URL.init(string:)),
              // Only ever open this project's release pages, whatever the response said.
              page.absoluteString.hasPrefix("https://github.com/tammaroivan/cuttle/releases/"),
              Self.isVersion(version, newerThan: Self.currentVersion) else {
            if available != nil { available = nil }
            return
        }
        let release = Release(version: version, page: page)
        if available != release { available = release }
    }

    /// Compares dotted version numbers: "0.10.0" is newer than "0.9.3".
    static func isVersion(_ a: String, newerThan b: String) -> Bool {
        let parse = { (s: String) in s.split(separator: ".").map { Int($0) ?? 0 } }
        let x = parse(a), y = parse(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    private struct GitHubRelease: Decodable {
        let tagName: String
        let htmlURL: URL
        var version: String { tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName }

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name", htmlURL = "html_url"
        }
    }
}
