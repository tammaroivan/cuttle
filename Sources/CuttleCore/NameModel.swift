import Foundation
import NaturalLanguage

/// Finds names, which need reading rather than patterns. PIIDetector uses one instead of NLTagger when
/// it's set.
public protocol EntityFinder: Sendable {
    /// UTF-16 ranges and what they are (PIIDetector uses the .name ones), or nil when the finder
    /// can't answer (not loaded, text too long), in which case PIIDetector falls back to NLTagger.
    func entities(in text: String) -> [(range: NSRange, kind: PIIKind)]?
}

/// A Create ML word tagger trained on top of the OS's built-in BERT embeddings: about 1.5 MB on disk;
/// the language model itself ships with macOS. Trained to label words NAME, ADDRESS, ID, USER or O;
/// only NAME is used, since Cuttle's rules find the others better.
@available(macOS 14, *)
public final class NameModel: EntityFinder, @unchecked Sendable {
    /// One NLModel only runs one prediction at a time, so a few run side by side over the lines.
    /// They share macOS's embedding: more instances cost almost no memory.
    private let models: [NLModel]
    private let locks: [NSLock]
    /// A word is a name when the model gives NAME at least this probability.
    public let threshold: Double
    /// Longer text (a big log) is left to NLTagger: the model costs about 0.7 ms per word, so this is
    /// a few seconds of background work on copy.
    static let maxLength = 50_000

    public init(contentsOf url: URL, threshold: Double = 0.7) throws {
        let n = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
        models = try (0..<n).map { _ in try NLModel(contentsOf: url) }
        locks = models.map { _ in NSLock() }
        self.threshold = threshold
    }

    /// Set by a successful warmUp; until then `entities` answers nil and PIIDetector uses NLTagger.
    private let readyLock = NSLock()
    private var ready = false

    /// Loads the OS embedding now, so the first paste isn't the slow one. False if the model can't run
    /// because macOS hasn't downloaded the embedding: the model still answers then, but finds nothing.
    @discardableResult
    public func warmUp() -> Bool {
        guard NLContextualEmbedding(script: .latin)?.hasAvailableAssets == true else { return false }
        var ok = true
        DispatchQueue.concurrentPerform(iterations: models.count) { i in
            let r = locks[i].withLock { models[i].predictedLabelHypotheses(forTokens: ["Hello", "John"], maximumCount: 1) }
            if r.isEmpty { locks[0].withLock { ok = false } }
        }
        readyLock.withLock { ready = ok }
        return ok
    }

    public func entities(in text: String) -> [(range: NSRange, kind: PIIKind)]? {
        let ns = text as NSString
        guard readyLock.withLock({ ready }), ns.length <= Self.maxLength else { return nil }
        // Line by line, as it was trained; the embedding's window is limited, so long lines go in chunks.
        let tok = NLTokenizer(unit: .word)
        tok.string = text
        var chunks: [[NSRange]] = []
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byLines, .substringNotRequired]) { _, line, _, _ in
            guard let lr = Range(line, in: text) else { return }
            let words = tok.tokens(for: lr).map { NSRange($0, in: text) }
            stride(from: 0, to: words.count, by: 100).forEach { chunks.append(Array(words[$0..<min($0 + 100, words.count)])) }
        }
        guard !chunks.isEmpty else { return [] }

        // Contiguous slices, one per model instance.
        var labels = [[PIIKind?]?](repeating: nil, count: chunks.count)
        let workers = min(models.count, chunks.count)
        let per = (chunks.count + workers - 1) / workers
        let resultLock = NSLock()
        DispatchQueue.concurrentPerform(iterations: workers) { w in
            let lo = w * per, hi = min(lo + per, chunks.count)
            guard lo < hi else { return }
            for c in lo..<hi {
                let words = chunks[c].map { ns.substring(with: $0) }
                let hyps = locks[w].withLock { models[w].predictedLabelHypotheses(forTokens: words, maximumCount: 5) }
                guard hyps.count == words.count else { continue }   // leaves the row nil: the model failed
                var row = hyps.map { ($0["NAME"] ?? 0) >= threshold ? PIIKind.name : nil }
                Self.extendNames(&row, words: words, ranges: chunks[c], in: ns)
                resultLock.withLock { labels[c] = row }
            }
        }

        var out: [(range: NSRange, kind: PIIKind)] = []
        for (chunk, row) in zip(chunks, labels) {
            guard let row else { return nil }   // the model failed (embedding unavailable)
            for (r, kind) in zip(chunk, row) {
                guard let kind else { continue }
                // Join the words of one name: "Mary Anne", "Mary J. Smith", "Mei-Ling".
                if let last = out.last, last.kind == kind, Self.sameName(last.range, r, in: ns) {
                    out[out.count - 1].range = NSUnionRange(last.range, r)
                } else {
                    out.append((r, kind))
                }
            }
        }
        return out
    }

    /// The model can be sure of a surname and unsure of the first name before it ("ask Tom Okafor"
    /// gives Okafor 0.82, Tom 0.20). A known first name right next to a flagged name joins it.
    public static func extendNames(_ row: inout [PIIKind?], words: [String], ranges: [NSRange], in ns: NSString) {
        for i in row.indices where row[i] == nil && Lexicon.isFirstName(words[i]) {
            let next = i + 1 < row.count && row[i + 1] == .name && sameName(ranges[i], ranges[i + 1], in: ns)
            let prev = i > 0 && row[i - 1] == .name && sameName(ranges[i - 1], ranges[i], in: ns)
            if next || prev { row[i] = .name }
        }
    }

    /// Two words of one name: at most two characters apart, and only spaces, dots, hyphens or
    /// apostrophes between them. Not a comma ("Kate, Tom" are two people) or a line break.
    static func sameName(_ a: NSRange, _ b: NSRange, in ns: NSString) -> Bool {
        let gap = b.location - NSMaxRange(a)
        guard (0...2).contains(gap) else { return false }
        return ns.substring(with: NSRange(location: NSMaxRange(a), length: gap)).allSatisfy { " .-'’".contains($0) }
    }
}

/// Runs a finder ahead of time, when text lands on the clipboard, so ⌘V doesn't wait for it.
public final class EntityCache: EntityFinder, @unchecked Sendable {
    private var finder: (any EntityFinder)?
    private let lock = NSLock()
    private var text: String?
    private var result: [(range: NSRange, kind: PIIKind)]??
    private var running: DispatchGroup?
    private let queue = DispatchQueue(label: "cuttle.entities", qos: .userInitiated)
    /// How long a paste waits for a run already in progress before giving up on the model.
    private let wait: TimeInterval = 0.4
    /// Text that wasn't prepared is only run at paste time when it's this short (about half a second).
    private let inlineLimit = 8_000

    public init(_ finder: any EntityFinder) {
        self.finder = finder
    }

    /// Loads the finder in the background (a model takes most of a second); until then, and if `load`
    /// returns nil, pastes fall back to NLTagger. Runs queued behind it wait for it.
    public init(loading load: @escaping @Sendable () -> (any EntityFinder)?) {
        queue.async {
            let finder = load()
            self.lock.withLock { self.finder = finder }
        }
    }

    /// Starts on `text` in the background, unless it's already done or running.
    public func prepare(_ text: String) {
        lock.lock()
        defer { lock.unlock() }
        guard text != self.text else { return }
        self.text = text
        result = nil
        let group = DispatchGroup()
        running = group
        group.enter()
        queue.async {
            // Copied again since: skip this one, so a run for the latest copy isn't stuck behind it.
            let finder = self.lock.withLock { self.text == text ? self.finder : nil }
            let r = finder?.entities(in: text)
            self.lock.withLock {
                guard self.text == text else { return }
                // No answer (the model isn't ready yet): forget the text, so a paste asks again.
                if let r { self.result = .some(r) } else { self.text = nil }
            }
            group.leave()
        }
    }

    /// Drops the last copied text and its result (on pause, and when Cuttle forgets values).
    public func clear() {
        lock.withLock {
            text = nil
            result = nil
            running = nil
        }
    }

    public func entities(in text: String) -> [(range: NSRange, kind: PIIKind)]? {
        lock.lock()
        if text == self.text, let r = result {
            lock.unlock()
            return r
        }
        let group = text == self.text ? running : nil
        let finder = self.finder
        lock.unlock()
        if let group {
            // Copied a moment ago: the run is nearly done.
            guard group.wait(timeout: .now() + wait) == .success else { return nil }
            return lock.withLock { text == self.text ? result ?? nil : nil }
        }
        // Not seen on the clipboard (a fresh write, a test): run it now, if that's quick.
        return (text as NSString).length <= inlineLimit ? finder?.entities(in: text) : nil
    }
}
