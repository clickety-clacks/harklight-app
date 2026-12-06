import XCTest
@testable import Harklight

/// Each Inbox row swipe offers at most one action: Seen for an FYI, No comment
/// for a request, Dismiss for Progress. There is no Clear.
final class InboxRowSwipeActionTests: XCTestCase {
    private func action(progress: Bool = false, canAct: Bool = true,
                        seen: Bool = false, noComment: Bool = false) -> InboxRowSwipeAction? {
        InboxRowSwipeAction.applicable(canDismissProgress: progress, canAct: canAct,
                                       canMarkSeen: seen, canNoComment: noComment)
    }

    func testFYIOffersSeen() {
        XCTAssertEqual(action(seen: true), .seen)
    }

    func testRequestOffersNoComment() {
        XCTAssertEqual(action(noComment: true), .noComment)
    }

    func testProgressKeepsDismiss() {
        XCTAssertEqual(action(progress: true), .dismissProgress)
        XCTAssertEqual(action(progress: true, canAct: false), .dismissProgress)
    }

    /// Replied rows, retracted rows and requests already answered offer
    /// nothing, not a disabled button.
    func testRowThatCannotActOffersNothing() {
        XCTAssertNil(action(canAct: false, seen: true))
        XCTAssertNil(action(canAct: false, noComment: true))
        XCTAssertNil(action())
    }
}
