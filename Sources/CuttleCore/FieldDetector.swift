import Foundation

/// Masks values by *where they sit* rather than by what they look like.
///
/// In `{"customer_email": "…", "name": "daniel o'brien"}` the key already says the value is
/// personal, even when the value itself is a lowercase name no NLP model would flag. The same
/// idea covers logfmt (`user_id=4821`), .env files (`DB_PASSWORD=…`), YAML, HTTP headers
/// (`Authorization: Bearer …`, `Cookie:`), connection strings (`postgres://user:pass@host`),
/// home directories in stack traces (`/Users/dobrien/…`) and REST paths (`/users/4821/orders`).
public enum FieldDetector {

    /// What a key tells us about its value.
    public enum KeyClass: Equatable, Sendable {
        /// Mask any non-empty value as this kind.
        case kind(PIIKind)
        /// "name", "author", "first"…: mask only if the value looks like a person's name.
        case ambiguousName
        /// "user", "customer"…: a person's name → NAME, an identifier → USER.
        case userOrName
    }

    // MARK: - Public entry points

    public static func detect(in text: String) -> [PIIMatch] {
        let scanner = Scanner(text)
        scanner.specials()
        scanner.keyValues()
        return scanner.out
    }

    /// Splits `customerEmail`, `CUSTOMER_EMAIL`, `X-Customer-Email` into ["customer", "email"].
    public static func tokens(_ key: String) -> [String] {
        var out: [String] = []
        var cur = ""
        let chars = Array(key)
        for (i, c) in chars.enumerated() {
            guard c.isLetter || c.isNumber else {
                if !cur.isEmpty { out.append(cur); cur = "" }
                continue
            }
            if c.isUppercase, !cur.isEmpty {
                let prev = chars[i - 1]
                let nextIsLower = i + 1 < chars.count && chars[i + 1].isLowercase
                if prev.isLowercase || prev.isNumber || (prev.isUppercase && nextIsLower) {
                    out.append(cur); cur = ""
                }
            }
            cur.append(c)
        }
        if !cur.isEmpty { out.append(cur) }
        return out.map { $0.lowercased() }
    }

    public static func classify(key: String) -> KeyClass? {
        let t = tokens(key)
        guard !t.isEmpty, t.count <= 6 else { return nil }
        let T = Set(t)
        let J = t.joined()
        func has(_ words: Set<String>) -> Bool { !T.isDisjoint(with: words) }
        func joinedHas(_ parts: [String]) -> Bool { parts.contains { J.contains($0) } }

        // Postcodes first: "postal_code" would otherwise trip the "code" metadata rule.
        if ["postcode", "postalcode", "zipcode", "zip", "postal", "postcodes"].contains(J) { return .kind(.address) }

        // Keys that describe a value rather than hold it: token_type, email_verified, name_count…
        if has(notAValue) { return nil }

        // Handled by dedicated detectors (scheme stays visible, cookies span `;`).
        if ["authorization", "proxyauthorization", "cookie", "setcookie", "cookies"].contains(J) { return nil }

        if has(["ip", "ipv4", "ipv6", "ipaddr", "ipaddress", "ips"])
            || ["remoteaddr", "remoteaddress", "clientaddr", "clientaddress", "xforwardedfor", "forwardedfor",
                "xrealip", "realip", "peeraddr", "sourceip", "srcip"].contains(J) {
            return .kind(.ip)
        }
        if J.contains("email") || has(["mail", "mailto", "replyto"]) {
            return has(infra) ? nil : .kind(.email)
        }
        if has(secretWords) || joinedHas(["password", "passwd", "apikey", "apitoken", "accesstoken", "refreshtoken",
                                          "privatekey", "clientsecret", "secretkey", "authtoken", "bearertoken", "sessionid", "webhooksecret"])
            || (has(["api", "access", "private", "secret", "signing", "encryption", "master", "license", "licence", "auth", "account", "service"]) && T.contains("key"))
            || J == "auth" {
            return .kind(.secret)
        }
        if J.contains("birth") || has(["dob", "birthday", "birthdate", "bday"]) { return .kind(.dob) }
        if has(["ssn", "tfn", "passport", "nino", "medicare", "aadhaar", "cpf"])
            || joinedHas(["passportnumber", "nationalid", "taxid", "taxfilenumber", "socialsecurity", "driverslicen",
                          "driverlicen", "licencenumber", "licensenumber", "idnumber", "nationalinsurance"]) {
            return .kind(.govID)
        }
        if joinedHas(["cardnumber", "creditcard", "ccnumber", "ccnum", "debitcard"]) || has(["pan", "cvv", "cvc", "cvv2", "iban", "bsb"])
            || (T.contains("account") && has(["number", "no", "num"]) && has(["bank"])) {
            return .kind(.card)
        }
        if has(["phone", "mobile", "telephone", "tel", "fax", "msisdn", "cellphone", "phonenumber", "mobilenumber", "whatsapp"]) {
            return .kind(.phone)
        }
        if has(["address", "street", "streetaddress", "addressline", "addressline1", "addressline2", "postcode", "zipcode", "postalcode"])
            || (T.contains("zip") && !has(["file", "archive"])) {
            return has(notStreet) ? nil : .kind(.address)
        }

        // Usernames, then person names, then IDs keyed by a person role.
        if has(["username", "userid", "login", "loginid", "uid", "screenname", "userhandle", "useruuid", "customerid", "memberid"])
            || J == "sub" {
            return .kind(.user)
        }
        if joinedHas(["firstname", "lastname", "fullname", "surname", "givenname", "familyname"])
            || has(["forename", "middlename", "displayname", "nickname", "maidenname", "legalname", "realname", "preferredname"]) {
            return has(notAPerson) ? nil : .kind(.name)
        }
        if T.contains("name"), !has(notAPerson), has(nameQualifiers) || has(personRoles) { return .kind(.name) }
        if T.contains("user") && has(["name", "id", "uuid", "guid", "key", "ref", "number", "no", "handle"]) { return .kind(.user) }
        if (has(personRoles) || T.contains("account")) && has(["id", "uuid", "guid", "ref", "number", "no"]) { return .kind(.user) }
        if t == ["name"] { return .ambiguousName }
        if t.count >= 2, t.last == "user" || t.last == "login" { return .userOrName }   // DB_USER, SMTP_USER
        if t.count == 1, ["author", "assignee", "reporter", "requester", "recipient", "sender", "contact", "signer",
                          "first", "last", "given", "family", "surname", "holder", "cardholder", "beneficiary", "payee", "owner"].contains(J) {
            return .ambiguousName
        }
        if t.count == 1, ["user", "customer", "member", "patient", "employee", "buyer", "guest", "person", "student"].contains(J) {
            return .userOrName
        }
        return nil
    }

    /// Service accounts and placeholders that aren't personal.
    public static func isGenericAccount(_ s: String) -> Bool {
        genericAccounts.contains(s.lowercased())
    }

    /// Lowercase "daniel o'brien" passes; "checkout-service", "PRODUCTION", "str" don't.
    public static func looksLikePersonName(_ value: String) -> Bool {
        let s = value.trimmingCharacters(in: .whitespaces)
        guard (2...60).contains(s.count), s.contains(where: \.isLetter) else { return false }
        guard s.allSatisfy({ $0.isLetter || $0 == " " || "'’.-".contains($0) }) else { return false }
        let words = s.split(separator: " ").map(String.init)
        guard (1...5).contains(words.count) else { return false }
        if words.contains(where: { techWords.contains($0.lowercased()) }) { return false }
        if words.count == 1 {
            let w = words[0]
            guard let first = w.first, first.isUppercase else { return false }
            if w.count > 1 && w == w.uppercased() { return false }   // CONSTANT_CASE
            if w.contains("-") && w.split(separator: "-").contains(where: { $0.first?.isLowercase ?? false }) { return false }
        }
        return true
    }

    // MARK: - Word lists

    static let addressParts: Set<String> = ["city", "town", "suburb", "line1", "line2", "line3", "unit", "county", "district"]
    static let notAValue: Set<String> = [
        "type", "types", "length", "len", "count", "size", "expires", "expiry", "expiration", "exp", "ttl", "verified", "valid",
        "validated", "enabled", "disabled", "required", "optional", "format", "url", "uri", "urls", "endpoint", "path", "file",
        "filename", "dir", "field", "fields", "column", "param", "params", "header", "headers", "prefix", "suffix", "mask", "masked",
        "redacted", "hint", "placeholder", "template", "regex", "pattern", "strength", "reset", "changed", "updated", "created",
        "mode", "method", "scheme", "provider", "version", "limit", "limits", "usage", "budget", "rate", "window", "total",
        "input", "output", "prompt", "completion", "cost", "encoding", "algorithm", "alg", "kind", "status", "state", "error",
        "errors", "missing", "present", "exists", "flag", "rotation", "index", "idx", "offset", "timeout", "duration", "lifetime",
        "age", "agent", "role", "roles", "group", "groups", "pool", "tier", "plan", "locale", "timezone", "tz", "preferences",
        "settings", "permissions", "scope", "scopes", "data", "list", "ids", "max", "min", "policy", "country", "language", "lang",
        "label", "description", "desc", "schema", "class", "env", "var", "variable", "level", "attempts", "retries", "store",
        "storage", "cache", "manager", "service", "handler", "validator", "regexp", "metric", "metrics",
        "stats", "counts", "tokens", "lookup", "fingerprint", "last4", "domain",
    ]
    static let infra: Set<String> = [
        "host", "hostname", "server", "smtp", "imap", "pop", "port", "driver", "transport", "queue", "subject", "body",
        "bucket", "region", "service", "provider", "backend", "relay",
    ]
    /// Single-token secret keys; compounds like `apikey` or `password` are matched as substrings in `classify`.
    static let secretWords: Set<String> = [
        "pwd", "pass", "passphrase", "secret", "token", "idtoken", "credential", "credentials", "session", "sid", "jwt",
        "bearer", "signature", "sig", "otp", "totp", "pin", "dsn", "salt", "csrf", "xsrf",
    ]
    static let notStreet: Set<String> = [
        "mac", "wallet", "contract", "bind", "listen", "server", "host", "base", "memory", "mem", "ethernet", "eth", "hw",
        "bitcoin", "btc", "node", "peer", "proxy", "remote", "local", "gateway", "broadcast", "multicast", "web", "http",
        "https", "smtp", "ip", "email", "socket", "network", "net", "bluetooth", "ble", "pointer", "ptr", "return",
    ]
    static let nameQualifiers: Set<String> = [
        "first", "last", "full", "given", "family", "middle", "display", "legal", "preferred", "real", "maiden", "nick", "sur",
        "fore", "contact", "holder", "cardholder", "billing", "shipping", "emergency", "person", "personal",
    ]
    static let personRoles: Set<String> = [
        "customer", "patient", "employee", "owner", "sender", "recipient", "author", "member", "guest", "buyer", "seller",
        "applicant", "parent", "spouse", "beneficiary", "signer", "assignee", "reporter", "requester", "payee", "payer",
        "student", "teacher", "doctor", "driver", "passenger", "traveler", "traveller", "tenant", "landlord", "subscriber",
        "candidate", "contact", "cardholder", "holder", "person",
    ]
    static let notAPerson: Set<String> = [
        "file", "filename", "host", "hostname", "server", "service", "app", "application", "bucket", "table", "db", "database",
        "schema", "column", "field", "event", "class", "method", "function", "func", "type", "queue", "topic", "key", "product",
        "company", "org", "organization", "organisation", "team", "project", "repo", "repository", "branch", "domain", "region",
        "zone", "cluster", "container", "image", "pod", "namespace", "ns", "channel", "device", "model", "tag", "label", "env",
        "environment", "feature", "flag", "job", "task", "step", "stage", "workflow", "metric", "index", "module", "package",
        "pkg", "plugin", "resource", "role", "group", "policy", "rule", "test", "suite", "span", "operation", "op", "route",
        "endpoint", "path", "dir", "folder", "bundle", "process", "thread", "logger", "level", "component", "version", "release",
        "build", "store", "shop", "merchant", "brand", "vendor", "bank", "city", "country", "state", "street", "tool", "font",
        "color", "colour", "theme", "node", "network", "instance", "machine", "vm", "deployment", "secret", "attribute", "attr",
        "parameter", "property", "prop", "variable", "argument", "arg", "header", "cookie", "action", "command", "cmd", "query",
        "template", "view", "page", "screen", "widget", "layer", "sheet", "tab", "list", "category", "plan", "tier", "currency",
        "locale", "lang", "language", "timezone", "status", "kind", "mime", "content", "unit", "source", "target", "destination",
        "provider", "platform", "browser", "os", "agent", "client", "site", "venue", "location", "place", "school",
        "business", "trading", "entity", "printer", "wifi", "ssid", "dns", "cert",
        "certificate", "series", "campaign", "experiment", "segment", "audience", "form", "input",
    ]
    /// Roles plus the plain words for people: what makes `{"customer": {"name": …}}` a person.
    static let personNouns = personRoles.union(["user", "people"])
    static let techWords: Set<String> = [
        "service", "services", "api", "server", "worker", "job", "queue", "test", "tests", "prod", "production", "staging",
        "development", "dev", "default", "main", "primary", "backend", "frontend", "app", "bot", "admin", "system", "team",
        "group", "cluster", "node", "db", "cache", "client", "gateway", "proxy", "web", "mobile", "the", "of", "and", "for", "new",
        "old", "string", "str", "int", "bool", "null", "none", "true", "false", "unknown", "anonymous", "user", "users", "root",
        "public", "private", "internal", "external", "local", "global", "config", "settings", "data", "event", "events", "error",
        "errors", "log", "logs", "debug", "info", "warn", "warning", "handler", "controller", "model", "view", "module",
        "manager", "store", "index", "list", "item", "items", "object", "value", "key", "id", "name", "type", "file", "image",
        "plan", "plans", "standard", "basic", "premium", "pro", "free", "enterprise", "starter", "trial", "monthly", "annual",
    ]
    static let genericAccounts: Set<String> = [
        "root", "admin", "administrator", "postgres", "mysql", "redis", "mongo", "default", "guest", "user", "sa", "runner",
        "ubuntu", "ec2-user", "vscode", "node", "app", "docker", "circleci", "jenkins", "www-data", "nobody", "shared", "public",
        "all users", "test", "travis", "github", "git", "deploy", "service", "system", "anonymous", "me", "self", "new",
        "search", "login", "logout", "signup", "register", "settings", "profile", "current", "list", "all", "count", "bulk",
        "export", "import", "create", "edit", "delete", "update", "batch", "index", "id", "null", "undefined", "none",
        "elastic", "rabbitmq", "amqp", "oracle", "sys", "dbo", "neo4j", "minio", "clickhouse",
    ]

    static let articles: Set<String> = ["a", "an", "the", "your", "my", "our", "their", "his", "her", "its", "this", "that", "each", "every", "per"]
    /// Words that start a sentence, not a value: "token: the one from Settings".
    static let proseWords: Set<String> = articles.union([
        "and", "or", "but", "is", "are", "was", "were", "be", "to", "of", "in", "on", "at", "for", "with", "as", "by",
        "it", "you", "we", "they", "he", "she", "i", "if", "when", "see", "use", "not", "no", "yes", "same",
    ])

    static let placeholders: Set<String> = [
        "null", "none", "nil", "undefined", "true", "false", "n/a", "na", "-", "—", "?", "...", "…", "[]", "{}",
        "redacted", "[redacted]", "<redacted>", "(redacted)", "[filtered]", "filtered", "hidden", "masked", "[masked]",
        "<hidden>", "omitted", "[omitted]", "removed", "[removed]", "<nil>", "nan", "0",
    ]

    /// A member access in code: "req.headers[", "getenv(", "process.env.API_KEY", "self.config.token".
    private static let codeExpressionRE = PIIDetector.re(
        #"^(?:[A-Za-z_$][\w$]*(?:\.[A-Za-z_$][\w$]*)*[\[(]|(?:process\.env|os\.environ|self|this|config|settings|env)(?:\.[A-Za-z_$][\w$]*)+)$"#)

    /// `customerName: inv.customerName`: the value is code reading a property named like the key.
    static func echoesKey(_ value: String, key: String) -> Bool {
        guard key.count >= 3, value.allSatisfy({ $0.isLetter || $0.isNumber || "._$".contains($0) }),
              let last = value.split(separator: ".").last, value.contains(".") else { return false }
        // "contact_name: acct.contactName" echoes its key as much as "name: user.name" does.
        func norm<S: StringProtocol>(_ s: S) -> String { s.lowercased().replacingOccurrences(of: "_", with: "") }
        return norm(last) == norm(key)
    }
    private static let tokenOnlyRE = PIIDetector.re("^" + Vault.tokenPattern + "$")
    private static let emailOnlyRE = PIIDetector.re("^" + PIIDetector.emailPattern + "$")

    static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    static func isTrivial(_ v: String) -> Bool {
        let s = v.trimmingCharacters(in: .whitespaces)
        if s.isEmpty || placeholders.contains(s.lowercased()) { return true }
        if s.allSatisfy({ "*•xX#_.".contains($0) }) { return true }   // "****", "________" (a blank form line)
        if s.hasPrefix("${") || s.hasPrefix("{{") || (s.hasPrefix("<") && s.hasSuffix(">")) { return true }
        if s.hasPrefix("$"), s.dropFirst().allSatisfy({ $0.isUppercase || $0 == "_" || $0.isNumber }) { return true }
        if matches(codeExpressionRE, s) { return true }   // `sig = req.headers[...]`, `key = process.env.KEY`
        return matches(tokenOnlyRE, s)   // already masked
    }

    static func looksLikeEmail(_ s: String) -> Bool {
        matches(emailOnlyRE, s)
    }

    static func looksLikeIdentifier(_ s: String) -> Bool {
        (1...64).contains(s.count) && s.allSatisfy { $0.isLetter || $0.isNumber || "._-@+".contains($0) }
    }

    // MARK: - Scanner

    private final class Scanner {
        let text: String
        let ns: NSString
        let u: [UInt16]
        var out: [PIIMatch] = []

        init(_ text: String) {
            self.text = text
            ns = text as NSString
            u = Array(text.utf16)
        }

        var full: NSRange { NSRange(location: 0, length: ns.length) }

        func emit(_ r: NSRange, _ kind: PIIKind) {
            guard r.location != NSNotFound, r.length > 0 else { return }
            out.append(PIIMatch(range: r, kind: kind, text: ns.substring(with: r), source: .field))
        }

        /// Username or email, whichever the value is (`%40` counts as `@`).
        func emitAccount(_ r: NSRange) {
            let s = ns.substring(with: r)
            emit(r, looksLikeEmail(s.removingPercentEncoding ?? s) ? .email : .user)
        }

        /// Memoised: logs repeat the same keys many times.
        private var classes: [String: KeyClass?] = [:]
        func classify(_ key: String) -> KeyClass? {
            if let cached = classes[key] { return cached }
            let c = FieldDetector.classify(key: key)
            classes[key] = c
            return c
        }

        // UTF-16 code units used by the parsers.
        static let quote: UInt16 = 34, apos: UInt16 = 39, backtick: UInt16 = 96, backslash: UInt16 = 92
        static let newline: UInt16 = 10, cr: UInt16 = 13, space: UInt16 = 32, tab: UInt16 = 9, hash: UInt16 = 35
        static let lbrace: UInt16 = 123, rbrace: UInt16 = 125, lbracket: UInt16 = 91, rbracket: UInt16 = 93
        static let lparen: UInt16 = 40, rparen: UInt16 = 41, comma: UInt16 = 44, colon: UInt16 = 58, equals: UInt16 = 61, gt: UInt16 = 62

        // MARK: Structures with their own syntax

        static let authRE = PIIDetector.re(#"(?i)(?<![\w-])(?:proxy-)?authorization\\?["']?\s*[:=]\s*\\?["']?(?:(bearer|basic|token|digest|negotiate|ntlm|bot|apikey|api-key|aws4-hmac-sha256|hmac|sso-key|key)\s+)?"#)
        /// Schemes whose credential is one token: `Bearer abc` ends at the first space.
        static let singleTokenSchemes: Set<String> = ["bearer", "basic", "token", "bot", "apikey", "api-key", "sso-key", "key"]
        static let cookieRE = PIIDetector.re(#"(?i)(?<![\w-])(?:set-)?cookies?\\?["']?\s*[:=]\s*\\?["']?"#)
        static let userinfoRE = PIIDetector.re(#"\b[a-zA-Z][a-zA-Z0-9+.\-]{1,20}://([^\s:/?#@"'<>\[\]]*)(?::([^\s/?#@"'<>]*))?@(?=[A-Za-z0-9\[])"#)
        static let curlUserRE = PIIDetector.re(#"(?:^|\s)(?:-u|--user)\s+['"]?([^\s:'"]+):([^\s'"]+)"#)
        static let privateKeyRE = PIIDetector.re(#"-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----([\s\S]*?)-----END [A-Z0-9 ]*PRIVATE KEY-----"#)
        static let homeDirRE = PIIDetector.re(#"(?:/Users/|/home/|\b[A-Za-z]:(?:\\\\|\\|/)Users(?:\\\\|\\|/))([^/\\\s"':;,)\]]+)"#)
        static let restPathRE = PIIDetector.re(#"/(?:users?|customers?|members?|profiles?|people|persons?|patients?|employees?|accounts?)/([^/\s?#"'<>&,;)\]]+)"#)
        static let userPhraseRE = PIIDetector.re(#"(?i)\b(?:user|customer|member|patient|account|uid)\b(?:[ _-]?id)?(?:\s+with\s+id)?\s*[#:=]?\s*['"]?([0-9]{2,}|[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\b"#)
        /// Kubernetes / ECS env lists: `- name: DB_PASSWORD` then `value: …` on the next line.
        static let envPairRE = PIIDetector.re(#"(?m)\bname:\s*["']?([A-Za-z_][\w.\-]*)["']?[ \t]*\r?\n[ \t]*value:[ \t]*"#)
        static let quotedUserRE = PIIDetector.re(#"(?i)\b(?:for|by|as|of)\s+user\s+["'“]([^"'”\s]{2,64})["'”]"#)
        /// Apache/nginx combined log: `IP - remoteuser [date] "GET …"`
        static let accessLogUserRE = PIIDetector.re(#"(?m)^\S+ \S+ ([^\s\[\]-][^\s\[\]]*) \[\d"#)
        static let adoUserRE = PIIDetector.re(#"(?i)(?<![\w])user id\s*=\s*([^;"'\n]+)"#)

        func specials() {
            for m in Self.authRE.matches(in: text, range: full) {
                let scheme = m.range(at: 1).location != NSNotFound ? ns.substring(with: m.range(at: 1)).lowercased() : ""
                if let r = valueRun(from: m.range.upperBound, oneToken: Self.singleTokenSchemes.contains(scheme)) { emit(r, .secret) }
            }
            for m in Self.cookieRE.matches(in: text, range: full) {
                if let r = valueRun(from: m.range.upperBound) { emit(r, .secret) }
            }
            for m in Self.userinfoRE.matches(in: text, range: full) {
                let userR = m.range(at: 1), passR = m.range(at: 2)
                let user = userR.length > 0 ? ns.substring(with: userR) : ""
                let hasPass = passR.location != NSNotFound && passR.length > 0
                if hasPass { emit(passR, .secret) }
                if !hasPass && user.count >= 16 && user.allSatisfy({ $0.isHexDigit }) {
                    emit(userR, .secret)                     // Sentry-style DSN key
                } else if !user.isEmpty && !isGenericAccount(user) && !isTrivial(user) {
                    emitAccount(userR)
                }
            }
            for m in Self.curlUserRE.matches(in: text, range: full) {
                let user = ns.substring(with: m.range(at: 1))
                if !isGenericAccount(user) { emit(m.range(at: 1), .user) }
                emit(m.range(at: 2), .secret)
            }
            for m in Self.privateKeyRE.matches(in: text, range: full) {
                emit(trimmed(m.range(at: 1)), .secret)
            }
            for m in Self.homeDirRE.matches(in: text, range: full) {
                let user = ns.substring(with: m.range(at: 1))
                if !isGenericAccount(user), !isTrivial(user), !user.hasPrefix("$"), !user.hasPrefix("%"), user != "~" { emit(m.range(at: 1), .user) }
            }
            for m in Self.restPathRE.matches(in: text, range: full) {
                let id = ns.substring(with: m.range(at: 1))
                guard !isGenericAccount(id), !isTrivial(id), let f = id.first, !":{<$*".contains(f) else { continue }
                emitAccount(m.range(at: 1))
            }
            for m in Self.userPhraseRE.matches(in: text, range: full) {
                emit(m.range(at: 1), .user)
            }
            for m in Self.envPairRE.matches(in: text, range: full) {
                let key = ns.substring(with: m.range(at: 1))
                guard let cls = classify(key),
                      let r = parseValue(at: m.range.upperBound, equalsStyle: false, cls: cls) else { continue }
                let value = ns.substring(with: r)
                if !isTrivial(value), let kind = resolve(cls, key: key, value: value) { emit(r, kind) }
            }
            for re in [Self.quotedUserRE, Self.accessLogUserRE] {
                for m in re.matches(in: text, range: full) {
                    let user = ns.substring(with: m.range(at: 1))
                    if !isGenericAccount(user) { emitAccount(m.range(at: 1)) }
                }
            }
            sqlInserts()
            for m in Self.adoUserRE.matches(in: text, range: full) {
                let r = trimmed(m.range(at: 1))
                if r.length > 0, !isGenericAccount(ns.substring(with: r)) { emit(r, .user) }
            }
        }

        // MARK: key = value, key: value, "key": "value"

        /// Quoted key (JSON, Python/Ruby dicts, JSON escaped inside a JSON string) or a bare key
        /// (logfmt, .env, YAML, headers, query strings, Python reprs), then `:`, `=` or `=>`.
        static let keyRE = PIIDetector.re(#"(?:(\\?["'])([A-Za-z_@$][\w.\- ]{0,62}?)\1|(?<![\w.\-$@/])([A-Za-z_][\w.\-]{0,62}))\s*(=>|:|=)(?![=:/])"#)

        func keyValues() {
            for m in Self.keyRE.matches(in: text, range: full) {
                let quoted = m.range(at: 2).location != NSNotFound
                let key = ns.substring(with: m.range(at: quoted ? 2 : 3))
                guard var cls = classify(key) ?? contextualClass(key: key, at: m.range.location) else { continue }
                if cls == .ambiguousName, let parent = parentKey(before: m.range.location) {
                    // {"customer": {"name": …}} is a person; {"items": [{"name": …}]} is not.
                    if isPersonContainer(parent) { cls = .kind(.name) } else if !neutralContainers.contains(normalisedKey(parent)) { continue }
                }
                let sep = ns.substring(with: m.range(at: 4))
                if !quoted && sep == ":" && isProse(keyAt: m.range(at: 3)) { continue }
                guard let r = parseValue(at: m.range.upperBound, equalsStyle: sep == "=", cls: cls) else { continue }
                let value = ns.substring(with: r)
                guard !isTrivial(value), !echoesKey(value, key: key) else { continue }
                if !quoted && sep == ":", let first = value.split(separator: " ").first,
                   FieldDetector.proseWords.contains(first.lowercased()) { continue }   // "password: the one you set"
                if let kind = resolve(cls, key: key, value: value) { emit(r, kind) }
            }
        }

        /// "within a session: the same value": a bare `key:` right after an article is a sentence, not a field.
        func isProse(keyAt r: NSRange) -> Bool {
            var j = r.location - 1
            while j >= 0, u[j] == Self.space { j -= 1 }
            guard j < r.location - 1 else { return false }   // no space before the key
            let end = j + 1
            while j >= 0, let s = Unicode.Scalar(u[j]), CharacterSet.letters.contains(s) { j -= 1 }
            guard end - j - 1 > 0 else { return false }
            let word = ns.substring(with: NSRange(location: j + 1, length: end - j - 1)).lowercased()
            return FieldDetector.articles.contains(word)
        }

        // MARK: Parent context

        /// Keys that only mean something inside a parent: `id` in a customer, `city` in an address.
        func contextualClass(key: String, at pos: Int) -> KeyClass? {
            let t = FieldDetector.tokens(key)
            let isID = t == ["id"] || t == ["uuid"] || t == ["guid"] || t == ["handle"]
            let isAddressPart = t.count == 1 && FieldDetector.addressParts.contains(t[0])
            guard isID || isAddressPart, let parent = parentKey(before: pos) else { return nil }
            if isID && isPersonContainer(parent) { return .kind(.user) }
            if isAddressPart, case .kind(.address)? = classify(parent) { return .kind(.address) }
            return nil
        }

        let neutralContainers: Set<String> = [
            "data", "result", "results", "payload", "body", "attributes", "attrs", "properties", "props", "record", "records",
            "row", "rows", "entry", "entries", "object", "response", "request", "params", "values", "fields", "details", "info",
            "profile", "me", "self", "account", "identity", "claims", "context", "extra", "meta", "metadata", "args", "kwargs",
        ]

        func normalisedKey(_ k: String) -> String { FieldDetector.tokens(k).joined() }

        func isPersonContainer(_ key: String) -> Bool {
            let t = FieldDetector.tokens(key).map { $0.count > 3 && $0.hasSuffix("s") ? String($0.dropLast()) : $0 }
            let words = Set(t)
            return words.isDisjoint(with: FieldDetector.notAPerson) && !words.isDisjoint(with: FieldDetector.personNouns)
        }

        /// The key (or constructor name) of the innermost object, array or call that contains `pos`.
        /// `{"customer": {"id": 1}}` -> "customer"; `[{"name": …}]` under "items" -> "items"; `User(id=1)` -> "User".
        func parentKey(before pos: Int) -> String? {
            var depth = 0
            var j = pos - 1
            let limit = max(0, pos - 8000)
            while j >= limit {
                let ch = u[j]
                if ch == Self.rbrace || ch == Self.rbracket || ch == Self.rparen { depth += 1 }
                else if ch == Self.lbrace || ch == Self.lbracket || ch == Self.lparen {
                    if depth > 0 { depth -= 1; j -= 1; continue }
                    var k = j - 1
                    while k >= 0, u[k] == Self.space || u[k] == Self.tab || u[k] == Self.newline || u[k] == Self.cr { k -= 1 }
                    guard k >= 0 else { return nil }
                    if ch == Self.lparen { return identifier(endingAt: k) }          // User(…)
                    if u[k] == Self.colon || u[k] == Self.equals {                   // key: {  key = {  key => {
                        var e = k - 1
                        if u[k] == Self.equals, e >= 0, u[e] == Self.gt { e -= 1 }
                        while e >= 0, u[e] == Self.space || u[e] == Self.tab { e -= 1 }
                        guard e >= 0 else { return nil }
                        if u[e] == Self.quote || u[e] == Self.apos {
                            let q = u[e]
                            var b = e - 1
                            while b >= 0, u[b] != q, u[b] != Self.newline { b -= 1 }
                            return b >= 0 && u[b] == q ? ns.substring(with: NSRange(location: b + 1, length: e - b - 1)) : nil
                        }
                        return identifier(endingAt: e)
                    }
                    // An element of an array: keep walking out to the array's own key.
                    if u[k] == Self.lbracket || u[k] == Self.comma || ch == Self.lbracket { j -= 1; continue }
                    return nil
                }
                j -= 1
            }
            return nil
        }

        func identifier(endingAt e: Int) -> String? {
            var b = e
            while b >= 0, let s = Unicode.Scalar(u[b]), CharacterSet.alphanumerics.contains(s) || s == "_" || s == "-" || s == "." { b -= 1 }
            return b < e ? ns.substring(with: NSRange(location: b + 1, length: e - b)) : nil
        }

        // MARK: SQL

        static let sqlInsertRE = PIIDetector.re(#"(?is)\binsert\s+into\s+[\w."`\[\]]+\s*\(([^)]*)\)\s*values\s*"#)

        /// INSERT INTO customers (id, name, email) VALUES (1, 'daniel o''brien', 'd@example.com'), (…)
        func sqlInserts() {
            for m in Self.sqlInsertRE.matches(in: text, range: full) {
                let columns = ns.substring(with: m.range(at: 1)).split(separator: ",")
                    .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n\r\"`[]")) }
                let colClasses = columns.map { col -> KeyClass? in
                    let t = FieldDetector.tokens(col)
                    if t == ["id"] {
                        // `id` in a people table is the person's ID.
                        let table = ns.substring(with: m.range).lowercased()
                        return ["user", "customer", "member", "patient", "employee", "people", "person", "contact", "account"]
                            .contains(where: table.contains) ? .kind(.user) : nil
                    }
                    return classify(col)
                }
                var i = m.range.upperBound
                tuples: while true {
                    skipSpace(&i)
                    guard i < u.count, u[i] == Self.lparen else { break }
                    i += 1
                    var col = 0
                    while i < u.count {
                        skipSpace(&i)
                        let r = sqlValue(at: &i)
                        if col < colClasses.count, let cls = colClasses[col], r.length > 0 {
                            let value = ns.substring(with: r)
                            if !isTrivial(value), let kind = resolve(cls, key: columns[col], value: value) { emit(r, kind) }
                        }
                        col += 1
                        skipSpace(&i)
                        guard i < u.count else { break tuples }
                        if u[i] == Self.comma { i += 1; continue }
                        if u[i] == Self.rparen { i += 1; break }
                        break tuples
                    }
                    skipSpace(&i)
                    if i < u.count, u[i] == Self.comma { i += 1 } else { break }
                }
            }
        }

        func skipSpace(_ i: inout Int) {
            while i < u.count, let s = Unicode.Scalar(u[i]), CharacterSet.whitespacesAndNewlines.contains(s) { i += 1 }
        }

        /// One SQL value starting at `i`: 'quoted' (with '' escapes) or bare up to the next `,` or `)`
        /// outside parentheses. Leaves `i` just past it.
        func sqlValue(at i: inout Int) -> NSRange {
            if u[i] == Self.apos {
                var j = i + 1
                while j < u.count {
                    if u[j] == Self.apos { if j + 1 < u.count && u[j + 1] == Self.apos { j += 2; continue } else { break } }
                    j += 1
                }
                defer { i = j + 1 }
                return NSRange(location: i + 1, length: j - i - 1)
            }
            var j = i
            var depth = 0
            while j < u.count, depth > 0 || (u[j] != Self.comma && u[j] != Self.rparen) {
                if u[j] == Self.lparen { depth += 1 } else if u[j] == Self.rparen { depth -= 1 }
                j += 1
            }
            defer { i = j }
            return trimmed(NSRange(location: i, length: j - i))
        }

        static let codeRefRE = PIIDetector.re(#"\.[A-Za-z]*_"#)
        static let nextKeyRE = PIIDetector.re(#"\s+[A-Za-z_][\w.\-]*\s*[:=]"#)

        /// Decides the final kind for a value, or nil if it doesn't look like what the key promised.
        func resolve(_ cls: KeyClass, key: String, value v: String) -> PIIKind? {
            let digits = v.filter(\.isNumber).count
            switch cls {
            case .ambiguousName:
                if looksLikeEmail(v) { return .email }
                return looksLikePersonName(v) ? .name : nil
            case .userOrName:
                if looksLikeEmail(v) { return .email }
                if looksLikePersonName(v) && v.contains(" ") { return .name }
                // `customer=cust.stripe_id` is code, not a username.
                if FieldDetector.matches(Self.codeRefRE, v) { return nil }
                if looksLikeIdentifier(v) && !isGenericAccount(v) { return .user }
                return nil
            case .kind(let kind):
                switch kind {
                case .name, .user:
                    if looksLikeEmail(v) { return .email }
                    if kind == .user && isGenericAccount(v) { return nil }
                    return kind
                case .phone:
                    return digits >= 6 ? .phone : nil
                case .ip:
                    return (digits > 0 || v.contains(":")) && !v.contains(" ") ? .ip : nil
                case .dob, .govID, .card:
                    return digits >= 2 ? kind : nil
                case .address:
                    let k = FieldDetector.tokens(key).joined()
                    if k.contains("zip") || k.contains("post") { return digits > 0 ? .address : nil }
                    if FieldDetector.addressParts.contains(k) { return v.contains(where: \.isLetter) || digits > 0 ? .address : nil }
                    return v.contains(where: \.isLetter) && v.contains(" ") ? .address : nil
                default:
                    return kind
                }
            }
        }

        /// Range of the value that starts at `i` (after optional spaces), or nil for objects, arrays and nothing.
        func parseValue(at start: Int, equalsStyle: Bool, cls: KeyClass) -> NSRange? {
            var i = start
            while i < u.count, u[i] == Self.space || u[i] == Self.tab { i += 1 }
            guard i < u.count else { return nil }
            let c = u[i]

            // \"value\" inside a JSON-encoded string
            if c == Self.backslash, i + 1 < u.count, u[i + 1] == Self.quote {
                var j = i + 2
                while j + 1 < u.count, !(u[j] == Self.backslash && u[j + 1] == Self.quote), u[j] != Self.newline { j += 1 }
                return j + 1 < u.count && u[j] == Self.backslash ? NSRange(location: i + 2, length: j - i - 2) : nil
            }
            // "value", 'value', `value`
            if c == Self.quote || c == Self.apos || c == Self.backtick {
                var j = i + 1
                while j < u.count, u[j] != c, u[j] != Self.newline, j - i < 2000 {
                    if u[j] == Self.backslash { j += 1 }
                    j += 1
                }
                guard j < u.count, u[j] == c else { return nil }
                return NSRange(location: i + 1, length: j - i - 1)
            }
            if c == Self.lbrace || c == Self.lbracket || c == Self.newline || c == Self.cr { return nil }

            // Unquoted. `=` (logfmt, .env, query strings): one word. `:` (YAML, headers, prose): rest of the
            // line, cut at the next `key:`/`key=` and at list punctuation. Secrets never contain spaces.
            let oneWord = equalsStyle || cls == .kind(.secret) || cls == .kind(.user) || cls == .kind(.ip) || cls == .kind(.email)
            var j = i
            while j < u.count {
                let ch = u[j]
                if ch == Self.newline || ch == Self.cr { break }
                if let s = Unicode.Scalar(ch) {
                    if oneWord && (ch == Self.space || ch == Self.tab || "&,;)]}\"'<>|".unicodeScalars.contains(s)) { break }
                    if !oneWord && (ch == Self.tab || ",;)]}\"|".unicodeScalars.contains(s)) { break }
                    if !oneWord && ch == Self.hash && j > i && u[j - 1] == Self.space { break }   // " # comment"
                }
                j += 1
            }
            var r = NSRange(location: i, length: j - i)
            if !oneWord, r.length > 0 {
                // "dobrien action: login" -> "dobrien"
                if let cut = Self.nextKeyRE.firstMatch(in: text, range: r) {
                    r.length = cut.range.location - r.location
                }
            }
            r = trimmed(r, extra: ".,;:")
            return r.length > 0 ? r : nil
        }

        /// Raw run until end of line or a closing quote (Authorization, Cookie values).
        /// A trailing `)` is dropped: `(Authorization: Bearer abc)`.
        /// Stops at a tab too: in a pasted table the next cell is something else.
        func valueRun(from start: Int, oneToken: Bool = false) -> NSRange? {
            var start = start
            while start < u.count, u[start] == Self.space { start += 1 }
            // `Cookie:, X-Api-Key:` lists header names with no value.
            guard start < u.count, u[start] != Self.lbrace, u[start] != Self.lbracket,
                  u[start] != Self.comma, u[start] != 59 /* ; */ else { return nil }
            var j = start
            while j < u.count {
                let ch = u[j]
                if ch == Self.newline || ch == Self.cr || ch == Self.quote || ch == Self.apos || ch == Self.tab { break }
                if oneToken && ch == Self.space { break }
                if ch == Self.backslash, j + 1 < u.count, u[j + 1] == Self.quote { break }
                j += 1
            }
            let r = trimmed(NSRange(location: start, length: j - start), extra: ",;)")
            guard r.length > 0, !isTrivial(ns.substring(with: r)) else { return nil }
            return r
        }

        func trimmed(_ r: NSRange, extra: String = "") -> NSRange {
            var lo = r.location, hi = r.location + r.length
            func strip(_ ch: UInt16) -> Bool {
                guard let s = Unicode.Scalar(ch) else { return false }
                return CharacterSet.whitespacesAndNewlines.contains(s) || extra.unicodeScalars.contains(s)
            }
            while lo < hi, strip(u[lo]) { lo += 1 }
            while hi > lo, strip(u[hi - 1]) { hi -= 1 }
            return NSRange(location: lo, length: hi - lo)
        }

    }
}
