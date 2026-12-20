// Trains the name model: a Create ML word tagger on the BERT embedding built into macOS.
//
//   swiftc -O training/train.swift -o training/work/train
//   training/work/train training/work/train.jsonl training/work/NameTagger.mlmodel
//   xcrun coremlcompiler compile training/work/NameTagger.mlmodel Resources/
//
// Input: one {"text": …, "spans": [{"start", "end", "label"}]} per line (offsets in Unicode scalars,
// as Python's str indices are), written by prep.py. Labels: NAME, USER, ADDRESS, ID; other words are O.
import CreateML
import Foundation
import NaturalLanguage

struct Span: Codable { var start: Int; var end: Int; var label: String }
struct Sample: Codable { var text: String; var spans: [Span]? }

/// Word tokens with offsets in Unicode scalars, split the way Cuttle splits them at run time.
func tokens(_ text: String) -> [(String, Int, Int)] {
    let tok = NLTokenizer(unit: .word)
    tok.string = text
    var out: [(String, Int, Int)] = []
    tok.enumerateTokens(in: text.startIndex..<text.endIndex) { r, _ in
        let a = text.unicodeScalars.distance(from: text.unicodeScalars.startIndex, to: r.lowerBound)
        out.append((String(text[r]), a, a + text[r].unicodeScalars.count))
        return true
    }
    return out
}

let args = CommandLine.arguments
guard args.count >= 3 else { fatalError("usage: train <train.jsonl> <out.mlmodel> [iterations]") }

var data: [(tokens: [String], labels: [String])] = []
for line in try String(contentsOfFile: args[1], encoding: .utf8).split(separator: "\n") {
    let s = try JSONDecoder().decode(Sample.self, from: Data(line.utf8))
    let t = tokens(s.text)
    guard !t.isEmpty, t.count <= 128 else { continue }
    let labels = t.map { tok in s.spans?.first(where: { $0.start < tok.2 && tok.1 < $0.end })?.label ?? "O" }
    data.append((t.map(\.0), labels))
}
data.shuffle()
let nVal = data.count / 20
print("training on \(data.count - nVal) lines, validating on \(nVal)")

var params = MLWordTagger.ModelParameters(validationData: Array(data.prefix(nVal)),
                                          algorithm: .transferLearning(.bertEmbedding, revision: 1),
                                          language: .english)
if args.count > 3 { params.maxIterations = Int(args[3])! }
let t0 = Date()
let model = try MLWordTagger(trainingData: Array(data.dropFirst(nVal)), parameters: params)
print("trained in \(Int(Date().timeIntervalSince(t0)))s")
print("training error", model.trainingMetrics.taggingError, "validation error", model.validationMetrics.taggingError)
try model.write(to: URL(fileURLWithPath: args[2]))
