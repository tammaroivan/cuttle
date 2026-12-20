import AppKit
import os

/// Reads the active tab URL of supported browsers via AppleScript (needs Automation permission).
///
/// Runs `osascript` in the background with a time limit: Cuttle's event tap lives on the main thread,
/// and an AppleScript call to a busy or hung browser can otherwise block for up to two minutes,
/// holding up every keystroke on the Mac. (NSAppleScript itself is documented as main-thread only.)
enum ContextDetector {
    private enum Flavour { case safari, chromium }

    private static let browsers: [String: Flavour] = [
        "com.apple.Safari": .safari,
        "com.apple.SafariTechnologyPreview": .safari,
        "com.google.Chrome": .chromium,
        "com.google.Chrome.beta": .chromium,
        "com.google.Chrome.canary": .chromium,
        "org.chromium.Chromium": .chromium,
        "com.brave.Browser": .chromium,
        "com.microsoft.edgemac": .chromium,
        "com.vivaldi.Vivaldi": .chromium,
        "company.thebrowser.Browser": .chromium, // Arc
        "com.ardia.browser": .chromium,
    ]

    /// Browsers with no way to read the tab address from outside (no AppleScript support).
    static let unreadableBrowsers: [String: String] = [
        "org.mozilla.firefox": "Firefox",
        "org.mozilla.firefoxdeveloperedition": "Firefox Developer Edition",
        "org.mozilla.nightly": "Firefox Nightly",
        "app.zen-browser.zen": "Zen",
        "io.gitlab.librewolf-community": "LibreWolf",
    ]

    /// Every browser Cuttle knows by bundle ID, readable or not.
    static var knownBrowsers: [String] { Array(browsers.keys) + Array(unreadableBrowsers.keys) }

    static func isSupportedBrowser(_ bundleID: String) -> Bool { flavour(of: bundleID) != nil }

    private static let probeLock = NSLock()
    private static var probed: [String: Flavour?] = [:]

    /// The known browsers, plus any other app whose AppleScript dictionary has Safari's
    /// "current tab" or Chromium's "active tab" (Chromium forks like Helium keep it).
    private static func flavour(of bundleID: String) -> Flavour? {
        if let known = browsers[bundleID] { return known }
        if unreadableBrowsers[bundleID] != nil || bundleID.isEmpty { return nil }
        probeLock.lock()
        defer { probeLock.unlock() }
        if let cached = probed[bundleID] { return cached }
        let found = probeScripting(bundleID)
        probed[bundleID] = found
        return found
    }

    /// Only apps registered to open web links are probed: terminals and editors have tabs too.
    private static func probeScripting(_ bundleID: String) -> Flavour? {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              let web = URL(string: "https://example.com"),
              NSWorkspace.shared.urlsForApplications(toOpen: web).contains(where: { Bundle(url: $0)?.bundleIdentifier == bundleID }),
              let info = Bundle(url: app)?.infoDictionary,
              info["NSAppleScriptEnabled"] as? Bool == true || info["NSAppleScriptEnabled"] as? String == "YES",
              let sdefName = info["OSAScriptingDefinition"] as? String else { return nil }
        let sdef = app.appendingPathComponent("Contents/Resources").appendingPathComponent(sdefName)
        guard let text = try? String(contentsOf: sdef, encoding: .utf8), text.contains("name=\"URL\"") else { return nil }
        if text.contains("name=\"active tab\"") { return .chromium }
        if text.contains("name=\"current tab\"") { return .safari }
        return nil
    }

    /// Calls `completion` on the main thread with the front tab's URL, or nil if it can't be read in time.
    static func currentURL(bundleID: String, timeout: TimeInterval = 1.5, completion: @escaping (String?) -> Void) {
        // The bundle ID goes into the script's text: only letters, digits, dots and hyphens.
        guard bundleID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }),
              let flavour = flavour(of: bundleID) else { return completion(nil) }
        let tab = flavour == .safari ? "current tab" : "active tab"
        let source = "tell application id \"\(bundleID)\" to return URL of \(tab) of front window"

        DispatchQueue.global(qos: .userInitiated).async {
            let url = run(source, timeout: timeout, bundleID: bundleID)
            DispatchQueue.main.async { completion(url) }
        }
    }

    private static func run(_ source: String, timeout: TimeInterval, bundleID: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", source]
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        do { try process.run() } catch {
            Logger.cuttle.error("osascript failed to start: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: deadline)
        process.waitUntilExit()
        deadline.cancel()

        guard process.terminationStatus == 0 else {
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            Logger.cuttle.notice("Couldn't read the tab URL from \(bundleID, privacy: .public): \(message, privacy: .public)")
            return nil
        }
        let url = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return url.isEmpty ? nil : url
    }
}

extension Logger {
    /// Cuttle's log. Never log clipboard contents.
    static let cuttle = Logger(subsystem: "com.ivantammaro.cuttle", category: "app")
}
