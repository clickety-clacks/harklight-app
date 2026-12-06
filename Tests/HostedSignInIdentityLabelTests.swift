import XCTest
@testable import Harklight

final class HostedSignInIdentityLabelTests: XCTestCase {
    func testNameAndDifferentEmailShowBoth() {
        XCTAssertEqual(hostedSignInIdentityLabel(displayName: "Sam Rivera", email: "sam@example.com"),
                       "Sam Rivera · sam@example.com")
    }

    func testNameEqualToEmailShowsAddressOnce() {
        XCTAssertEqual(hostedSignInIdentityLabel(displayName: "sam@example.com", email: "sam@example.com"),
                       "sam@example.com")
        XCTAssertEqual(hostedSignInIdentityLabel(displayName: "Sam@Example.com", email: "sam@example.com"),
                       "Sam@Example.com")
    }

    func testMissingNameShowsAddressOnly() {
        XCTAssertEqual(hostedSignInIdentityLabel(displayName: nil, email: "sam@example.com"), "sam@example.com")
        XCTAssertEqual(hostedSignInIdentityLabel(displayName: "  ", email: "sam@example.com"), "sam@example.com")
    }

    func testMissingBothFallsBack() {
        XCTAssertEqual(hostedSignInIdentityLabel(displayName: nil, email: nil), "the account from Hosted Setup")
    }
}
