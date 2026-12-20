import CuttleCore
import Foundation

// cuttle-bench: measures what Cuttle catches on the sample logs in Benchmarks/corpus.
//
// Corpus files are plain text with inline annotations:
//   {{EMAIL:jane@example.com}}   a value that must be masked (the kind is informational)
//   {{keep:checkout-service}}    a value that must NOT be masked (counts as a false positive if it is)
//   {{any:Acme Logistics}}       debatable: neither a miss nor a false positive, whatever happens
// The first line, if it starts with "## ", is the sample's title.
//
// Usage:
//   swift run cuttle-bench [corpus-dir] [--markdown docs/ACCURACY.md] [--samples Benchmarks/samples]
//                          [--min-recall 0.95] [--max-fp 0] [--verbose]
//   swift run cuttle-bench Benchmarks/prose --strict    every masked span not annotated counts as a false positive
//   swift run cuttle-bench Benchmarks/prose --export out.jsonl   texts, annotations and Cuttle's spans, for scoring models
//   Names come from Resources/NameTagger.mlmodelc when it's there (as in the app on macOS 14+):
//   … --no-name-model                NLTagger instead (as on macOS 13)
//   … --name-model other.mlmodelc [--name-threshold 0.7]

struct Span { let range: NSRange; let label: String; let value: String }

struct Sample {
    let file: String
    let title: String
    let text: String
    let expected: [Span]
    let keep: [Span]
    let ignore: [Span]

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
        var expected: [Span] = [], keep: [Span] = [], ignore: [Span] = []
        var cursor = 0
        for m in Self.markupRE.matches(in: body, range: NSRange(body.startIndex..., in: body)) {
            out.append(ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor)))
            let label = ns.substring(with: m.range(at: 1))
            let value = ns.substring(with: m.range(at: 2))
            let span = Span(range: NSRange(location: out.length, length: (value as NSString).length), label: label, value: value)
            switch label.lowercased() {
            case "keep": keep.append(span)
            case "any": ignore.append(span)
            default: expected.append(span)
            }
            out.append(value)
            cursor = m.range.location + m.range.length
        }
        out.append(ns.substring(from: cursor))
        text = out as String
        self.expected = expected
        self.keep = keep
        self.ignore = ignore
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
let maskPath = option("--mask")
let exportPath = option("--export")
let strict = args.contains("--strict")
args.removeAll { $0 == "--strict" }
let markdownPath = option("--markdown")
let samplesPath = option("--samples")
let minRecall = option("--min-recall").flatMap(Double.init)
let maxFP = option("--max-fp").flatMap(Int.init)
let verbose = args.contains("--verbose")
args.removeAll { $0 == "--verbose" }
// Names come from the bundled model, as in the app, unless --no-name-model (NLTagger, as on macOS 13).
let noNameModel = args.contains("--no-name-model")
args.removeAll { $0 == "--no-name-model" }
let bundledModel = "Resources/NameTagger.mlmodelc"
let explicitModelPath = option("--name-model")
let nameModelPath = explicitModelPath ?? (!noNameModel && FileManager.default.fileExists(atPath: bundledModel) ? bundledModel : nil)
let nameThreshold = option("--name-threshold").flatMap(Double.init)
// Baseline = the value-only approach most maskers use (regex + Apple NLTagger + data detectors).
let baseline = DetectorConfig(fieldMasking: false)
var cuttle = DetectorConfig(fieldMasking: true)
// An explicit --name-model must run; the bundled one falls back to NLTagger, as the app does (a CI
// runner may not have macOS's embedding, or may be on macOS 13).
let explicitModel = explicitModelPath != nil
if let path = nameModelPath {
    if #available(macOS 14, *) {
        let t0 = Date()
        let url = URL(fileURLWithPath: path)
        guard let model = try? nameThreshold.map({ try NameModel(contentsOf: url, threshold: $0) }) ?? NameModel(contentsOf: url) else {
            fail("Can't load the name model at \(path)", code: 2)
        }
        if model.warmUp() {
            printError(String(format: "name model loaded in %.0f ms", Date().timeIntervalSince(t0) * 1000))
            cuttle.entityFinder = model
        } else if explicitModel {
            fail("the name model can't run on this Mac", code: 2)
        } else {
            printError("the name model can't run on this Mac (the OS embedding isn't there): using NLTagger")
        }
    } else if explicitModel {
        fail("the name model needs macOS 14 (use --no-name-model)", code: 2)
    }
}

// What the app would paste: the same detector, name model included.
if let maskPath {
    guard let text = try? String(contentsOfFile: maskPath, encoding: .utf8) else { fail("Can't read \(maskPath)", code: 2) }
    let result = Masker(options: {
        var o = MaskOptions(keepEmailDomain: true)
        o.detector = cuttle
        return o
    }).mask(text)
    print(result.text)
    print("\n--- \(result.items.count) replaced ---")
    for item in result.items { print("\(item.placeholder)\t\(item.original)") }
    exit(0)
}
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

struct Row { let sample: Sample; let base: Score; let full: Score }
let rows = samples.map { Row(sample: $0, base: score($0, baseline), full: score($0, cuttle)) }

/// Masked spans that overlap no annotated value: in prose, everything else counts as a false positive.
func strictFalsePositives(_ sample: Sample) -> [PIIMatch] {
    let annotated = sample.expected + sample.ignore
    return PIIDetector.detect(in: sample.text, config: cuttle).filter { m in
        !annotated.contains { NSIntersectionRange($0.range, m.range).length > 0 }
    }
}

/// UTF-16 offset -> Unicode scalar offset, which is what Python string indices count.
func scalarOffset(_ text: String, _ utf16: Int) -> Int {
    let idx = String.Index(utf16Offset: utf16, in: text)
    return text.unicodeScalars.distance(from: text.unicodeScalars.startIndex, to: idx)
}

if let exportPath {
    var lines: [String] = []
    func span(_ text: String, _ r: NSRange, _ label: String, _ value: String) -> [String: Any] {
        ["start": scalarOffset(text, r.location), "end": scalarOffset(text, NSMaxRange(r)), "label": label, "value": value]
    }
    func spans(_ list: [Span], _ text: String) -> [[String: Any]] {
        list.map { span(text, $0.range, $0.label.uppercased(), $0.value) }
    }
    for smp in samples {
        let found = PIIDetector.detect(in: smp.text, config: cuttle).map { m in
            span(smp.text, m.range, m.kind.rawValue, m.text).merging(["source": m.source.rawValue]) { $1 }
        }
        let obj: [String: Any] = ["file": smp.file, "title": smp.title, "text": smp.text,
                                  "expected": spans(smp.expected, smp.text), "ignore": spans(smp.ignore, smp.text),
                                  "keep": spans(smp.keep, smp.text), "cuttle": found]
        let data = try! JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
        lines.append(String(data: data, encoding: .utf8)!)
    }
    try! (lines.joined(separator: "\n") + "\n").write(toFile: exportPath, atomically: true, encoding: .utf8)
    print("Wrote \(samples.count) samples to \(exportPath)")
    exit(0)
}

if strict {
    var tE = 0, tC = 0, tFP = 0
    print("| Sample | Values | Caught | False positives |\n|---|---:|---:|---:|")
    var details: [String] = []
    for r in rows {
        let fps = strictFalsePositives(r.sample)
        tE += r.full.expected; tC += r.full.caught; tFP += fps.count
        print("| \(r.sample.title) | \(r.full.expected) | \(r.full.caught) (\(pct(r.full.caught, r.full.expected))) | \(fps.count) |")
        for m in r.full.missed { details.append("missed  \(r.sample.title): \(m.label) `\(m.value)`") }
        for m in fps { details.append("extra   \(r.sample.title): \(m.kind.rawValue) `\(m.text)`") }
    }
    print("| **Total** | **\(tE)** | **\(tC) (\(pct(tC, tE)))** | **\(tFP)** |\n")
    details.forEach { print($0) }
    exit(0)
}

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

This corpus is mostly logs and config. For names in chats, emails, notes and issue threads, see the
prose and real-world results in [NAME-MODEL.md](NAME-MODEL.md).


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
