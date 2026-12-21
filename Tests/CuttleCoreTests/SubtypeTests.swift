import CuttleCore
import XCTest

/// Parts of a kind left out on their own (Settings → Masking).
final class SubtypeTests: XCTestCase {
    private struct Names: EntityFinder {
        let words: [String]
        func entities(in text: String) -> [(range: NSRange, kind: PIIKind)]? {
            words.flatMap { PIIDetector.wholeWordRanges(of: $0, in: text, caseInsensitive: false).map { ($0, PIIKind.name) } }
        }
    }

    private func found(_ text: String, excluding: Set<PIISubtype>, names: [String] = []) -> [String] {
        var config = DetectorConfig()
        config.excluded = excluding
        if !names.isEmpty { config.entityFinder = Names(words: names) }
        return PIIDetector.detect(in: text, config: config).map(\.text)
    }

    func testFirstNamesAloneCanBeKeptButFullNamesAndFieldsAreNot() {
        let text = "Sarah Okafor joined. Ask Sarah tomorrow.\n{\"first_name\": \"Sarah\"}"
        let all = found(text, excluding: [], names: ["Sarah Okafor", "Sarah"])
        XCTAssertEqual(all.filter { $0 == "Sarah" }.count, 2, "\(all)")
        let kept = found(text, excluding: [.firstName], names: ["Sarah Okafor", "Sarah"])
        XCTAssertTrue(kept.contains("Sarah Okafor"), "\(kept)")
        XCTAssertEqual(kept.filter { $0 == "Sarah" }.count, 1, "only the field value: \(kept)")
        // A surname on its own isn't a first name.
        XCTAssertTrue(found("Okafor approved it.", excluding: [.firstName], names: ["Okafor"]).contains("Okafor"))
    }

    func testHandlesAndAccountsAreSeparate() {
        let text = "thanks @frostbyte\n[19:03] sage_dev: done\nopen /Users/jsmith/notes.txt"
        let noHandles = found(text, excluding: [.handle])
        XCTAssertFalse(noHandles.contains("frostbyte") || noHandles.contains("sage_dev"), "\(noHandles)")
        XCTAssertTrue(noHandles.contains("jsmith"), "\(noHandles)")
        let noAccounts = found(text, excluding: [.account])
        XCTAssertTrue(noAccounts.contains("frostbyte") && noAccounts.contains("sage_dev"), "\(noAccounts)")
        XCTAssertFalse(noAccounts.contains("jsmith"), "\(noAccounts)")
    }

    func testRecordNumbersAndGovernmentIDsAreSeparate() {
        let text = "Patient MRN-00482913, SSN 123-45-6789"
        XCTAssertEqual(found(text, excluding: [.recordNumber]), ["123-45-6789"])
        XCTAssertEqual(found(text, excluding: [.governmentID]), ["MRN-00482913"])
    }

    func testPrivateAddressesCanBeKept() {
        let text = "proxy 192.168.1.20 forwards to 203.0.113.7 and 172.20.0.5"
        XCTAssertEqual(found(text, excluding: [.privateIP]), ["203.0.113.7"])
        XCTAssertEqual(found(text, excluding: []).count, 3)
    }
}
