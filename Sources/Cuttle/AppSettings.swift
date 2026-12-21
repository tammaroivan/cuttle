import CuttleCore
import Combine
import Foundation

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    /// Masking is paused until this time (seconds since 1970); 0 when not paused.
    @Stored("pausedUntil") var pausedUntilStamp: Double = 0
    @Stored("restoreClipboard") var restoreClipboard = true
    @Stored("maskWhenURLUnknown") var maskWhenURLUnknown = true
    @Stored("keepEmailDomain") var keepEmailDomain = false
    /// Mask values by their key/header/URL position (JSON, logfmt, .env, DSNs, Authorization…).
    @Stored("fieldMasking") var fieldMasking = true
    /// ⌥⌘V pastes the clipboard as-is, once.
    @Stored("rawPasteShortcut") var rawPasteShortcut = true
    /// ⌥⌘M adds the selected text to Always mask.
    @Stored("alwaysMaskShortcut") var alwaysMaskShortcut = true
    /// When the placeholder ↔ value map is cleared (ForgetPolicy raw value).
    @Stored("forgetPolicy") var forgetPolicyRaw = ForgetPolicy.endOfDay.rawValue
    /// Masked pastes so far, for the ⌥⌘M hint in the banner (shown for the first few).
    @Stored("pasteCount") var pasteCount = 0
    /// Copying text with [NAME_1]-style tokens out of a target app puts the real values back.
    @Stored("unmaskOnCopy") var unmaskOnCopy = true
    /// Asks GitHub once a day whether a newer release exists (UpdateChecker). Cuttle's only network request.
    @Stored("checkForUpdates") var checkForUpdates = true
    /// The update check also offers nightly pre-releases built after this build.
    @Stored("includeNightlies") var includeNightlies = false

    // Lists: one entry per line (see `lines`).
    @Stored("targetApps") var targetAppsText = "# ChatGPT and Claude desktop apps\ncom.openai.chat\ncom.anthropic.claudefordesktop"
    /// Browsers that mask the listed websites. A browser set to mask every website is in `targetApps` instead.
    @Stored("targetBrowsers") var targetBrowsersText = ""
    @Stored("urlPatterns") var urlPatternsText = "chatgpt.com\nclaude.ai\ngemini.google.com"
    @Stored("customTerms") var customTermsText = ""
    @Stored("ignoreTerms") var ignoreTermsText = ""

    @Published var enabledKinds: Set<PIIKind> {
        didSet { UserDefaults.standard.set(enabledKinds.map(\.rawValue), forKey: "enabledKinds") }
    }
    /// Parts of enabled kinds left alone (Masking → the checkboxes under a kind). None by default.
    @Published var excludedSubtypes: Set<PIISubtype> {
        didSet { UserDefaults.standard.set(excludedSubtypes.map(\.rawValue), forKey: "excludedSubtypes") }
    }

    private init() {
        let d = UserDefaults.standard
        // 0.2.x had an on/off switch. Off carries over as paused until switched back on.
        if d.object(forKey: "enabled") as? Bool == false, d.object(forKey: "pausedUntil") == nil {
            d.set(Date.distantFuture.timeIntervalSince1970, forKey: "pausedUntil")
        }
        d.removeObject(forKey: "enabled")
        d.removeObject(forKey: "showToast")
        excludedSubtypes = Set((d.stringArray(forKey: "excludedSubtypes") ?? []).compactMap(PIISubtype.init(rawValue:)))
        let saved = d.stringArray(forKey: "enabledKinds").map { Set($0.compactMap(PIIKind.init(rawValue:))) }
        enabledKinds = saved ?? PIIKind.defaultEnabled
        // Kinds that didn't exist when the user last saved their choices start enabled.
        let known = Set(d.stringArray(forKey: "knownKinds") ?? ["NAME", "EMAIL", "PHONE", "ADDRESS", "CARD", "ID", "IP", "SECRET", "ORG", "PLACE", "TERM"])
        enabledKinds.formUnion(PIIKind.defaultEnabled.filter { !known.contains($0.rawValue) })
        d.set(enabledKinds.map(\.rawValue), forKey: "enabledKinds")   // didSet doesn't run in init
        d.set(PIIKind.allCases.map(\.rawValue), forKey: "knownKinds")
    }

    var pausedUntil: Date? {
        get {
            let date = Date(timeIntervalSince1970: pausedUntilStamp)
            return pausedUntilStamp > 0 && date > Date() ? date : nil
        }
        set { pausedUntilStamp = newValue?.timeIntervalSince1970 ?? 0 }
    }

    var isPaused: Bool { pausedUntil != nil }

    var forgetPolicy: ForgetPolicy {
        get { ForgetPolicy(rawValue: forgetPolicyRaw) ?? .endOfDay }
        set { forgetPolicyRaw = newValue.rawValue }
    }

    var maskOptions: MaskOptions {
        var detector = DetectorConfig(kinds: enabledKinds, customTerms: customTerms, ignoreTerms: ignoreTerms, fieldMasking: fieldMasking)
        detector.excluded = excludedSubtypes
        return MaskOptions(detector: detector, keepEmailDomain: keepEmailDomain)
    }

    var targetApps: [String] { Self.lines(targetAppsText) }
    var targetBrowsers: [String] { Self.lines(targetBrowsersText) }
    /// In either list: an app, or a browser added in Settings.
    func isListed(_ bundleID: String) -> Bool { targetApps.contains(bundleID) || targetBrowsers.contains(bundleID) }
    var urlPatterns: [String] { Self.lines(urlPatternsText).map { $0.lowercased() } }
    var customTerms: [String] { Self.lines(customTermsText) }
    var ignoreTerms: [String] { Self.lines(ignoreTermsText) }

    func matchesURL(_ url: String) -> Bool {
        let u = url.lowercased()
        return urlPatterns.contains { u.contains($0) }
    }

    /// Takes every pattern that matches `url` off the list.
    func removeSites(matching url: String) {
        let u = url.lowercased()
        for pattern in urlPatterns where u.contains(pattern) { removeLine(pattern, from: \.urlPatternsText) }
    }

    /// Adds a site from a bare host or a pasted URL ("https://Claude.ai/chat" -> "claude.ai"). Returns what was added.
    @discardableResult
    func addSite(_ raw: String) -> String? {
        var site = raw.trimmingCharacters(in: .whitespaces).lowercased()
        if let host = URL(string: site)?.host { site = host }
        guard !site.isEmpty else { return nil }
        addLine(site, to: \.urlPatternsText)
        return site
    }

    func addLine(_ line: String, to keyPath: ReferenceWritableKeyPath<AppSettings, String>) {
        let current = self[keyPath: keyPath]
        guard !Self.lines(current).contains(line) else { return }
        self[keyPath: keyPath] = current.isEmpty || current.hasSuffix("\n") ? current + line : current + "\n" + line
    }

    func removeLine(_ line: String, from keyPath: ReferenceWritableKeyPath<AppSettings, String>) {
        let target = line.lowercased()
        self[keyPath: keyPath] = self[keyPath: keyPath]
            .split(whereSeparator: \.isNewline)
            .filter { $0.trimmingCharacters(in: .whitespaces).lowercased() != target }
            .joined(separator: "\n")
    }

    /// One entry per line; blank lines and lines starting with # are ignored.
    static func lines(_ s: String) -> [String] {
        s.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }
}

enum ForgetPolicy: String, CaseIterable, Identifiable {
    case afterHour, endOfDay, onQuit
    var id: String { rawValue }
    var title: String {
        switch self {
        case .afterHour: "After 1 hour"
        case .endOfDay: "At end of day"
        case .onQuit: "When Cuttle quits"
        }
    }
}

/// A setting kept in UserDefaults under `key`. Changing it refreshes SwiftUI views observing the owner.
@propertyWrapper
struct Stored<Value> {
    let key: String
    let defaultValue: Value

    init(wrappedValue: Value, _ key: String) {
        self.key = key
        defaultValue = wrappedValue
    }

    static subscript<Owner: ObservableObject>(
        _enclosingInstance settings: Owner,
        wrapped _: ReferenceWritableKeyPath<Owner, Value>,
        storage storage: ReferenceWritableKeyPath<Owner, Self>
    ) -> Value where Owner.ObjectWillChangePublisher == ObservableObjectPublisher {
        get {
            let s = settings[keyPath: storage]
            return UserDefaults.standard.object(forKey: s.key) as? Value ?? s.defaultValue
        }
        set {
            settings.objectWillChange.send()
            UserDefaults.standard.set(newValue, forKey: settings[keyPath: storage].key)
        }
    }

    @available(*, unavailable, message: "Only usable inside an ObservableObject class")
    var wrappedValue: Value {
        get { fatalError() }
        set { fatalError() }
    }
}
