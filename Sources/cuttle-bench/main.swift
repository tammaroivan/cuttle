import CuttleCore
import Foundation

// cuttle-bench: measures what Cuttle catches on the sample logs in Benchmarks/corpus.
//
// Corpus files are plain text with inline annotations:
//   {{EMAIL:jane@example.com}}   a value that must be masked (the kind is informational)
//   {{keep:checkout-service}}    a value that must NOT be masked (counts as a false positive if it is)
// The first line, if it starts with "## ", is the sample's title.
//
// Usage:
//   swift run cuttle-bench [corpus-dir] [--markdown docs/ACCURACY.md] [--samples Benchmarks/samples]
//                          [--min-recall 0.95] [--max-fp 0] [--verbose]

struct Span { let range: NSRange; let label: String; let value: String }

struct Sample {
    let file: String
    let title: String
    let text: String
    let expected: [Span]
    let keep: [Span]

    /// `{{KIND:value}}` must be masked, `{{keep:value}}` must not.
    static let markupRE = try! NSRegularExpression(pattern: #"\{\{([A-Za-z]+):(.*?)\}\}"#, options: [.dotMatchesLineSeparators])

    init(file: String, raw: String) {
        self.file = file
        var body = raw
        var title = file
        if body.hasPrefix("## "), let nl = body.firstIndex(of: "\n") {
            title = String(body[body.index(body.startIndex, offsetBy: 3)..<nl]).trimmingCharacters(in: .whitespaces)
            body = String(body[body.index(after: nl)...])
        }
        self.title = title
        let ns = body as NSString
        let out = NSMutableString()
        var expected: [Span] = [], keep: [Span] = []
        var cursor = 0
        for m in Self.markupRE.matches(in: body, range: NSRange(body.startIndex..., in: body)) {
            out.append(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            let label = ns.substring(with: m.range(at: 1))
            let value = ns.substring(with: m.range(at: 2))
            let span = Span(range: NSRange(location: out.length, length: (value as NSString).length), label: label, value: value)
            if label.lowercased() == "keep" { keep.append(span) } else { expected.append(span) }
            out.append(value)
            cursor = m.range.location + m.range.length
        }
        out.append(ns.substring(from: cursor))
        text = out as String
        self.expected = expected
        self.keep = keep
    }
}

struct Score {
    let expected: Int
    let missed: [Span]
    let leaked: [Span]
    var caught: Int { expected - missed.count }
    var falsePositives: Int { leaked.count }
}

func score(_ sample: Sample, _ config: DetectorConfig) -> Score {
    var covered = IndexSet()
    for m in PIIDetector.detect(in: sample.text, config: config) { covered.insert(integersIn: Range(m.range)!) }
    return Score(expected: sample.expected.count,
                 missed: sample.expected.filter { !covered.contains(integersIn: Range($0.range)!) },
                 leaked: sample.keep.filter { covered.intersects(integersIn: Range($0.range)!) })
}

func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

func fail(_ message: String, code: Int32) -> Never {
    printError(message)
    exit(code)
}

// MARK: - Arguments

var args = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    let v = args[i + 1]
    args.removeSubrange(i...(i + 1))
    return v
}
// `--mask FILE`: print what the app would paste for FILE (default settings), then each replacement.
if let maskPath = option("--mask") {
    guard let text = try? String(contentsOfFile: maskPath, encoding: .utf8) else { fail("Can't read \(maskPath)", code: 2) }
    let result = Masker(options: { MaskOptions(keepEmailDomain: true) }).mask(text)
    print(result.text)
    print("\n--- \(result.items.count) replaced ---")
    for item in result.items { print("\(item.placeholder)\t\(item.original)") }
    exit(0)
}
let markdownPath = option("--markdown")
let samplesPath = option("--samples")
let minRecall = option("--min-recall").flatMap(Double.init)
let maxFP = option("--max-fp").flatMap(Int.init)
let verbose = args.contains("--verbose")
args.removeAll { $0 == "--verbose" }
let corpusDir = args.first ?? "Benchmarks/corpus"

let fm = FileManager.default
guard let files = try? fm.contentsOfDirectory(atPath: corpusDir).filter({ $0.hasSuffix(".txt") }).sorted(), !files.isEmpty else {
    fail("No .txt files in \(corpusDir)", code: 2)
}
let samples = files.map { Sample(file: $0, raw: try! String(contentsOfFile: corpusDir + "/" + $0, encoding: .utf8)) }

if let samplesPath {
    try? fm.createDirectory(atPath: samplesPath, withIntermediateDirectories: true)
    for s in samples {
        try! s.text.write(toFile: samplesPath + "/" + s.file.replacingOccurrences(of: ".txt", with: ".log"), atomically: true, encoding: .utf8)
    }
}

// Baseline = the value-only approach most maskers use (regex + Apple NLTagger + data detectors).
let baseline = DetectorConfig(fieldMasking: false)
let cuttle = DetectorConfig(fieldMasking: true)

struct Row { let sample: Sample; let base: Score; let full: Score }
let rows = samples.map { Row(sample: $0, base: score($0, baseline), full: score($0, cuttle)) }

func pct(_ a: Int, _ b: Int) -> String { b == 0 ? "–" : String(format: "%.0f%%", 100 * Double(a) / Double(b)) }

var md = """
# Accuracy

Generated by `swift run cuttle-bench --markdown docs/ACCURACY.md` from the annotated samples in
[`Benchmarks/corpus`](../Benchmarks/corpus). Plain copies you can paste into the app are in
[`Benchmarks/samples`](../Benchmarks/samples). All names, emails, keys and numbers in them are made up.

- **Values**: personal or secret values annotated in the sample.
- **Value-only**: what you get from regex, Apple's `NLTagger` and `NSDataDetector` alone, the approach most
  clipboard maskers use. This was Cuttle 0.1.
- **Cuttle**: the same plus field-aware masking (JSON keys, logfmt, `.env`, headers, connection strings,
  home directories, REST paths).
- **False positives**: values annotated as safe (service names, hostnames, log levels…) that got masked anyway.

A value counts as caught only if every character of it is masked.

**Read this before quoting the numbers.** Samples 01–13 were written alongside the detector, so it is tuned
to them and they work as a regression test. The *held-out* sample was written afterwards and not tuned
against; its score is the better guide to how Cuttle does on formats nobody has looked at yet.


"""
md += "| Sample | Values | Value-only | Cuttle | False positives |\n|---|---:|---:|---:|---:|\n"
var tE = 0, tB = 0, tF = 0, tFP = 0, tK = 0
for r in rows {
    let n = r.sample.expected.count
    tE += n; tB += r.base.caught; tF += r.full.caught; tFP += r.full.falsePositives; tK += r.sample.keep.count
    md += "| \(r.sample.title) | \(n) | \(r.base.caught) (\(pct(r.base.caught, n))) | **\(r.full.caught) (\(pct(r.full.caught, n)))** | \(r.full.falsePositives) of \(r.sample.keep.count) |\n"
}
md += "| **Total** | **\(tE)** | **\(tB) (\(pct(tB, tE)))** | **\(tF) (\(pct(tF, tE)))** | **\(tFP) of \(tK)** |\n\n"

// Per kind
var byKind: [String: (n: Int, base: Int, full: Int)] = [:]
for r in rows {
    let baseMissed = Set(r.base.missed.map { $0.range.location })
    let fullMissed = Set(r.full.missed.map { $0.range.location })
    for e in r.sample.expected {
        var k = byKind[e.label.uppercased(), default: (0, 0, 0)]
        k.n += 1
        if !baseMissed.contains(e.range.location) { k.base += 1 }
        if !fullMissed.contains(e.range.location) { k.full += 1 }
        byKind[e.label.uppercased()] = k
    }
}
md += "### By kind\n\n| Kind | Values | Value-only | Cuttle |\n|---|---:|---:|---:|\n"
for (k, v) in byKind.sorted(by: { $0.value.n > $1.value.n }) {
    md += "| `\(k)` | \(v.n) | \(pct(v.base, v.n)) | \(pct(v.full, v.n)) |\n"
}

let misses = rows.flatMap { r in r.full.missed.map { (r.sample.title, $0) } }
let leaks = rows.flatMap { r in r.full.leaked.map { (r.sample.title, $0) } }
md += "\n### Still missed\n\n"
if misses.isEmpty { md += "Nothing in this corpus.\n" }
for (title, s) in misses { md += "- \(title): `\(s.label)` `\(s.value.replacingOccurrences(of: "\n", with: "⏎"))`\n" }
md += "\n### Masked but shouldn't be\n\n"
if leaks.isEmpty { md += "Nothing in this corpus.\n" }
for (title, s) in leaks { md += "- \(title): `\(s.value)`\n" }
md += "\nThese numbers come from a small hand-written corpus, so read them as a regression test, not a guarantee. "
md += "Found a log format Cuttle misses? Add a sample to `Benchmarks/corpus` and open a PR.\n"

if let markdownPath {
    try! md.write(toFile: markdownPath, atomically: true, encoding: .utf8)
}
print(md)

if verbose {
    for r in rows {
        let masked = PIIDetector.detect(in: r.sample.text, config: cuttle)
        let out = NSMutableString(string: r.sample.text)
        for m in masked.reversed() { out.replaceCharacters(in: m.range, with: "[\(m.kind.rawValue):\(m.source.rawValue)]") }
        print("──── \(r.sample.title)\n\(out)\n")
    }
}

let recall = tE == 0 ? 1 : Double(tF) / Double(tE)
var failed = false
if let minRecall, recall < minRecall {
    printError(String(format: "Recall %.3f is below --min-recall %.3f", recall, minRecall))
    failed = true
}
if let maxFP, tFP > maxFP {
    printError("\(tFP) false positives, more than --max-fp \(maxFP)")
    failed = true
}
exit(failed ? 1 : 0)
