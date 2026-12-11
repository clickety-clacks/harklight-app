import AttentionDomain
import Foundation
import XCTest
@testable import Harklight
@testable import HarklightNativeRelay

/// A live change rebuilds only the rows it touched. After every kind of
/// change, the kept store's rows match the rows a fresh store builds.
@MainActor
final class InboxRowReuseTests: XCTestCase {
    private static let identity = ProfileIdentity(trustedRelayAuthority: ExactText("relay.example"),
        personID: ExactText("row-reuse"), deviceID: ExactText("device"))
    private let identity = InboxRowReuseTests.identity
    private let context = ProfileContext(identity: InboxRowReuseTests.identity, transportMode: .relay)

    private func key(_ id: String) -> RequestKey {
        RequestKey(accountScope: identity.personID, senderID: ExactText("sender"), messageID: ExactText(id))
    }

    private func deliver(_ id: String, sequence: UInt64, to domain: ClientRepository) throws {
        try domain.apply(RelayEvent(sequence: sequence, body: .delivery(StoredRequest(key: key(id),
            originalPayload: try JSONValue.parse(Data(#"{"title":"Message \#(id)"}"#.utf8))), .message)),
            context: context)
    }

    private func described(_ rows: [InboxRequestRow]) -> [String] {
        rows.map { String(describing: $0) }
    }

    private func assertMatchesAFreshStore(_ kept: LivePresentationStore, _ domain: ClientRepository,
                                          readOnly: Bool = false, _ step: String,
                                          file: StaticString = #filePath, line: UInt = #line) throws {
        let fresh = try LivePresentationStore(store: domain, context: context)
        if readOnly { fresh.enterReadOnlyMode() }
        XCTAssertEqual(kept.presentation.requests, fresh.presentation.requests, step, file: file, line: line)
        XCTAssertEqual(kept.presentation.unprojectableRequestKeys, fresh.presentation.unprojectableRequestKeys,
                       step, file: file, line: line)
        XCTAssertEqual(described(kept.inboxRows), described(fresh.inboxRows), step, file: file, line: line)
    }

    func testEveryKindOfChangeMatchesFreshRows() throws {
        let domain = try ClientRepository(context: context, persistence: MemoryPendingActionPersistence())
        for index in 1...6 { try deliver("message-\(index)", sequence: UInt64(index), to: domain) }
        try domain.applyConversation(ConversationEvent(sequence: 1,
            binding: ConversationBinding(request: key("message-6"), revision: 1),
            fact: .request(sessionHandle: ExactText("session"), payload: .null)), context: context)
        let kept = try LivePresentationStore(store: domain, context: context)
        _ = kept.inboxRows

        try deliver("message-7", sequence: 7, to: domain)
        try kept.refreshFromDurableStore()
        try assertMatchesAFreshStore(kept, domain, "A new message")

        let binding = ConversationBinding(request: key("message-2"), revision: 1)
        try domain.applyConversation(ConversationEvent(sequence: 1, binding: binding,
            fact: .request(sessionHandle: ExactText("session"), payload: .null)), context: context)
        try domain.applyConversation(ConversationEvent(sequence: 2, binding: binding,
            fact: .turn(ConversationTurn(id: ExactText("reply"), binding: binding, author: .origin,
                sessionHandle: ExactText("session"), text: ExactText("A reply"), kind: .reply))),
            context: context)
        try kept.refreshFromDurableStore()
        try assertMatchesAFreshStore(kept, domain, "A Chat reply on one message")
        XCTAssertEqual(kept.inboxRows.first { $0.key == key("message-2") }?.chatUnread, true)

        // A reply in a Chat that was already open changes only its thread.
        let openChat = ConversationBinding(request: key("message-6"), revision: 1)
        XCTAssertNotEqual(kept.inboxRows.first { $0.key == key("message-6") }?.chatUnread, true)
        try domain.applyConversation(ConversationEvent(sequence: 2, binding: openChat,
            fact: .turn(ConversationTurn(id: ExactText("later-reply"), binding: openChat, author: .origin,
                sessionHandle: ExactText("session"), text: ExactText("A later reply"), kind: .reply))),
            context: context)
        try kept.refreshFromDurableStore()
        try assertMatchesAFreshStore(kept, domain, "A reply in an open Chat")
        XCTAssertEqual(kept.inboxRows.first { $0.key == key("message-6") }?.chatUnread, true)

        try domain.setInboxView(InboxView(revision: ExactText("view-1"), algorithm: ExactText("jev-set"),
            basis: ExactText("fallback"), entries: [
                InboxViewEntry(key: key("message-3"), priority: .high),
                InboxViewEntry(key: key("message-5"), priority: .normal, dueAtMilliseconds: 1_893_456_000_000),
            ]), context: context)
        try kept.refreshFromDurableStore()
        try assertMatchesAFreshStore(kept, domain, "A priority and a due time from the server")

        try domain.setInboxView(InboxView(revision: ExactText("view-2"), algorithm: ExactText("jev-set"),
            basis: ExactText("fallback"), entries: [
                InboxViewEntry(key: key("message-3"), priority: .low),
            ], replies: [
                InboxViewReply(key: key("message-2"), conversationSequence: 2, priority: .high, score: 0.9),
            ]), context: context)
        try kept.refreshFromDurableStore()
        try assertMatchesAFreshStore(kept, domain, "A changed priority, a removed due time and a reply priority")

        let selector = try domain.selector(for: key("message-4"), context: context)
        _ = try domain.submitNoComment(intentID: UUID(), selector: selector, context: context)
        try kept.refreshFromDurableStore()
        try assertMatchesAFreshStore(kept, domain, "The person's own answer")

        kept.enterReadOnlyMode()
        try assertMatchesAFreshStore(kept, domain, readOnly: true, "A store-wide setting")
    }
}
