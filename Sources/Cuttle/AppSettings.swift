import CuttleCore
import Combine
import Foundation

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    @Stored("enabled") var enabled = true
    @Stored("restoreClipboard") var restoreClipboard = true
    @Stored("maskWhenURLUnknown") var maskWhenURLUnknown = true
    @Stored("keepEmailDomain") var keepEmailDomain = false
    /// Mask values by their key/header/URL position (JSON, logfmt, .env, DSNs, Authorization…).
    @Stored("fieldMasking") var fieldMasking = true
    /// Toast at the top centre of the screen after masking, with Undo.
    @Stored("showToast") var showToast = true
    /// ⌥⌘V pastes the clipboard as-is, once.
    @Stored("rawPasteShortcut") var rawPasteShortcut = true
    /// Copying text with [NAME_1]-style tokens out of a target app puts the real values back.
    @Stored("unmaskOnCopy") var unmaskOnCopy = true
    /// Asks GitHub once a day whether a newer release exists (UpdateChecker). Cuttle's only network request.
    @Stored("checkForUpdates") var checkForUpdates = true

    // Lists: one entry per line (see `lines`).
    @Stored("targetApps") var targetAppsText = "# ChatGPT and Claude desktop apps\ncom.openai.chat\ncom.anthropic.claudefordesktop"
    @Stored("urlPatterns") var urlPatternsText = "chatgpt.com\nclaude.ai\ngemini.google.com"
    @Stored("customTerms") var customTermsText = ""
    @Stored("ignoreTerms") var ignoreTermsText = ""

    @Published var enabledKinds: Set<PIIKind> {
        didSet { UserDefaults.standard.set(enabledKinds.map(\.rawValue), forKey: "enabledKinds") }
    }

    private init() {
        let d = UserDefaults.standard
        let saved = d.stringArray(forKey: "enabledKinds").map { Set($0.compactMap(PIIKind.init(rawValue:))) }
        enabledKinds = saved ?? PIIKind.defaultEnabled
        // Kinds that didn't exist when the user last saved their choices start enabled.
        let known = Set(d.stringArray(forKey: "knownKinds") ?? ["NAME", "EMAIL", "PHONE", "ADDRESS", "CARD", "ID", "IP", "SECRET", "ORG", "PLACE", "TERM"])
        enabledKinds.formUnion(PIIKind.defaultEnabled.filter { !known.contains($0.rawValue) })
        d.set(enabledKinds.map(\.rawValue), forKey: "enabledKinds")   // didSet doesn't run in init
        d.set(PIIKind.allCases.map(\.rawValue), forKey: "knownKinds")
    }

    var maskOptions: MaskOptions {
        MaskOptions(detector: DetectorConfig(kinds: enabledKinds, customTerms: customTerms, ignoreTerms: ignoreTerms,
                                             fieldMasking: fieldMasking),
                    keepEmailDomain: keepEmailDomain)
    }

    var targetApps: [String] { Self.lines(targetAppsText) }
    var urlPatterns: [String] { Self.lines(urlPatternsText).map { $0.lowercased() } }
    var customTerms: [String] { Self.lines(customTermsText) }
    var ignoreTerms: [String] { Self.lines(ignoreTermsText) }

    func matchesURL(_ url: String) -> Bool {
        let u = url.lowercased()
        return urlPatterns.contains { u.contains($0) }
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
