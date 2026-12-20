import Foundation

/// macOS's word list (/usr/share/dict/web2, 235k words) tells everyday words from names: it lists
/// "grantor" and "notary" only in lowercase, but "Mike" and "Tracy" capitalised. Loaded on first use
/// (NameModel.warmUp does it in the background) as hashes of the words, about 4 MB.
enum Lexicon {
    private static let web2 = load("/usr/share/dict/web2")
    private static let propernames = load("/usr/share/dict/propernames")

    private static func load(_ path: String) -> Set<Int> {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped) else { return [] }
        var set = Set<Int>(minimumCapacity: 240_000)
        data.withUnsafeBytes { (all: UnsafeRawBufferPointer) in
            var start = 0
            for i in 0...all.count where i == all.count || all[i] == UInt8(ascii: "\n") {
                if i > start { set.insert(hash(UnsafeRawBufferPointer(rebasing: all[start..<i]))) }
                start = i + 1
            }
        }
        return set
    }

    private static func hash(_ bytes: UnsafeRawBufferPointer) -> Int {
        var h = Hasher()
        h.combine(bytes: bytes)
        return h.finalize()
    }

    private static func hash(_ word: String) -> Int {
        var word = word
        return word.withUTF8 { hash(UnsafeRawBufferPointer($0)) }
    }

    /// "Grantor", "Notary", "Gauze" (or "daemon", "patient"): an everyday word with no proper-noun
    /// entry, and not a common name ("Pearl", "Will" and "Green" are names too, and so is "robin" in a
    /// lowercase chat). False when the word list is missing.
    static func isEverydayWord(_ w: String) -> Bool {
        guard w.count >= 3, let first = w.first, first.isLetter,
              w.dropFirst().allSatisfy({ $0.isLowercase && $0.isASCII }) else { return false }
        let lower = w.lowercased()
        let capitalised = lower.prefix(1).uppercased() + lower.dropFirst()
        return !PIIDetector.namesThatAreWords.contains(lower) && web2.contains(hash(lower))
            && !web2.contains(hash(capitalised)) && !propernames.contains(hash(capitalised))
    }

    /// "Tom", "Kate": listed in macOS's first-name list (/usr/share/dict/propernames, about 1300 names).
    static func isFirstName(_ w: String) -> Bool {
        guard w.count >= 2, w.first?.isUppercase == true, w.dropFirst().allSatisfy({ $0.isLowercase }) else { return false }
        return propernames.contains(hash(w))
    }

    /// Builds the word sets now, off the paste path.
    static func load() { _ = web2.count + propernames.count }
}
