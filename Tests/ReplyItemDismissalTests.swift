import AttentionDomain
import HarklightNativeRelay
import XCTest
@testable import Harklight

/// Swiping a Chat reply row in the Inbox marks its replies Seen. The row is
/// read through the newest reply it stands for, so the whole row leaves.
final class ReplyItemDismissalTests: XCTestCase {
    private let key = RequestKey(accountScope: ExactText("account"),
                                 senderID: ExactText("sender"),
                                 messageID: ExactText("message"))

    private func repository() throws -> (ClientRepository, ProfileContext, ConversationBinding, ExactText) {
        let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
                                       personID: key.accountScope,
                                       deviceID: ExactText("device"))
        // Example mode records the read position locally, so the test can see it.
        let context = ProfileContext(identity: identity, transportMode: .fixture)
        let store = try ClientRepository(context: context,
                                         persistence: MemoryPendingActionPersistence())
        let binding = ConversationBinding(request: key, revision: 1)
        let session = ExactText("session")
        try store.applyConversation(ConversationEvent(sequence: 1, binding: binding,
            fact: .request(sessionHandle: session, payload: .null)), context: context)
        let question = ConversationTurn(id: ExactText("question"), binding: binding,
            author: .person, sessionHandle: session, text: ExactText("Question"),
            kind: .discussion, conversationSequence: 2)
        try store.applyConversation(ConversationEvent(sequence: 2, binding: binding,
            fact: .turn(question)), context: context)
        return (store, context, binding, question.id)
    }

    private func addReply(_ id: String, sequence: UInt64, to store: ClientRepository,
                          context: ProfileContext, binding: ConversationBinding,
                          question: ExactText) throws {
        let reply = ConversationTurn(id: ExactText(id), binding: binding, author: .origin,
            sessionHandle: ExactText("session"), text: ExactText(id), inReplyTo: question,
            kind: .reply, conversationSequence: sequence)
        try store.applyConversation(ConversationEvent(sequence: sequence, binding: binding,
            fact: .turn(reply)), context: context)
    }

    private func thread(_ store: ClientRepository, _ context: ProfileContext) throws -> ConversationThread {
        try XCTUnwrap(store.conversationSnapshot(context: context).threads[key])
    }

    /// A row showing "2 new" is read through its newest reply, not its first,
    /// so the whole row leaves. A reply that arrives afterwards is unread again.
    func testRowWithTwoNewRepliesIsReadThroughItsNewest() throws {
        let (store, context, binding, question) = try repository()
        try addReply("reply-1", sequence: 3, to: store, context: context, binding: binding, question: question)
        try addReply("reply-2", sequence: 4, to: store, context: context, binding: binding, question: question)
        let row = InboxViewListItem(kind: .reply, key: key, conversationSequence: 4,
                                    openAtConversationSequence: 3, unseenCount: 2)
        let projection = ReplyItemNormalRowProjection.resolve(row, in: try thread(store, context))
        XCTAssertEqual(projection?.openTargetTurnID, ExactText("reply-1"),
                       "Tapping the row still opens at its first new reply.")

        let turnID = ReplyItemDismissal.readThroughTurnID(reference: row, projection: projection, local: nil)
        XCTAssertEqual(turnID, ExactText("reply-2"))
        try store.markConversationRead(key, through: try XCTUnwrap(turnID), context: context)
        XCTAssertFalse(try thread(store, context).hasUnreadAgentReply,
                       "Both of the row's replies are Seen, so the row leaves the Inbox.")

        try addReply("reply-3", sequence: 5, to: store, context: context, binding: binding, question: question)
        XCTAssertTrue(try thread(store, context).hasUnreadAgentReply,
                      "A newer reply after the swipe is unread and brings the row back.")
    }

    /// Before the server lists the row, the local reply entry supplies it.
    func testLocalRowIsReadThroughItsNewestUnseenReply() {
        let local = ReplyItemEntry(parent: key, unseenReplies: [
            ReplyItemUnseenReply(turnID: ExactText("reply-1"), conversationSequence: 3, text: "First"),
            ReplyItemUnseenReply(turnID: ExactText("reply-2"), conversationSequence: 4, text: "Second"),
        ], receivedAt: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(ReplyItemDismissal.readThroughTurnID(reference: local.reference,
                                                            projection: nil, local: local),
                       ExactText("reply-2"))
    }

    /// A row with nothing unread, or whose replies haven't loaded, has no Seen swipe.
    func testNoSwipeWithoutUnreadRepliesOrBeforeTheyLoad() throws {
        let (store, context, binding, question) = try repository()
        try addReply("reply-1", sequence: 3, to: store, context: context, binding: binding, question: question)
        let seen = InboxViewListItem(kind: .reply, key: key, conversationSequence: 3,
                                     openAtConversationSequence: 3, unseenCount: 0)
        XCTAssertNil(ReplyItemDismissal.readThroughTurnID(
            reference: seen,
            projection: ReplyItemNormalRowProjection.resolve(seen, in: try thread(store, context)),
            local: nil))
        let unloaded = InboxViewListItem(kind: .reply, key: key, conversationSequence: 3,
                                         openAtConversationSequence: 3, unseenCount: 1)
        XCTAssertNil(ReplyItemDismissal.readThroughTurnID(reference: unloaded, projection: nil, local: nil))
    }
}
