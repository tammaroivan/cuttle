import Foundation
import NaturalLanguage

public enum PIIKind: String, CaseIterable, Identifiable, Sendable {
    case name = "NAME"
    case email = "EMAIL"
    case phone = "PHONE"
    case address = "ADDRESS"
    case user = "USER"
    case dob = "DOB"
    case card = "CARD"
    case govID = "ID"
    case ip = "IP"
    case secret = "SECRET"
    case org = "ORG"
    case place = "PLACE"
    case custom = "TERM"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .name: return "Person names"
        case .email: return "Email addresses"
        case .phone: return "Phone numbers"
        case .address: return "Street addresses and postcodes"
        case .user: return "Usernames: @handles, chat speakers, account names and IDs"
        case .dob: return "Dates of birth"
        case .card: return "Credit card numbers (Luhn-checked)"
        case .govID: return "ID numbers: government IDs, record and employee numbers"
        case .ip: return "IP addresses"
        case .secret: return "Passwords, API keys, tokens, Authorization headers, private keys"
        case .org: return "Organisation names (noisy)"
        case .place: return "Place names (noisy)"
        case .custom: return "Custom terms"
        }
    }

    public var shortName: String {
        switch self {
        case .name: return "Names"
        case .email: return "Emails"
        case .phone: return "Phones"
        case .address: return "Addresses"
        case .user: return "Usernames"
        case .dob: return "Birthdays"
        case .card: return "Cards"
        case .govID: return "IDs"
        case .ip: return "IPs"
        case .secret: return "Secrets"
        case .org: return "Orgs"
        case .place: return "Places"
        case .custom: return "Terms"
        }
    }

    /// Higher wins when two matches overlap.
    public var priority: Int {
        switch self {
        case .secret: return 100
        case .email: return 90
        case .card: return 80
        case .govID: return 75
        case .ip: return 70
        case .custom: return 65
        case .phone: return 60
        case .dob: return 58
        case .address: return 55
        case .user: return 52
        case .name: return 50
        case .org: return 40
        case .place: return 30
        }
    }

    public static var configurable: [PIIKind] { allCases.filter { $0 != .custom } }
    public static var defaultEnabled: Set<PIIKind> {
        [.name, .email, .phone, .address, .user, .dob, .card, .govID, .ip, .secret]
    }
}

/// Part of a kind that can be left out on its own (Settings → Masking). Everything is masked by default.
public enum PIISubtype: String, CaseIterable, Identifiable, Sendable {
    /// A known first name on its own, outside a field: "ask Sarah". Full names and surnames are still masked.
    case firstName
    /// "@sage_dev", "[19:03] sage_dev:", "**ana-petrova** replied".
    case handle
    /// Usernames from fields, home paths and URLs: `"user_id": 4821`, `/Users/jsmith`, `/users/123`.
    case account
    /// SSNs, tax file and Medicare numbers, passport fields.
    case governmentID
    /// Letter-prefixed record numbers: `MRN-00482913`, `EMP204518`.
    case recordNumber
    /// 10.x, 172.16–31.x, 192.168.x, 127.x, 169.254.x.
    case privateIP

    public var id: String { rawValue }

    public var kind: PIIKind {
        switch self {
        case .firstName: .name
        case .handle, .account: .user
        case .governmentID, .recordNumber: .govID
        case .privateIP: .ip
        }
    }

    /// The part a match belongs to when its kind and text say so. Handles and record numbers are set where they're found.
    static func of(kind: PIIKind, text: String, source: PIIMatch.Source) -> PIISubtype? {
        switch kind {
        case .name:
            // A field's value isn't one: "first_name" next to "last_name" would otherwise give the name away.
            source != .field && !text.contains(where: \.isWhitespace) && Lexicon.isFirstName(text) ? .firstName : nil
        case .user: .account
        case .govID: .governmentID
        case .ip: isPrivateIP(text) ? .privateIP : nil
        default: nil
        }
    }

    static func isPrivateIP(_ ip: String) -> Bool {
        let o = ip.split(separator: ".").compactMap { Int($0) }
        guard o.count == 4 else { return false }
        return o[0] == 10 || o[0] == 127 || (o[0] == 192 && o[1] == 168) || (o[0] == 172 && (16...31).contains(o[1]))
            || (o[0] == 169 && o[1] == 254)
    }
}

public struct PIIMatch: Sendable {
    /// How a match was found. Field matches outrank guesses that overlap them.
    public enum Source: String, Sendable {
        case field      // the key / header / URL structure says what the value is
        case pattern    // regex (+ checksum)
        case system     // NSDataDetector
        case nlp        // NLTagger
        case model      // the on-device name model (NameFinder)
        case custom     // "Always mask" list
        case recall     // another mention of a name or username found elsewhere
    }

    public let range: NSRange
    public let kind: PIIKind
    public let text: String
    public let source: Source
    /// Which part of the kind this is, where the kind has parts that can be left out.
    public let subtype: PIISubtype?

    public init(range: NSRange, kind: PIIKind, text: String, source: Source, subtype: PIISubtype? = nil) {
        self.range = range
        self.kind = kind
        self.text = text
        self.source = source
        self.subtype = subtype ?? PIISubtype.of(kind: kind, text: text, source: source)
    }

    var rank: Int { kind.priority + (source == .field ? 1000 : 0) }
}

public struct DetectorConfig: Sendable {
    public var kinds: Set<PIIKind>
    public var customTerms: [String]
    public var ignoreTerms: [String]
    /// Names already masked earlier this session, so "Sarah" is caught even when NLTagger misses it.
    public var knownNames: [String]
    /// Usernames already masked earlier this session.
    public var knownUsers: [String]
    /// Mask values by the key, header or URL part they sit in (JSON, logfmt, .env, headers, DSNs…).
    public var fieldMasking: Bool
    /// Finds names instead of NLTagger. Its names go through the same filters.
    public var entityFinder: (any EntityFinder)?
    /// Parts of the enabled kinds to leave alone.
    public var excluded: Set<PIISubtype> = []

    public init(kinds: Set<PIIKind> = PIIKind.defaultEnabled, customTerms: [String] = [], ignoreTerms: [String] = [],
                knownNames: [String] = [], knownUsers: [String] = [], fieldMasking: Bool = true) {
        self.kinds = kinds
        self.customTerms = customTerms
        self.ignoreTerms = ignoreTerms
        self.knownNames = knownNames
        self.knownUsers = knownUsers
        self.fieldMasking = fieldMasking
    }
}

public enum PIIDetector {
    static func re(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: options)
    }

    static let emailPattern = #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#
    private static let emailRE = re(emailPattern)
    private static let secretRE = re(
        #"(?:\bsk-[A-Za-z0-9_\-]{20,}"# +                       // OpenAI, Anthropic (sk-ant-…)
        #"|\b[sr]k_(?:live|test)_[A-Za-z0-9]{16,}"# +             // Stripe
        #"|\bgh[pousr]_[A-Za-z0-9]{30,}|\bgithub_pat_[A-Za-z0-9_]{20,}"# +
        #"|\bglpat-[A-Za-z0-9_\-]{20,}"# +                        // GitLab
        #"|\bnpm_[A-Za-z0-9]{30,}"# +
        #"|\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"# +                      // AWS access key ID
        #"|\bAIza[0-9A-Za-z_\-]{35}"# +                           // Google API key
        #"|\bxox[abprs]-[A-Za-z0-9\-]{10,}"# +                    // Slack
        #"|\bhf_[A-Za-z0-9]{30,}"# +                              // Hugging Face
        #"|\beyJ[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,}\.[A-Za-z0-9_\-]{8,})"#  // JWT
    )
    /// "@frostbyte can you check", "thanks @ana-petrova": a handle not glued to a word, path or address.
    /// Who said it, in a pasted chat or review thread: "[19:03] sage_dev: yeah", "**ana-petrova** replied",
    /// "jdelgado-ruiz commented on". Only handle-shaped names (lowercase, or with _ - or digits);
    /// "Sarah Lee:" is left to the name finder.
    private static let speakerRE = re(
        #"^(?:(?:\[\d{1,2}:\d{2}(?::\d{2})?(?:\s?[AaPp][Mm])?\]|\d{1,2}:\d{2}(?:\s?[AaPp][Mm])?)\s+<?@?([a-z0-9][\w.-]{2,38})>?:\s|(?:\*\*)?@?([a-z0-9][\w-]{2,38})(?:\*\*)?\s+(?:commented|replied|reviewed|approved these changes|requested changes|left a comment|mentioned this|opened this|closed this)\b)"#,
        [.anchorsMatchLines])
    private static let logWords: Set<String> = ["error", "warn", "warning", "info", "debug", "trace", "fatal", "notice", "critical", "note", "todo", "fixme", "server", "client", "you"]
    /// Loads the word lists the name filters use (a few MB, ~30 ms), so the first paste doesn't.
    public static func warmUp() { Lexicon.load() }

    /// Not a person's handle: a bot ("@dependabot", "codesmith-bot"), a number, a shared account ("root", "admin").
    static func isPersonHandle(_ handle: String) -> Bool {
        !handle.lowercased().hasSuffix("bot") && !handle.allSatisfy(\.isNumber) && !FieldDetector.isGenericAccount(handle)
    }
    private static let handleRE = re(#"(?<![\w@./:+-])@([A-Za-z0-9][A-Za-z0-9_-]{1,38})(?![\w-]*[/(@])(?!\.[A-Za-z])"#, [.anchorsMatchLines])
    /// Language annotations and at-rules that look like handles.
    static let annotations: Set<String> = [
        "override", "published", "objc", "mainactor", "available", "escaping", "discardableresult", "state",
        "binding", "environment", "environmentobject", "observedobject", "stateobject", "observable", "main",
        "testable", "inlinable", "frozen", "nonobjc", "ibaction", "iboutlet", "sendable", "autoclosure",
        "deprecated", "suppresswarnings", "functionalinterface", "test", "before", "after", "param", "return",
        "returns", "throws", "see", "since", "author", "example", "type", "typedef", "property", "media",
        "import", "keyframes", "supports", "layer", "apply", "tailwind", "font", "charset", "include", "mixin",
        "extend", "click", "submit", "input", "change", "staticmethod", "classmethod", "dataclass", "pytest",
        "abstractmethod", "cached", "lru", "app", "router", "get", "post", "put", "delete", "patch",
        "here", "channel", "everyone", "all", "latest", "next", "beta", "canary", "types", "babel", "angular",
    ]
    private static let prefixedIDRE = re(#"\b[A-Z]{2,5}-?\d{6,12}\b"#)
    private static let memberAccessRE = re(#"[a-z]\.[A-Za-z]"#)
    private static let isoDateRE = re(#"^\d{4}-\d{2}-\d{2}$"#)

    private static let cardRE = re(#"\b(?:\d[ -]?){12,18}\d\b"#)
    private static let ssnRE = re(#"\b\d{3}-\d{2}-\d{4}\b"#)
    private static let tfnRE = re(#"\b\d{3}[ -]?\d{3}[ -]?\d{3}\b"#)
    private static let medicareRE = re(#"\b[2-6]\d{3} ?\d{5} ?\d(?: ?\d)?\b"#)
    private static let ipv4RE = re(#"\b(?:(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(?:25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\b"#)

    /// Currency, time zone and state codes, which NLTagger can mistake for names.
    private static let codes: Set<String> = Set(Locale.commonISOCurrencyCodes)
        .union(TimeZone.abbreviationDictionary.keys)
        .union(["NSW", "VIC", "QLD", "WA", "SA", "TAS", "ACT", "NT", "CA", "NY", "TX", "FL", "UK", "EU", "US", "USA"])

    /// A file name ("Keystrokes.swift") or a word touching a path separator ("Benchmarks/", "/Users").
    private static func isPathPart(_ r: NSRange, in ns: NSString) -> Bool {
        let separators: Set<unichar> = ["/".utf16.first!, "\\".utf16.first!]
        if r.location > 0, separators.contains(ns.character(at: r.location - 1)) { return true }
        if r.location + r.length < ns.length, separators.contains(ns.character(at: r.location + r.length)) { return true }
        return fileNameRE.firstMatch(in: ns as String, range: r) != nil
    }

    private static let fileNameRE = re(#"^\S+\.[a-z0-9]{1,6}$"#)

    private static let genericMailboxes: Set<String> = [
        "info", "support", "admin", "hello", "contact", "team", "sales", "noreply", "no", "reply", "help", "billing", "accounts", "office", "mail"
    ]

    public static func detect(in text: String, config: DetectorConfig) -> [PIIMatch] {
        let ns = text as NSString
        let full = NSRange(text.startIndex..., in: text)
        let kinds = config.kinds
        let excluded = config.excluded
        var candidates: [PIIMatch] = []
        var nameSeeds: [String] = config.knownNames
        var exactNameSeeds: [String] = []   // from fields: matched in their own case too, even lowercase
        var userSeeds: [String] = config.knownUsers
        var handles = Set<String>()   // user seeds that came from @handles and chat speakers

        func add(_ r: NSRange, _ kind: PIIKind, _ source: PIIMatch.Source, _ subtype: PIISubtype? = nil) {
            guard r.location != NSNotFound, r.length > 0, kinds.contains(kind) || kind == .custom else { return }
            candidates.append(PIIMatch(range: r, kind: kind, text: ns.substring(with: r), source: source, subtype: subtype))
        }

        func scan(_ regex: NSRegularExpression, _ kind: PIIKind, subtype: PIISubtype? = nil, _ valid: ((String) -> Bool)? = nil) {
            guard kinds.contains(kind) else { return }
            for m in regex.matches(in: text, range: full) {
                let s = ns.substring(with: m.range)
                if valid?(s) ?? true { add(m.range, kind, .pattern, subtype) }
            }
        }

        // 1. Structure: keys, headers, connection strings, paths. The key says what the value is.
        if config.fieldMasking {
            for m in FieldDetector.detect(in: text) where kinds.contains(m.kind) {
                candidates.append(m)
                if m.kind == .name { exactNameSeeds.append(m.text) }
                if m.kind == .user { userSeeds.append(m.text) }
            }
        }

        // 2. Value patterns
        scan(secretRE, .secret)
        scan(emailRE, .email) { !$0.lowercased().hasPrefix("git@") }
        scan(cardRE, .card, luhn)
        scan(ssnRE, .govID)
        scan(tfnRE, .govID, tfnValid)
        scan(medicareRE, .govID, medicareValid)
        scan(prefixedIDRE, .govID, subtype: .recordNumber) { id in
            // Documents and devices, not people: invoices, orders, transactions, serials, standards.
            let prefix = String(id.prefix { $0.isLetter })
            return !["INV", "TXN", "TX", "ORD", "PO", "SKU", "SN", "REF", "BLD", "CVE", "ISO", "RFC", "PR", "SHA"].contains(prefix)
        }
        // A network ("192.168.56.0/21") isn't anyone's address.
        scan(ipv4RE, .ip) { ip in !ip.hasSuffix(".0") }
        if kinds.contains(.user) {
            for m in handleRE.matches(in: text, range: full) {
                let handle = ns.substring(with: m.range(at: 1))
                if !Self.isPersonHandle(handle) || annotations.contains(handle.lowercased()) { continue }
                // At the start of a line a capitalised word is a decorator: "@MainActor", "@Test".
                let lineStart = ns.lineRange(for: NSRange(location: m.range.location, length: 0)).location
                let before = ns.substring(with: NSRange(location: lineStart, length: m.range.location - lineStart))
                if before.allSatisfy(\.isWhitespace), handle.first?.isUppercase == true { continue }
                add(m.range(at: 1), .user, .pattern, .handle)
                userSeeds.append(handle)
                handles.insert(handle)
            }
            for m in speakerRE.matches(in: text, range: full) {
                let r = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
                let handle = ns.substring(with: r)
                let lower = handle.lowercased()
                if !Self.isPersonHandle(handle) || Self.notPeople.contains(lower) { continue }
                // "[10:02] error: …" is a log line, not a speaker: a plain word needs to look like a handle.
                if !handle.contains(where: { $0 == "_" || $0 == "-" || $0 == "." || $0.isNumber }), Lexicon.isEverydayWord(handle) || Self.logWords.contains(lower) { continue }
                add(r, .user, .pattern, .handle)
                userSeeds.append(handle)
                handles.insert(handle)
            }
        }

        // 3. Apple's data detectors for phone numbers and postal addresses
        if let dd = dataDetector(phones: kinds.contains(.phone), addresses: kinds.contains(.address)) {
            for m in dd.matches(in: text, range: full) {
                if m.resultType == .phoneNumber {
                    let phone = ns.substring(with: m.range)
                    // "2026-12-15" is a date.
                    if phone.filter(\.isNumber).count >= 8,
                       !FieldDetector.matches(isoDateRE, phone) {
                        add(m.range, .phone, .system)
                    }
                } else if m.resultType == .address {
                    // "Wichita, Kansas" is a city, not where someone lives: a street address has a number.
                    if ns.substring(with: m.range).contains(where: \.isNumber) { add(m.range, .address, .system) }
                }
            }
        }

        // 4. User-defined always-mask terms
        for term in config.customTerms where !term.isEmpty {
            for r in wholeWordRanges(of: term, in: text, caseInsensitive: true) { add(r, .custom, .custom) }
        }

        // 5. Named entities: the name model if there is one, NLTagger otherwise (and for orgs, places)
        let wantNames = kinds.contains(.name), wantOrg = kinds.contains(.org), wantPlace = kinds.contains(.place)
        let lowercaseWords = wantNames ? Self.lowercaseWords(in: text) : []
        let modelNames = wantNames ? config.entityFinder?.entities(in: text)?.filter { $0.kind == .name }.map(\.range) : nil
        let taggerNames = wantNames && modelNames == nil
        func addName(_ r: NSRange, _ source: PIIMatch.Source) {
            // "Benchmarks/corpus", "Sources/Cuttle/Keystrokes.swift": folder and file names aren't people.
            // The model reads context, so it's trusted with "Dean Varnell/PDX/ECT" (a Lotus Notes address).
            if source != .model && isPathPart(r, in: ns) { return }
            // "AUD", "UTC", "NSW": a code read as a name.
            if codes.contains(ns.substring(with: r)) { return }
            for part in nameParts(r, in: ns, lowercaseWords: lowercaseWords) {
                add(part, .name, source)
                nameSeeds.append(ns.substring(with: part))
            }
        }
        for r in modelNames ?? [] { addName(r, .model) }
        if taggerNames || wantOrg || wantPlace {
            let tagger = NLTagger(tagSchemes: [.nameType])
            tagger.string = text
            let opts: NLTagger.Options = [.omitWhitespace, .omitPunctuation, .omitOther, .joinNames]
            tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType, options: opts) { tag, range in
                let r = NSRange(range, in: text)
                if tag != nil && isPathPart(r, in: ns) { return true }
                switch tag {
                case .some(.personalName) where taggerNames:
                    addName(r, .nlp)
                case .some(.organizationName) where wantOrg:
                    add(r, .org, .nlp)
                case .some(.placeName) where wantPlace:
                    add(r, .place, .nlp)
                default:
                    break
                }
                return true
            }
        }

        // 6. Recall: names derived from first.last@ emails, and every other mention of a name
        //    or username detected anywhere in this text or earlier in the session.
        if wantNames {
            for c in candidates where c.kind == .email {
                nameSeeds.append(contentsOf: namesFromEmail(c.text))
            }
            var fullNames = Set<String>()   // multi-word, matched case-insensitively
            var parts = Set<String>()       // single words, matched case-sensitively ("Will" but not "will")
            func seed(_ raw: String, keepCase: Bool) {
                let n = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard n.count >= 2 else { return }
                let words = n.split(whereSeparator: { $0.isWhitespace }).map(String.init)
                if words.count > 1 { fullNames.insert(n) }
                for w in words where w.count >= 3 {
                    // Field seeds are trusted, but "Cuttle" or "Hi" alone still isn't spread through the text.
                    if keepCase ? Self.isNamedThing(w) : isCommonWord(w, lowercaseWords: lowercaseWords) { continue }
                    if w.first?.isUppercase ?? false { parts.insert(w) }
                    if keepCase {
                        // A field said this is a name, so trust its own spelling too.
                        parts.insert(w)
                        parts.insert(w.prefix(1).uppercased() + w.dropFirst())
                    }
                }
            }
            nameSeeds.forEach { seed($0, keepCase: false) }
            exactNameSeeds.forEach { seed($0, keepCase: true) }
            for n in fullNames {
                for r in wholeWordRanges(of: n, in: text, caseInsensitive: true) { add(r, .name, .recall) }
            }
            for p in parts {
                for r in wholeWordRanges(of: p, in: text, caseInsensitive: false) { add(r, .name, .recall) }
            }
        }
        if kinds.contains(.user) {
            let users = Set(userSeeds.filter { $0.count >= 4 && !FieldDetector.isGenericAccount($0) && !$0.allSatisfy(\.isNumber) })
            for u in users {
                for r in wholeWordRanges(of: u, in: text, caseInsensitive: false) { add(r, .user, .recall, handles.contains(u) ? .handle : nil) }
            }
        }

        // 7. Never-mask list, then the parts of kinds that are switched off
        let ignore = Set(config.ignoreTerms.map { $0.lowercased() })
        if !ignore.isEmpty {
            candidates.removeAll { ignore.contains($0.text.lowercased()) }
        }

        // After overlaps, so a kept "123-45-6789" doesn't come back as a phone number.
        let resolved = resolveOverlaps(candidates)
        return excluded.isEmpty ? resolved : resolved.filter { $0.subtype.map { !excluded.contains($0) } ?? true }
    }

    // MARK: - Helpers

    /// Product, tool and browser names NLTagger reads as people, mostly in docs and chats about software.
    static let notPeople: Set<String> = [
        "claude", "gemini", "copilot", "cursor", "siri", "alexa", "cortana", "llama", "mistral", "ollama", "grok",
        "jira", "confluence", "trello", "asana", "notion", "figma", "linear", "slack", "zendesk", "intercom", "hubspot",
        "salesforce", "stripe", "twilio", "shopify", "okta", "vercel", "heroku", "netlify", "sentry", "datadog",
        "grafana", "kibana", "jenkins", "bitbucket", "docker", "kubernetes", "postgres", "redis", "kafka", "xcode",
        "firefox", "safari", "chrome", "chromium", "zen", "librewolf", "vivaldi", "brave", "opera", "arc", "edge",
        "homebrew", "github", "gitlab",
        // Weekday and month abbreviations: "Date: Thu Mar 7 16:44:02 2024".
        "mon", "tue", "tues", "wed", "thu", "thur", "thurs", "fri", "sat", "sun",
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
    ]

    /// Words that open a greeting or sign-off, not part of the name: "Hi Sarah", "Thanks Mark".
    static let greetings: Set<String> = ["hi", "hey", "hello", "dear", "thanks", "thank", "cheers", "regards", "morning", "evening"]

    /// Every word written in lowercase somewhere in the text, plus its singular/plural.
    static func lowercaseWords(in text: String) -> Set<String> {
        var out = Set<String>()
        // Not inside emails and URLs: "sarah.connor@example.com" doesn't make "Sarah" a common word.
        for token in text.split(whereSeparator: \.isWhitespace) where !token.contains("@") && !token.contains("://") {
            for w in token.split(whereSeparator: { !$0.isLetter && $0 != "'" }) where w.count >= 3 && w.first!.isLowercase {
                let s = String(w)
                out.insert(s)
                if s.hasSuffix("s") { out.insert(String(s.dropLast())) } else { out.insert(s + "s") }
            }
        }
        return out
    }

    /// "Undo" where the text also says "undo", a product name, a greeting.
    static func isCommonWord(_ w: String, lowercaseWords: Set<String>) -> Bool {
        return lowercaseWords.contains(w.lowercased()) || isNamedThing(w)
    }

    static func isNamedThing(_ w: String) -> Bool {
        let l = w.lowercased()
        return notPeople.contains(l) || greetings.contains(l)
    }

    /// What's left of an NLTagger name once common words are dropped from its ends, split at tabs and
    /// line breaks ("DOB<tab>Field" is two table cells). "Hi Sarah" -> "Sarah"; "Quit Cuttle" -> nothing.
    static func nameParts(_ r: NSRange, in ns: NSString, lowercaseWords: Set<String>) -> [NSRange] {
        let s = ns.substring(with: r)
        var parts: [NSRange] = []
        // Pieces between tabs and line breaks, with their UTF-16 offsets ("\r\n" is two units, one Character).
        let sub = s as NSString
        var pieces: [(String, Int)] = []
        var start = 0
        for i in 0...sub.length where i == sub.length || [9, 10, 11, 12, 13, 0x85, 0x2028, 0x2029].contains(sub.character(at: i)) {
            pieces.append((sub.substring(with: NSRange(location: start, length: i - start)), start))
            start = i + 1
        }
        for (piece, offset) in pieces {
            // Words with their ranges inside the piece.
            var words: [(String, NSRange)] = []
            let p = piece as NSString
            var i = 0
            while i < p.length {
                while i < p.length, p.character(at: i) == 32 { i += 1 }
                let start = i
                while i < p.length, p.character(at: i) != 32 { i += 1 }
                if i > start { words.append((p.substring(with: NSRange(location: start, length: i - start)), NSRange(location: start, length: i - start))) }
            }
            // Greetings and product names come off the ends ("Hi Sarah", "Quit Cuttle"). The lowercase
            // test judges the whole name: "Will Turner" is a person even though "will" is a word.
            while let first = words.first, isNamedThing(first.0) { words.removeFirst() }
            while let last = words.last, isNamedThing(last.0) { words.removeLast() }
            // A lone common word, or a name made only of them ("Quit Cuttle"), isn't a person.
            // The lowercase test only means something for a capitalised word ("Hover" where the text also
            // says "hover"): a name written in lowercase, as in "robin: is the demo at 3?", matches itself.
            if !words.isEmpty, words.allSatisfy({ w in
                isNamedThing(w.0) || (w.0.first?.isUppercase == true && lowercaseWords.contains(w.0.lowercased()))
            }) { continue }
            guard let first = words.first, let last = words.last else { continue }
            // Code, not a person: "inv.customerName", "user.firstName".
            if words.contains(where: { FieldDetector.matches(memberAccessRE, $0.0) }) { continue }
            // A lone everyday word the dictionary doesn't know as a name: "Grantor", "Notary", "Bank".
            if words.count == 1, Lexicon.isEverydayWord(words[0].0.trimmingCharacters(in: .punctuationCharacters)) { continue }
            // A lone short all-caps word is an acronym: "DOB", "API".
            if words.count == 1, first.0.count <= 4, first.0 == first.0.uppercased() { continue }
            let lo = first.1.location, hi = last.1.location + last.1.length
            parts.append(NSRange(location: r.location + offset + lo, length: hi - lo))
        }
        return parts
    }

    public static func resolveOverlaps(_ candidates: [PIIMatch]) -> [PIIMatch] {
        let sorted = candidates.sorted { a, b in
            a.rank != b.rank ? a.rank > b.rank : a.range.length > b.range.length
        }
        var accepted: [PIIMatch] = []
        for m in sorted where !accepted.contains(where: { NSIntersectionRange($0.range, m.range).length > 0 }) {
            accepted.append(m)
        }
        return accepted.sorted { $0.range.location < $1.range.location }
    }

    // NSDataDetector is immutable and thread-safe, so build each combination once.
    private static let phoneDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue)
    private static let addressDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.address.rawValue)
    private static let phoneAndAddressDetector = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType([.phoneNumber, .address]).rawValue)

    private static func dataDetector(phones: Bool, addresses: Bool) -> NSDataDetector? {
        switch (phones, addresses) {
        case (true, true): return phoneAndAddressDetector
        case (true, false): return phoneDetector
        case (false, true): return addressDetector
        case (false, false): return nil
        }
    }

    /// Compiled whole-word regexes, keyed by term and case mode. Names recur across pastes in a session.
    private static let wordRegexes = NSCache<NSString, NSRegularExpression>()

    public static func wholeWordRanges(of term: String, in text: String, caseInsensitive: Bool) -> [NSRange] {
        let key = ((caseInsensitive ? "i:" : "s:") + term) as NSString
        let regex: NSRegularExpression
        if let cached = wordRegexes.object(forKey: key) {
            regex = cached
        } else {
            let pattern = #"(?<![\p{L}\p{N}_])"# + NSRegularExpression.escapedPattern(for: term) + #"(?![\p{L}\p{N}_])"#
            guard let compiled = try? NSRegularExpression(pattern: pattern, options: caseInsensitive ? [.caseInsensitive] : []) else { return [] }
            wordRegexes.setObject(compiled, forKey: key)
            regex = compiled
        }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).map(\.range)
    }

    /// "sarah.connor+work@example.com" -> ["Sarah Connor"]
    public static func namesFromEmail(_ email: String) -> [String] {
        guard var local = email.split(separator: "@").first.map(String.init) else { return [] }
        if let plus = local.firstIndex(of: "+") { local = String(local[..<plus]) }
        let parts = local.split(whereSeparator: { ".-_".contains($0) }).map(String.init)
        guard parts.count >= 2,
              parts.allSatisfy({ $0.count >= 2 && $0.allSatisfy(\.isLetter) }),
              !parts.contains(where: { genericMailboxes.contains($0.lowercased()) })
        else { return [] }
        return [parts.map(\.capitalized).joined(separator: " ")]
    }

    public static func luhn(_ s: String) -> Bool {
        let d = s.compactMap(\.wholeNumberValue)
        guard (13...19).contains(d.count), Set(d).count > 1 else { return false }
        var sum = 0
        for (i, x) in d.reversed().enumerated() {
            if i % 2 == 1 { let y = x * 2; sum += y > 9 ? y - 9 : y } else { sum += x }
        }
        return sum % 10 == 0
    }

    /// Australian Tax File Number checksum.
    public static func tfnValid(_ s: String) -> Bool {
        let d = s.compactMap(\.wholeNumberValue)
        guard d.count == 9, Set(d).count > 1 else { return false }
        let w = [1, 4, 3, 7, 5, 8, 6, 9, 10]
        return zip(d, w).map(*).reduce(0, +) % 11 == 0
    }

    /// Australian Medicare card number checksum.
    public static func medicareValid(_ s: String) -> Bool {
        let d = s.compactMap(\.wholeNumberValue)
        guard d.count == 10 || d.count == 11, (2...6).contains(d[0]) else { return false }
        let w = [1, 3, 7, 9, 1, 3, 7, 9]
        return zip(d.prefix(8), w).map(*).reduce(0, +) % 10 == d[8]
    }
}
