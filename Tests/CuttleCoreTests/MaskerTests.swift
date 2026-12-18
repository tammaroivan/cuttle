import CuttleCore
import XCTest

final class MaskerTests: XCTestCase {
    func testItemsListEachPlaceholderOnceInReadingOrder() {
        let masker = Masker { MaskOptions(detector: DetectorConfig(kinds: [.email, .ip])) }
        let result = masker.mask("Mail jane@example.com from 10.0.4.21, then jane@example.com again")
        XCTAssertEqual(result.items.map(\.placeholder), ["[EMAIL_1]", "[IP_1]"])
        XCTAssertEqual(result.items.map(\.original), ["jane@example.com", "10.0.4.21"])
    }

    func testItemsShowKeptEmailDomain() {
        let masker = Masker { MaskOptions(detector: DetectorConfig(kinds: [.email]), keepEmailDomain: true) }
        let result = masker.mask("jane@example.com")
        XCTAssertEqual(result.items.first?.placeholder, "[EMAIL_1]@example.com")
        XCTAssertEqual(result.items.first?.original, "jane@example.com")
    }
}
