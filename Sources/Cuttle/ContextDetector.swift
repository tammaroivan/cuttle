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

    static func isSupportedBrowser(_ bundleID: String) -> Bool { browsers[bundleID] != nil }
    static func isUnreadableBrowser(_ bundleID: String) -> Bool { unreadableBrowsers[bundleID] != nil }

    /// Calls `completion` on the main thread with the front tab's URL, or nil if it can't be read in time.
    static func currentURL(bundleID: String, timeout: TimeInterval = 1.5, completion: @escaping (String?) -> Void) {
        guard let flavour = browsers[bundleID] else { return completion(nil) }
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
