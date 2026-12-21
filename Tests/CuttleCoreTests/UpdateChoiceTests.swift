import XCTest
@testable import CuttleCore

final class UpdateChoiceTests: XCTestCase {
    private func release(_ tag: String, day: Int, prerelease: Bool? = nil) -> UpdateChoice.Release {
        UpdateChoice.Release(tag: tag, page: URL(string: "https://github.com/tammaroivan/cuttle/releases/tag/\(tag)")!,
                             prerelease: prerelease ?? tag.hasPrefix("nightly-"),
                             published: Date(timeIntervalSince1970: Double(day) * 86_400))
    }

    /// 0.3.3 out on day 10, nightlies on days 12 and 14 (newest first, like GitHub's list).
    private var list: [UpdateChoice.Release] {
        [release("nightly-20261214-0300", day: 14), release("nightly-20261212-0300", day: 12),
         release("v0.3.3", day: 10), release("v0.3.2", day: 5)]
    }

    private func pick(_ releases: [UpdateChoice.Release], _ version: String, nightly: String? = nil, include: Bool) -> String? {
        UpdateChoice.pick(from: releases, version: version, nightlyBuild: nightly, includeNightlies: include)?.tag
    }

    func testNightlyTagsAndBuildNumbersRoundTrip() {
        XCTAssertEqual(UpdateChoice.nightlyBuild(tag: "nightly-20261221-0300"), "20261221.0300")
        XCTAssertEqual(UpdateChoice.nightlyTag(build: "20261221.0300"), "nightly-20261221-0300")
        XCTAssertNil(UpdateChoice.nightlyTag(build: "1"))
        XCTAssertNil(UpdateChoice.nightlyBuild(tag: "nightly-2026-0300"))
        XCTAssertNil(UpdateChoice.nightlyBuild(tag: "v0.3.3"))
    }

    func testVersionsCompareByNumber() {
        XCTAssertTrue(UpdateChoice.isVersion("0.10.0", newerThan: "0.9.3"))
        XCTAssertFalse(UpdateChoice.isVersion("0.3.3", newerThan: "0.3.3"))
    }

    func testWithoutNightliesOnlyANewerReleaseIsOffered() {
        XCTAssertNil(pick(list, "0.3.3", include: false))
        XCTAssertEqual(pick(list, "0.3.2", include: false), "v0.3.3")
    }

    func testOnAReleaseTheNewestLaterNightlyIsOffered() {
        XCTAssertEqual(pick(list, "0.3.3", include: true), "nightly-20261214-0300")
        // A nightly from before the installed release isn't newer.
        XCTAssertNil(pick([release("v0.3.3", day: 10), release("nightly-20261208-0300", day: 8)], "0.3.3", include: true))
    }

    func testOnANightlyOnlyALaterBuildIsOffered() {
        XCTAssertNil(pick(list, "0.3.3", nightly: "20261214.0300", include: true))
        XCTAssertEqual(pick(list, "0.3.3", nightly: "20261212.0300", include: true), "nightly-20261214-0300")
        // Turning nightlies off on a nightly leaves it alone until the next release.
        XCTAssertNil(pick(list, "0.3.3", nightly: "20261212.0300", include: false))
    }

    func testTheMoreRecentOfANewerReleaseAndNightlyWins() {
        let released = [release("v0.3.4", day: 16)] + list
        XCTAssertEqual(pick(released, "0.3.3", nightly: "20261212.0300", include: true), "v0.3.4")
        let nightlyAfter = [release("nightly-20261218-0300", day: 18)] + released
        XCTAssertEqual(pick(nightlyAfter, "0.3.3", nightly: "20261212.0300", include: true), "nightly-20261218-0300")
        // A nightly user who turns nightlies off still gets the release.
        XCTAssertEqual(pick(nightlyAfter, "0.3.3", nightly: "20261212.0300", include: false), "v0.3.4")
    }

    func testOtherPrereleasesAreIgnored() {
        let beta = [release("v0.4.0-beta", day: 20, prerelease: true)] + list
        XCTAssertNil(pick(beta, "0.3.3", nightly: "20261214.0300", include: true))
    }
}
