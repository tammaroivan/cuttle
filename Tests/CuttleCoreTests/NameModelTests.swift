import CuttleCore
import XCTest

/// The bundled name model (Resources/NameTagger.mlmodelc) end to end. Skipped where it can't run.
final class NameModelTests: XCTestCase {
    private static let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Resources/NameTagger.mlmodelc")

    private func model() throws -> EntityFinder {
        guard #available(macOS 14, *) else { throw XCTSkip("needs macOS 14") }
        guard FileManager.default.fileExists(atPath: Self.url.path) else { throw XCTSkip("no bundled model") }
        let m = try NameModel(contentsOf: Self.url)
        guard m.warmUp() else { throw XCTSkip("the OS embedding isn't available on this Mac") }
        return m
    }

    private let chat = """
    [19:02] frostbyte: anyone else getting the 502 on the staging API?
    [19:03] sage_dev: yeah since the deploy. Sandra Okafor said the Fly.io machine ran out of memory
    Thanks Priyanka, I'll ask Dale Hutchins to move the Payments section after Search.
    The Grantor shall deliver the deed to the Notary. Click Retry if the build hangs on Vercel.
    """

    func testFindsPeopleNotProductsOrRoles() throws {
        var config = DetectorConfig()
        config.entityFinder = try model()
        let names = PIIDetector.detect(in: chat, config: config).filter { $0.kind == .name }.map(\.text)
        for n in ["Okafor", "Priyanka", "Dale Hutchins"] { XCTAssertTrue(names.contains { $0.contains(n) }, "\(n) in \(names)") }
        for n in ["Grantor", "Notary", "Retry", "Vercel", "Search"] { XCTAssertFalse(names.contains(n), "\(n) in \(names)") }
    }

    func testPreparedPasteIsInstant() throws {
        let cache = EntityCache(try model())
        let text = String(repeating: chat + "\n", count: 10)   // ~3 KB, a typical big paste

        var start = Date()
        _ = cache.entities(in: text + "x")                    // not prepared: runs the model now
        let cold = Date().timeIntervalSince(start)

        cache.prepare(text)                                    // on copy
        Thread.sleep(forTimeInterval: max(cold * 2, 0.5))      // the user takes a moment to paste
        start = Date()
        XCTAssertNotNil(cache.entities(in: text))
        let warm = Date().timeIntervalSince(start)
        XCTAssertLessThan(warm, 0.005, "prepared lookup should be a cache hit")
    }

    func testNoAnswerUntilWarmedUp() throws {
        guard #available(macOS 14, *) else { throw XCTSkip("needs macOS 14") }
        guard FileManager.default.fileExists(atPath: Self.url.path) else { throw XCTSkip("no bundled model") }
        // Without macOS's embedding the model runs but finds nothing; it must say so, so NLTagger steps in.
        XCTAssertNil(try NameModel(contentsOf: Self.url).entities(in: "Ask Sandra Okafor"))
    }
}
