import Foundation

/// Decides which GitHub release, if any, to offer as an update. Kept apart from the app so it can be tested.
public enum UpdateChoice {
    public struct Release: Equatable {
        public let tag: String
        public let page: URL
        public let prerelease: Bool
        public let published: Date

        public init(tag: String, page: URL, prerelease: Bool, published: Date) {
            self.tag = tag
            self.page = page
            self.prerelease = prerelease
            self.published = published
        }

        /// "v0.3.4" → "0.3.4"; nil for anything that isn't a release tag.
        public var version: String? {
            guard !prerelease, tag.hasPrefix("v"), tag.dropFirst().first?.isNumber == true else { return nil }
            return String(tag.dropFirst())
        }

        /// "nightly-20261221-0300" → "20261221.0300", the build number that nightly carries.
        public var nightlyBuild: String? { UpdateChoice.nightlyBuild(tag: tag) }
    }

    public static func nightlyBuild(tag: String) -> String? {
        let parts = tag.split(separator: "-")
        guard parts.count == 3, parts[0] == "nightly", parts[1].count == 8, parts[2].count == 4,
              (parts[1] + parts[2]).allSatisfy(\.isASCII), (parts[1] + parts[2]).allSatisfy(\.isNumber) else { return nil }
        return "\(parts[1]).\(parts[2])"
    }

    /// "20261221.0300" → "nightly-20261221-0300".
    public static func nightlyTag(build: String) -> String? {
        let tag = "nightly-" + build.replacingOccurrences(of: ".", with: "-")
        return nightlyBuild(tag: tag) == build ? tag : nil
    }

    /// Compares dotted version numbers: "0.10.0" is newer than "0.9.3".
    public static func isVersion(_ a: String, newerThan b: String) -> Bool {
        let parse = { (s: String) in s.split(separator: ".").map { Int($0) ?? 0 } }
        let x = parse(a), y = parse(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    /// The release to offer to a build of `version` (with `nightlyBuild` set if it is a nightly), or nil.
    /// Releases are always offered when newer. With `includeNightlies`, so is a nightly built after this
    /// build; if both are newer, the more recent one wins.
    public static func pick(from releases: [Release], version: String, nightlyBuild: String?, includeNightlies: Bool) -> Release? {
        let stable = releases.filter { $0.version != nil }
            .max { isVersion($1.version!, newerThan: $0.version!) }
        let nightly = includeNightlies
            ? releases.filter { $0.prerelease && $0.nightlyBuild != nil }.max { $0.nightlyBuild! < $1.nightlyBuild! }
            : nil

        let newerStable = stable.flatMap { isVersion($0.version!, newerThan: version) ? $0 : nil }
        let newerNightly = nightly.flatMap { candidate -> Release? in
            if let mine = nightlyBuild { return candidate.nightlyBuild! > mine ? candidate : nil }
            // On a release: newer if it was built after that release came out. A release too old
            // to be in the list is older than any nightly that is.
            guard let mine = releases.first(where: { $0.version == version }) else { return candidate }
            return candidate.published > mine.published ? candidate : nil
        }

        switch (newerStable, newerNightly) {
        case let (s?, n?): return n.published > s.published ? n : s
        case let (s, n): return s ?? n
        }
    }
}
