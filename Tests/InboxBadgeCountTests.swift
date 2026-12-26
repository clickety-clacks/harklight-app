import XCTest
@testable import Harklight
import AttentionDomain

/// The icon badge counts the Inbox rows that still need attention: the rows
/// the Inbox tab lists, excluding retractions and FYIs that no longer
/// require attention. Zero when nothing needs attention.
@MainActor
final class InboxBadgeCountTests: XCTestCase {
    private func row(_ messageID: String, status: String = "Pending",
                     hasUserAction: Bool = false,
                     hasFailedResponse: Bool = false,
                     isRetracted: Bool = false) -> InboxRequestRow {
        var row = InboxRequestRow(
            key: RequestKey(accountScope: ExactText("person"), senderID: ExactText("sender"),
                            messageID: ExactText(messageID)),
            title: "Message " + messageID, sender: "Planning assistant", status: status)
        row.hasUserAction = hasUserAction
        row.hasFailedResponse = hasFailedResponse
        row.isRetracted = isRetracted
        return row
    }

    func testSharedItemCountsOnceForUnreadChatOrRequestAttention() {
        var settled = row("shared", status: "Answered by Dana", hasUserAction: true)
        settled.sharedUnreadChatCount = 2
        var open = row("open-shared")
        open.sharedUnreadChatCount = 2
        XCTAssertEqual(InboxBadge.count(requests: [open, settled], samples: SampleLibrary(),
                                        showsLocalExamples: false), 2)
        XCTAssertEqual(InboxBadge.count(requests: [settled], samples: SampleLibrary(),
                                        showsLocalExamples: false), 1)
        settled.sharedUnreadChatCount = 0
        XCTAssertEqual(InboxBadge.count(requests: [settled], samples: SampleLibrary(),
                                        showsLocalExamples: false), 0)
    }

    func testSharedRequestNeedsAnswerEligibilityOrUnreadChatToCount() {
        var recipient = row("shared-non-decider")
        recipient.sharedRequestCanAnswer = false
        XCTAssertEqual(InboxBadge.count(requests: [recipient], samples: SampleLibrary(),
                                        showsLocalExamples: false), 0)
        recipient.sharedUnreadChatCount = 1
        XCTAssertEqual(InboxBadge.count(requests: [recipient], samples: SampleLibrary(),
                                        showsLocalExamples: false), 1)
    }

    func testAnAnswerRefusedByRetractionDoesNotReturnToTheCount() {
        // A failed delivery normally returns an acted row to the count, but a
        // retraction refusal means nothing is awaited from the person anymore.
        let refused = row("refused-by-retraction", status: "Retracted",
                          hasUserAction: true, hasFailedResponse: true, isRetracted: true)
        XCTAssertEqual(InboxBadge.count(requests: [refused], samples: SampleLibrary(),
                                        showsLocalExamples: true), 0)
    }
}
