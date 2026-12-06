import AttentionDomain
import HarklightNativeRelay
import XCTest
@testable import Harklight

final class SenderDisplayNameTests: XCTestCase {
    private func context() -> ProfileContext {
        ProfileContext(identity: ProfileIdentity(
            trustedRelayAuthority: ExactText("relay.example"),
            personID: ExactText("reader-account"),
            deviceID: ExactText("reader")), transportMode: .relay)
    }


    func testInboxLabelUsesDisplayNameVerbatimAndFallsBackOnlyWhenAbsent() {
        let senderID = ExactText("agent:workspace/actor-17")
        let key = RequestKey(accountScope: ExactText("reader-account"),
                             senderID: senderID, messageID: ExactText("request"))
        let arbitrary = "  A/雪:\n% e\u{301}  "
        let values: [String?] = [arbitrary, "", nil]

        for displayName in values {
            let row = InboxRequestRow(key: key, title: "Question", sender: senderID.rawValue,
                                      status: "Open", senderDisplayName: displayName)
            let expected = displayName ?? senderID.rawValue
            XCTAssertTrue(row.senderLabel.utf8.elementsEqual(expected.utf8))
            XCTAssertEqual(row.key.senderID, senderID,
                           "Display text must not change the RequestKey sender identity.")
        }
    }

    func testLabelPreservesDisplayNameAndFallsBackToFullSenderID() {
        let senderID = "agent:workspace/actor-17"
        let arbitrary = "  A/雪:\n% e\u{301}  "
        let cases: [(displayName: String?, expected: String)] = [
            (arbitrary, arbitrary),
            ("", ""),
            (nil, senderID)
        ]

        for testCase in cases {
            let actual = InboxSenderDisplay.label(displayName: testCase.displayName, senderID: senderID)
            XCTAssertTrue(actual.utf8.elementsEqual(testCase.expected.utf8))
        }
    }

    func testInboxRowShowsLabelThenConnectionAndKeepsOldLabelsVerbatim() {
        let key = RequestKey(accountScope: ExactText("reader-account"),
                             senderID: ExactText("app:tightbeam/harklight-pdo"), messageID: ExactText("request"))
        let via = APIVia(kind: "device", label: ExactText("Build Host Tightbeam"), id: ExactText("conn-1"))
        let withVia = InboxRequestRow(key: key, title: "Question", sender: key.senderID.rawValue,
                                      status: "Open", senderVia: via)
        XCTAssertEqual(withVia.senderLine, "app:tightbeam/harklight-pdo · via Build Host Tightbeam")
        XCTAssertEqual(withVia.senderLabel, "app:tightbeam/harklight-pdo")
        XCTAssertFalse(withVia.senderLine.contains("conn-1"), "The connection id is never displayed.")

        let olderServer = InboxRequestRow(key: key, title: "Question", sender: key.senderID.rawValue,
                                          status: "Open", senderDisplayName: "Claude Code")
        XCTAssertEqual(olderServer.senderLine, "Claude Code")
    }

    func testChatReplyRowsShowTheParentConnection() {
        let key = RequestKey(accountScope: ExactText("reader-account"),
                             senderID: ExactText("app:tightbeam/harklight-pdo"), messageID: ExactText("request"))
        let parent = InboxRequestRow(key: key, title: "Question", sender: key.senderID.rawValue, status: "Open",
                                     senderDisplayName: "Claude Code",
                                     senderVia: APIVia(kind: "device", label: ExactText("Build Host Tightbeam")))
        XCTAssertEqual(InboxRequestRow.replySenderLine(parent: parent, senderID: key.senderID.rawValue),
                       "Claude Code · via Build Host Tightbeam")
        XCTAssertEqual(InboxRequestRow.replySenderLine(parent: nil, senderID: key.senderID.rawValue),
                       "app:tightbeam/harklight-pdo", "Without a parent row, the sender alone.")
    }
}
