import AttentionDomain
import XCTest

final class ExactTextTests: XCTestCase {
    func testEqualityUsesExactUTF8BytesIncludingEmbeddedNUL() {
        XCTAssertNotEqual(ExactText("prefix\u{0000}a"), ExactText("prefix\u{0000}b"))
        XCTAssertNotEqual(ExactText("\u{00E9}"), ExactText("e\u{0301}"))
    }
}
