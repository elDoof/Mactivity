import XCTest
@testable import MactivityCore

/// The updater refuses any release that is not strictly newer than the one
/// running. These pin down the comparison that refusal depends on.
final class VersionTests: XCTestCase {
    func testParsesTagsWithAndWithoutLeadingV() {
        XCTAssertEqual(Version("v1.2.0")?.description, "1.2.0")
        XCTAssertEqual(Version("1.2.0")?.description, "1.2.0")
    }

    func testOrdersNumericallyNotLexically() throws {
        // A string comparison would put "1.10.0" before "1.9.0".
        XCTAssertLessThan(try XCTUnwrap(Version("1.9.0")), try XCTUnwrap(Version("1.10.0")))
        XCTAssertLessThan(try XCTUnwrap(Version("1.2.9")), try XCTUnwrap(Version("1.3.0")))
        XCTAssertLessThan(try XCTUnwrap(Version("0.9")), try XCTUnwrap(Version("1.0")))
    }

    func testMissingComponentsCountAsZero() throws {
        let short = try XCTUnwrap(Version("1.2"))
        let long = try XCTUnwrap(Version("1.2.0"))
        XCTAssertEqual(short, long)
        XCTAssertFalse(short < long)
        XCTAssertFalse(long < short)
    }

    func testDowngradeAndSameVersionAreNotNewer() throws {
        let running = try XCTUnwrap(Version("1.2.0"))
        XCTAssertFalse(try XCTUnwrap(Version("v1.1.9")) > running)
        XCTAssertFalse(try XCTUnwrap(Version("v1.2.0")) > running)
        XCTAssertTrue(try XCTUnwrap(Version("v1.2.1")) > running)
    }

    func testPreReleaseSuffixKeepsTheNumericPart() {
        XCTAssertEqual(Version("1.3.0-beta1")?.description, "1.3.0")
    }

    func testRejectsMalformedStrings() {
        for bad in ["", "v", "abc", "1..2", "1.2.", ".1", "1.x.0"] {
            XCTAssertNil(Version(bad), "expected \"\(bad)\" to be rejected")
        }
    }
}
