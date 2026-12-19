import CuttleCore
import XCTest

/// Docs, READMEs and UI text: capitalised words and `word:` in sentences that aren't personal data.
final class ProseTests: XCTestCase {
    private func originals(_ text: String) -> [String] {
        Masker { MaskOptions() }.mask(text).items.map(\.original)
    }

    func testWordsAlsoWrittenInLowercaseAreNotNames() {
        let text = "Click Undo to put it back. You can undo once. Field keys: the field name says what it is."
        let found = originals(text)
        XCTAssertFalse(found.contains("Undo"), "\(found)")
        XCTAssertFalse(found.contains("Field"), "\(found)")
    }

    func testProductNamesAreNotPeople() {
        let found = originals("ChatGPT and Claude are set up, and you can add Slack, Jira or Stripe. Firefox (and Zen, LibreWolf) too.")
        for word in ["Claude", "Jira", "Stripe", "Zen"] {
            XCTAssertFalse(found.contains(word), "\(word) in \(found)")
        }
    }

    func testGreetingIsNotPartOfTheName() {
        let found = originals("Hi Sarah, thanks for the update. Sarah Mitchell will call tomorrow.")
        XCTAssertFalse(found.contains("Hi Sarah"), "\(found)")
        XCTAssertTrue(found.contains("Sarah Mitchell"), "\(found)")
    }

    func testRealNamesInProseAreStillMasked() {
        let found = originals("Can you help me reply to Sarah Mitchell? Daniel O'Brien said Priya Patel approved it.")
        XCTAssertTrue(found.contains("Sarah Mitchell"), "\(found)")
        XCTAssertTrue(found.contains { $0.contains("Priya") }, "\(found)")
    }

    func testSentenceWithAColonIsNotAField() {
        let found = originals("Tokens are stable within a session: the same value always gets the same token.")
        XCTAssertEqual(found, [])
    }

    func testBearerCredentialIsOneToken() {
        let text = "Authorization: Bearer abc123def456ghi789 then the rest of the sentence\tnext cell"
        XCTAssertEqual(originals(text), ["abc123def456ghi789"])
    }

    func testHeaderNamesWithoutValues() {
        XCTAssertEqual(originals("HTTP headers\tAuthorization: Bearer …, Cookie:, X-Api-Key:\tthe credential"), [])
    }
}
