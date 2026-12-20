import CuttleCore
import XCTest

/// Chats, issue threads and logs (handles, prefixed IDs, dates), and the name model hook.
final class ChatAndModelTests: XCTestCase {
    private func found(_ text: String, _ config: DetectorConfig = DetectorConfig()) -> [(String, PIIKind)] {
        PIIDetector.detect(in: text, config: config).map { ($0.text, $0.kind) }
    }

    func testHandlesAreUsernames() {
        let f = found("@frostbyte can you check the Grafana panel? thanks @ana-petrova, cc @owen_mcbride")
        for h in ["frostbyte", "ana-petrova", "owen_mcbride"] {
            XCTAssertTrue(f.contains { $0 == (h, .user) }, "\(h) in \(f)")
        }
    }

    func testAnnotationsScopesBotsAndHostsAreNotHandles() {
        let text = """
        @MainActor
        final class Store {
            @Published var items: [Item] = []
        }
        npm i @types/node @babel/core, @media (max-width: 600px), ping @dependabot
        postgres://app:pw@db:5432/x and git@github.com:me/repo.git
        """
        let users = found(text).filter { $0.1 == .user }.map(\.0)
        for word in ["MainActor", "Published", "types", "babel", "media", "dependabot", "db"] {
            XCTAssertFalse(users.contains(word), "\(word) in \(users)")
        }
    }

    func testISODateIsNotAPhoneNumber() {
        XCTAssertFalse(found("[logs.2026-12-15 10-20-49.txt] saved").contains { $0.1 == .phone })
    }

    func testPrefixedRecordNumbersAreIDsButInvoicesAreNot() {
        let f = found("Policy HC-88213047, MRN: RF-0045821, account ACC-77310482. Invoice INV20231115, serial SN123456.")
        for id in ["HC-88213047", "RF-0045821", "ACC-77310482"] { XCTAssertTrue(f.contains { $0.0 == id }, "\(id) in \(f)") }
        for id in ["INV20231115", "SN123456"] { XCTAssertFalse(f.contains { $0.0 == id }, "\(id) in \(f)") }
    }

    func testCodeExpressionIsNotASecretValue() {
        let f = found(#"const sig = req.headers["tidewater-signature"]; key = process.env.API_KEY"#)
        XCTAssertFalse(f.contains { $0.1 == .secret }, "\(f)")
    }

    func testNetworkAddressIsNotAnIP() {
        XCTAssertFalse(found("since 192.168.56.0/21 is always allowed").contains { $0.1 == .ip })
        XCTAssertTrue(found("from 192.168.56.12").contains { $0.1 == .ip })
    }

    // MARK: - Name model hook

    /// Stands in for the Create ML model: "finds" fixed words.
    private struct FakeFinder: EntityFinder {
        let words: [String]
        func entities(in text: String) -> [(range: NSRange, kind: PIIKind)]? {
            words.flatMap { PIIDetector.wholeWordRanges(of: $0, in: text, caseInsensitive: false).map { ($0, PIIKind.name) } }
        }
    }

    private struct NoAnswer: EntityFinder {
        func entities(in text: String) -> [(range: NSRange, kind: PIIKind)]? { nil }
    }

    func testModelNamesReplaceNLTaggerAndGoThroughTheFilters() {
        var config = DetectorConfig()
        config.entityFinder = FakeFinder(words: ["robin", "Retool", "Slack"])
        let names = found("robin: is the demo at 3? Retool is down, and Slack too. Sarah Mitchell said so.", config)
            .filter { $0.1 == .name }.map(\.0)
        XCTAssertTrue(names.contains("robin"), "a lowercase name the model found: \(names)")
        XCTAssertFalse(names.contains("Slack"), "product names are still vetoed: \(names)")
        XCTAssertFalse(names.contains("Sarah Mitchell"), "NLTagger isn't consulted when the model answers: \(names)")
    }

    func testNoAnswerFallsBackToNLTagger() {
        var config = DetectorConfig()
        config.entityFinder = NoAnswer()
        let names = found("Sarah Mitchell will call tomorrow about the contract.", config).filter { $0.1 == .name }.map(\.0)
        XCTAssertTrue(names.contains("Sarah Mitchell"), "\(names)")
    }

    func testCacheAnswersFromThePreparedRun() {
        final class Counting: EntityFinder, @unchecked Sendable {
            var calls = 0
            func entities(in text: String) -> [(range: NSRange, kind: PIIKind)]? {
                calls += 1
                return [(NSRange(location: 0, length: 5), .name)]
            }
        }
        let inner = Counting()
        let cache = EntityCache(inner)
        cache.prepare("Robin said hi")
        XCTAssertEqual(cache.entities(in: "Robin said hi")?.first?.range, NSRange(location: 0, length: 5))
        XCTAssertEqual(cache.entities(in: "Robin said hi")?.count, 1)
        XCTAssertEqual(inner.calls, 1, "the paste reuses the copy-time run")
        _ = cache.entities(in: "something else")
        XCTAssertEqual(inner.calls, 2, "text that wasn't prepared runs directly")
    }

    func testAFirstNameInAnEmailStillSpreadsTheName() {
        var config = DetectorConfig()
        config.entityFinder = FakeFinder(words: ["Sarah Connor"])
        let names = found("Looping in Sarah Connor (sarah.connor@example.com).\nSarah says the card was charged twice.", config)
            .filter { $0.1 == .name }.map(\.0)
        XCTAssertTrue(names.contains("Sarah"), "the email's lowercase sarah doesn't make Sarah a common word: \(names)")
    }

    func testAKnownFirstNameJoinsTheSurnameTheModelFlagged() throws {
        guard #available(macOS 14, *) else { throw XCTSkip("macOS 14") }
        let words = ["ask", "Tom", "Okafor", "if", "Retry", "Okafor"]
        var at = 0
        let ranges = words.map { w -> NSRange in defer { at += w.count + 1 }; return NSRange(location: at, length: w.count) }
        var row: [PIIKind?] = [nil, nil, .name, nil, nil, .name]
        NameModel.extendNames(&row, words: words, ranges: ranges, in: words.joined(separator: " ") as NSString)
        XCTAssertEqual(row[1], .name, "Tom")
        XCTAssertNil(row[4], "Retry isn't a first name")
        XCTAssertNil(row[0])
    }

    func testChatAndReviewSpeakersAreUsernames() {
        let f = found("[19:03] sage_dev: yeah since the deploy\n10:05 AM mkowalczyk: I'll bump it\n**ana-petrova** replied:\njdelgado-ruiz commented on line 42")
        for h in ["sage_dev", "mkowalczyk", "ana-petrova", "jdelgado-ruiz"] {
            XCTAssertTrue(f.contains { $0 == (h, .user) }, "\(h) in \(f)")
        }
    }

    func testLogLinesAndSyslogHostsAreNotSpeakers() {
        let f = found("[10:02] error: connection refused\nDec  1 22:41:24 nimbra: sshd started\nand reviewed the patch")
        XCTAssertFalse(f.contains { $0.1 == .user }, "\(f)")
    }

    func testCamelCasePropertyIsCodeNotAName() {
        let f = found("const row = { customerName: inv.customerName, total: inv.total }")
        XCTAssertFalse(f.contains { $0.0.contains("customerName") }, "\(f)")
        let snake = found("contact_name: acct.contactName\nowner_email: acct.ownerEmail")
        XCTAssertFalse(snake.contains { $0.0.hasPrefix("acct.") }, "\(snake)")
    }

    func testNamesOnWindowsLinesStayWhole() {
        var config = DetectorConfig()
        config.entityFinder = FakeFinder(words: ["Sarah Okafor\r\nDaniel Whitfield"])
        let names = found("Attendees:\r\nSarah Okafor\r\nDaniel Whitfield\r\n", config).filter { $0.1 == .name }.map(\.0)
        XCTAssertEqual(names, ["Sarah Okafor", "Daniel Whitfield"])
    }

    func testDottedCamelCasePasswordIsStillASecret() {
        let f = found("DB_PASSWORD=Summer.timeFun2024\nusername=jane.doeSmith")
        XCTAssertTrue(f.contains { $0.0 == "Summer.timeFun2024" }, "\(f)")
        XCTAssertTrue(f.contains { $0.0 == "jane.doeSmith" }, "\(f)")
    }
}
