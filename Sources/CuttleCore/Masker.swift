import Foundation

/// In-memory map of real value <-> token. Never written to disk; cleared on quit or reset.
/// Keeps tokens stable across pastes, so "Sarah" is [NAME_1] all the way through a chat.
public final class Vault {
    private var forward: [String: String] = [:]   // "KIND|normalised value" -> token
    private var reverse: [String: String] = [:]   // token -> original value
    private var counters: [PIIKind: Int] = [:]
    public private(set) var names: [String] = []
    public private(set) var users: [String] = []

    public init() {}

    public var count: Int { reverse.count }

    /// `variant` separates keying modes (e.g. email with kept domain); `restoreAs` is what unmask puts back.
    public func token(for value: String, kind: PIIKind, variant: String = "", restoreAs: String? = nil) -> String {
        let key = kind.rawValue + variant + "|" + Self.normalise(value)
        if let t = forward[key] { return t }
        let n = (counters[kind] ?? 0) + 1
        counters[kind] = n
        let t = "[\(kind.rawValue)_\(n)]"
        forward[key] = t
        reverse[t] = restoreAs ?? value
        if kind == .name { names.append(value) }
        if kind == .user { users.append(value) }
        return t
    }

    /// `[NAME_1]`, `[EMAIL_12]`…
    static let tokenPattern = #"\[[A-Z]+_\d+\]"#
    private static let tokenRE = PIIDetector.re(tokenPattern)

    /// Replaces known tokens. `escape` transforms each restored value (e.g. HTML-escaping).
    public func unmask(_ text: String, escape: ((String) -> String)? = nil) -> (text: String, replaced: Int) {
        let out = NSMutableString(string: text)
        let matches = Self.tokenRE.matches(in: text, range: NSRange(text.startIndex..., in: text))
        var replaced = 0
        for m in matches.reversed() {
            if let original = reverse[out.substring(with: m.range)] {
                out.replaceCharacters(in: m.range, with: escape?(original) ?? original)
                replaced += 1
            }
        }
        return (out as String, replaced)
    }

    /// True if `text` contains at least one token this vault can restore.
    public func containsKnownToken(_ text: String) -> Bool {
        guard !reverse.isEmpty else { return false }
        let ns = text as NSString
        return Self.tokenRE.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .contains { reverse[ns.substring(with: $0.range)] != nil }
    }

    public func reset() {
        forward.removeAll(); reverse.removeAll(); counters.removeAll(); names.removeAll(); users.removeAll()
    }

    private static func normalise(_ s: String) -> String {
        s.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}

/// One value a paste replaced: `[EMAIL_1]` (or `[EMAIL_1]@example.com`) for `jane@example.com`.
public struct MaskedItem: Sendable, Equatable {
    public let placeholder: String
    public let original: String
    public let kind: PIIKind

    public init(placeholder: String, original: String, kind: PIIKind) {
        self.placeholder = placeholder
        self.original = original
        self.kind = kind
    }
}

public struct MaskResult {
    public let text: String
    public let matches: [PIIMatch]
    /// What was replaced, in reading order, one entry per distinct placeholder.
    public let items: [MaskedItem]

    public init(text: String, matches: [PIIMatch], items: [MaskedItem] = []) {
        self.text = text
        self.matches = matches
        self.items = items
    }

    /// Counts per kind, most frequent first: [(NAME, 2), (EMAIL, 1)].
    public var counts: [(kind: PIIKind, count: Int)] {
        var c: [PIIKind: Int] = [:]
        for m in matches { c[m.kind, default: 0] += 1 }
        return c.map { ($0.key, $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.kind.priority > $1.kind.priority }
    }

    /// "2 NAME, 1 EMAIL"
    public var summary: String {
        counts.map { "\($0.count) \($0.kind.rawValue)" }.joined(separator: ", ")
    }
}

public struct MaskOptions: Sendable {
    /// What to detect. `knownNames`/`knownUsers` are filled in from the vault on each mask.
    public var detector: DetectorConfig
    /// `[EMAIL_1]@gmail.com` instead of `[EMAIL_1]`.
    public var keepEmailDomain: Bool

    public init(detector: DetectorConfig = DetectorConfig(), keepEmailDomain: Bool = false) {
        self.detector = detector
        self.keepEmailDomain = keepEmailDomain
    }
}

public final class Masker {
    public let vault: Vault
    private let options: () -> MaskOptions

    public init(vault: Vault = Vault(), options: @escaping () -> MaskOptions) {
        self.vault = vault
        self.options = options
    }

    public func mask(_ text: String, vault overrideVault: Vault? = nil) -> MaskResult {
        let v = overrideVault ?? vault
        let o = options()
        var config = o.detector
        config.knownNames = v.names
        config.knownUsers = v.users
        let matches = PIIDetector.detect(in: text, config: config)
        let out = NSMutableString(string: text)
        var items: [MaskedItem] = []
        for m in matches.sorted(by: { $0.range.location > $1.range.location }) {
            let replacement: String
            if m.kind == .email, o.keepEmailDomain, let at = m.text.lastIndex(of: "@") {
                // jane.doe@example.com -> [EMAIL_1]@example.com ; unmask restores just the local part.
                let local = String(m.text[..<at])
                let domain = String(m.text[at...])
                replacement = v.token(for: m.text, kind: .email, variant: "@", restoreAs: local) + domain
            } else {
                replacement = v.token(for: m.text, kind: m.kind)
            }
            out.replaceCharacters(in: m.range, with: replacement)
            items.append(MaskedItem(placeholder: replacement, original: m.text, kind: m.kind))
        }
        // Built back to front; dedupe keeping the first mention.
        var seen = Set<String>()
        let ordered = items.reversed().filter { seen.insert($0.placeholder).inserted }
        return MaskResult(text: out as String, matches: matches, items: ordered)
    }
}
